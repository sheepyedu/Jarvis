import MetalKit
import SwiftUI

/// One full-screen triangle. Both the app and the snapshot tests run the same fragment program.
/// Dimensions and input are in points, never physical pixels, so a Retina display changes only sampling.
struct AuroraFrame {
    var surface: SIMD4<Float>  // dimensions, active seconds, dark mode
    var motion: SIMD4<Float>  // focus progress, cursor in points, attraction
    var dream: SIMD4<Float>
    static func drift(_ time: Double, _ size: CGSize) -> CGPoint {
        let d = min(6, min(size.width, size.height) * 0.007)
        return CGPoint(x: d * sin(time * 0.54), y: d * 0.72 * sin(time * 0.73))
    }
    var touch: SIMD4<Float>  // click position, age, typing kick

    init(
        size: CGSize, time: Double, dark: Bool, focus: Double = 0, hand: SIMD3<Double> = .zero,
        origin: CGPoint = .zero, age: Double = 10, typing: Double = 0, dreaming: Bool = false
    ) {
        surface = .init(Float(size.width), Float(size.height), Float(time), dark ? 1 : 0)
        motion = .init(Float(focus), Float(hand.x), Float(hand.y), Float(hand.z))
        let offset = dreaming ? Self.drift(time, size) : .zero
        dream = .init(dreaming ? 1 : 0, Float(offset.x), Float(offset.y), 0)
        touch = .init(Float(origin.x), Float(origin.y), Float(age), Float(typing))
    }
}

final class AuroraGPU {
    static let shared = try? AuroraGPU()
    let device: MTLDevice
    let pipeline: MTLRenderPipelineState
    let queue: MTLCommandQueue

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw CocoaError(.featureUnsupported)
        }
        self.device = device
        self.queue = queue
        let library = try device.makeLibrary(source: Self.source, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "vertex_main")
        descriptor.fragmentFunction = library.makeFunction(name: "aurora")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    func draw(to target: MTLTexture, frame: AuroraFrame, on command: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        // Once folded, the shader returns the exact paper color past radius 2.8.
        // Clear that area in tile memory and shade just a conservative box. The
        // displacement on either axis is bounded by .145 * |grab| from the
        // Gaussian pull, .074 * |grab| from the shift, and .061 from the ripple.
        // Typing scales the result by 1 - .059 * kick. Include rounding margin.
        var crop: MTLScissorRect?
        let width = Double(frame.surface.x), height = Double(frame.surface.y)
        let k = Double(frame.motion.x)
        if k > 0.999 && k <= 1 && width > 0 && height > 0
            && abs(frame.motion.w) <= 1.72 && frame.touch.z >= 0 && frame.touch.w <= 1
        {
            let xScale = Double(target.width) / width, yScale = Double(target.height) / height
            let y = height * 0.52 - (height * 0.02 + min(152, height * 0.207)) * k
            let small = min(60, height * 0.077) * k
            let extent = 2.81 / (1 - 0.059 * Double(frame.touch.w)) + 0.23 * abs(Double(frame.motion.w)) + 0.07
            let dx = (width * 0.423 * (1 - k) + small) * extent
            let dy = (height * 0.383 * (1 - k) + small) * extent
            let x0 = max(0, Int((width * 0.5 - dx) * xScale) - 1)
            let y0 = max(0, Int((y - dy) * yScale) - 1)
            let x1 = min(target.width, Int((width * 0.5 + dx) * xScale) + 2)
            let y1 = min(target.height, Int((y + dy) * yScale) + 2)
            crop = MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = frame.surface.w > 0
                ? MTLClearColorMake(12 / 255, 20 / 255, 32 / 255, 1)
                : MTLClearColorMake(244 / 255, 238 / 255, 223 / 255, 1)
        }
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        var frame = frame
        encoder.setRenderPipelineState(pipeline)
        if let crop { encoder.setScissorRect(crop) }
        encoder.setFragmentBytes(&frame, length: MemoryLayout<AuroraFrame>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    private static let source = """
        #include <metal_stdlib>
        using namespace metal;
        struct Varying { float4 position [[position]]; float2 uv; };
        struct Input { float4 surface; float4 motion; float4 dream; float4 touch; };
        vertex Varying vertex_main(uint id [[vertex_id]]) {
            float2 p = float2((id<<1)&2,id&2);
            return {float4(p*float2(2,-2)+float2(-1,1),0,1),p};
        }
        float bell(float x) { return exp2(-1.45*x*x); }
        // Print in sRGB, the format of the CAMetalLayer and the offscreen target.
        constant float3 paperDay = float3(244.,238.,223.) / 255.;
        constant float3 paperNight = float3(12.,20.,32.) / 255.;
        constant float3 pale = float3(198.,211.,204.) / 255.;
        constant float3 celadon = float3(143.,173.,174.) / 255.;
        constant float3 stone = float3(66.,106.,125.) / 255.;
        constant float3 indigo = float3(29.,54.,87.) / 255.;
        constant float3 seal = float3(220.,74.,44.) / 255.;

        float hash21(float2 p) {
            float3 q = fract(p.xyx * float3(.1031,.1030,.0973));
            q += dot(q,q.yzx+33.33);
            return fract((q.x+q.y)*q.z);
        }
        float rule(float d, float halfWidth, float aa) {
            return 1.-smoothstep(halfWidth-aa,halfWidth+aa,abs(d));
        }
        // A narrow line of exposed paper at the critical radius. The badge
        // compositor uses this same center, drift and 2.59808-unit horizon.
        float3 horizon(float2 xy, float unit, float t, float3 paper, float dark) {
            float2 p=xy/unit;
            float b=max(length(p),.0001);
            if (b>=10.) return paper;
            float az=atan2(p.y,p.x);
            float edge=(b-2.59808)*unit;
            float phase=az-.32*t;
            float3 key=mix(indigo,pale,dark);
            float3 ink=mix(stone,celadon,dark);
            float3 sky=mix(pale,indigo,dark);
            float3 color=mix(paper,sky,.42*bell((b-2.9)*.57));
            // Elliptic paths tuck behind the far limb, then cross the foreground.
            float angle=.18+.08*sin(t*.18);
            float2 q=float2(cos(angle)*p.x-sin(angle)*p.y,sin(angle)*p.x+cos(angle)*p.y);
            float orbit=length(q*float2(.55,1.38));
            for(int i=0;i<4;i++){
                float j=float(i);
                float path=2.62+j*.39+.09*sin(2.*az+.3*t+j*.6);
                float leg=rule((orbit-path)*unit,.55+.20*j,.65);
                float cut=rule((orbit-path-.13)*unit,.65,.55);
                float arc=.5+.5*cos(phase*2.+j*.92);
                color=mix(color,paper,cut*.85);
                color=mix(color,ink,leg*(.18+.48*arc));
            }
            float3 core=mix(indigo,paperNight,dark);
            color=mix(core,color,smoothstep(-.75,.75,edge));
            color=mix(color,mix(paperDay,celadon,dark),rule(edge,1.38,.74));
            color=mix(color,key,rule(edge-3.7,.58,.66)*(.6+.4*cos(phase)));
            float3 dotInk=mix(paperDay,seal,1.-smoothstep(-1.,.25,(b-.58)*unit));
            float sun=1.-smoothstep(-.65,.65,(b-.72-.045*sin(t*1.4))*unit);
            color=mix(color,dotInk,sun);
            if (dark>0. && b>3.) {
                float star=hash21(floor(xy/12.));
                float2 offset=fract(xy/12.)-.5;
                float pulse=.68+.32*cos(phase+star*60.);
                color=mix(color,pale,step(.92,star)*bell(length(offset)*13.)*pulse);
            }
            return mix(paper,color,1.-smoothstep(7.,10.,b));
        }

        // A small sun with three low, carved ridgelines above the greeting.
        // Their contour moves with the same point-space lens as the main current.
        float3 headland(float2 q, float t, float3 paper, float dark) {
            if (abs(q.x)>144. || abs(q.y)>42.) return paper;
            float3 color=paper;
            float r=length(q-float2(22.,-5.));
            float radius=10.+.52*sin(.83*t);
            color=mix(color,seal,1.-smoothstep(radius-.6,radius+.6,r));
            for(int i=0;i<3;i++){
                float j=float(i);
                float x=q.x + 32.*cos(j*2.7) + 1.9*sin(.27*t+j);
                float hill=exp2(-.026*abs(x))*(19.-j*3.);
                float ridge=8.+4.*j-hill + 1.7*sin(x*.084+j) + .65*cos(x*.19-j)
                    + .35*sin(.52*x+j)*sin(.079*x);
                float waterline=18.+j*2.4;
                float extent=116.+11.*cos(1.6*j)+14.*sin(3.*j)*sign(q.x);
                float coast=1.-smoothstep(.53*extent,extent,abs(q.x));
                float y=q.y-mix(waterline,ridge,coast);
                float3 ink=i==0 ? pale : (i==1 ? celadon : stone);
                if(dark>0.) ink=i==0 ? indigo : (i==1 ? stone : celadon);
                float fill=smoothstep(-.55,.55,y)*(1.-smoothstep(waterline-.5,waterline+.5,q.y));
                float tip=smoothstep(.01,.24,coast);
                color=mix(color,paper,tip*rule(y,.96,.64));
                color=mix(color,ink,tip*fill);
            }
            float reflection=rule(q.y-25.8,.45,.55)*
                (smoothstep(-77.,-65.,q.x)*(1.-smoothstep(-4.,3.,q.x))
                 +smoothstep(25.,32.,q.x)*(1.-smoothstep(77.,85.,q.x)))
                +rule(q.y-29.4,.43,.52)*smoothstep(-34.,-19.,q.x)*(1.-smoothstep(49.,53.,q.x));
            float glint=rule(q.y-34.,.42,.54)*smoothstep(8.,11.,q.x)*(1.-smoothstep(23.,27.,q.x));
            return mix(color,mix(stone,celadon,dark),.56*reflection+.39*glint);
        }
        fragment float4 aurora(Varying in [[stage_in]], constant Input &f [[buffer(0)]]) {
            float2 size = f.surface.xy;
            float t = f.surface.z;
            float dark = f.surface.w;
            float k = f.motion.x;
            float2 pixel = in.uv * size;

            float2 ctr = float2(.5*size.x, mix(.52*size.y, .5*size.y - min(152.,.207*size.y),k));
            float2 axes = mix(float2(size.x*.423, size.y*.383),float2(min(60.,size.y*.077)),k);
            float2 p = (pixel-ctr) / axes;
            float2 hand = (f.motion.yz-ctr) / axes;
            float grab = f.motion.w;
            float dist = length(p-hand);
            float force = grab*bell(1.86*dist);
            float2 d = p-hand;
            p += (d*.58+float2(d.y,-d.x)*.25)*force;
            p -= .074 * clamp(hand,-1.0,1.0)*grab;
            float age = f.touch.z;
            float ring = length((pixel-f.touch.xy)/axes);
            float push = bell((ring-1.48*age)*4.0)*exp2(-2.9*age);
            p -= .16*push*(pixel-f.touch.xy)/axes;
            p *= 1.-.059*f.touch.w;
            float rho = max(0.00001,length(p));
            float a = atan2(p.y,p.x);
            float breath = cos(.79*t)*.028;
            float3 paper = mix(paperDay,paperNight,dark);
            if (rho > 2.8 && k > .999) return float4(paper,1.);

            // UpdateFlight.distanceToStrand solves this exact implicit contour.
            // Keep its root, the pointer lens and the click displacement in sync.
            float u=a+.29*t+.35*sin(.42*t)+.32*(rho-1.);
            float v=2.*a-.39*t;
            float w=3.*a+.17*t;
            float radius=.967+breath+.106*sin(u)+.102*sin(v)+.074*cos(w)
                +.043*sin(4.*a+.63*t+sin(u))+.024*cos(5.*a-.17*t);
            float limit=1.108-.098*smoothstep(.65,1.,-sin(a));
            radius=mix(radius,limit-.09*log(1.+exp((limit-radius)/.09)),1.-k);

            // Four ink bands, a paper seam and short engraved lines along the
            // outer contour. Widths are in points, independent of Retina sampling.
            float distance=(rho-radius)*min(axes.x,axes.y);
            float swell=.5+.5*sin(3.*a-.25*t+.38*sin(v));
            float flood=.5+.5*cos(2.*a+.22*t+sin(w)*.56);
            float mass=.25+.48*swell+.27*flood;
            float breadth=mix(18.+45.*mass,6.+5.*mass,k);
            float3 color=paper;
            float3 deep=mix(indigo,pale,dark);
            float3 mid=mix(stone,celadon,dark);
            float3 shallow=mix(celadon,stone,dark);
            float3 wash=mix(pale,indigo,dark);
            float cover=smoothstep(.45,.73,rho)*(1.-smoothstep(1.72,2.72,rho));
            float strike=.26*force+.55*push+.34*f.touch.w;
            float tide=smoothstep(-.52,.77,sin(2.*a-.28*t+.48*sin(w)+.7));
            float opacity=clamp(.29+.41*mass+.23*k+strike,0.,1.);
            if (cover>0.) {
                float normalized=distance/breadth;
                float fade=bell((normalized-.26)*.74);
                color=mix(color,wash,fade*cover*opacity*.62);
                // The changing width is a cut in the plate, never a blur radius.
                float offset=.13*sin(5.*a-.32*t)+.21*sin(v+.46*sin(w));
                float banks=.44+.12*cos(w+.7)+offset;
                banks*=1.-.6*tide*(1.-k);
                float outer=distance-banks*breadth;
                float inset=distance+(.16+.08*cos(v))*breadth;
                float bank=smoothstep(-.64,.64,distance)*(1.-smoothstep(-.7,.7,outer));
                float shoal=smoothstep(-.66,.66,inset)*(1.-smoothstep(-.75,.75,distance));
                color=mix(color,shallow,cover*bank*opacity*.84);
                color=mix(color,mid,cover*shoal*opacity*(.16+.58*flood));
                float broken=smoothstep(-.32,.25,cos(3.*a+.19*t+sin(w)));
                float crest=rule(distance,.65+.48*swell,.64);
                color=mix(color,paper,cover*rule(distance,2.5-1.15*k,.65));
                color=mix(color,deep,cover*crest*(.25+.72*opacity)*(1.-.65*tide*(1.-k)));
                color=mix(color,mid,cover*rule(outer,.58,.66)*opacity*(.3+.55*broken));
                // The broken strokes taper away at small radii to avoid moiré.
                if(k<.97 && abs(normalized)<1.8) {
                    // On the broad banks the gouge follows the grain in short
                    // paper cuts. Taper both ends instead of drawing dashes.
                    float lines=0.;
                    float carve=0.;
                    float reach=max(0.,banks*breadth);
                    float sweep=8.*a-.31*t+.72*sin(w);
                    float relief=smoothstep(7.,18.,reach)*(1.-k);
                    for(int i=0;i<3;i++){
                        float j=float(i);
                        float span=.5+.5*sin(sweep+.86*j+sin(3.*a-.25*t));
                        float spine=distance-reach*(.24+.22*j+.045*sin(9.*a+.72*j+.31*t));
                        float notch=rule(spine,.47+span*.58,.59);
                        carve+=notch*smoothstep(.15,.81,span);
                    }
                    color=mix(color,paper,min(1.,carve)*relief*.76);
                    color=mix(color,mid,rule(distance-reach*.68,.49,.67)*relief*
                        smoothstep(.15,.85,cos(sweep-.26))*.62);
                    for(int i=0;i<4;i++){
                        float j=float(i);
                        float path=outer-4.7-j*(3.35+.8*swell)-j*1.15*sin(w+.28*j)-.95*sin(sweep+.38*j);
                        float lengthMask=smoothstep(.06,.46,sin(5.*a-.18*t+.48*j+sin(v)));
                        lines+=rule(path,.48,.55)*lengthMask*(1.-.14*j);
                    }
                    color=mix(color,mid,min(1.,lines)*cover*(1.-k)*opacity*.72);
                    color=mix(color,mid,rule(inset+3.8,.49,.55)*cover*opacity*.62*broken*(1.-k));
                }
            }
            if(f.dream.x>0.) {
                float unit=clamp(min(size.x,size.y)/42.,9.,23.);
                float2 xy=pixel-ctr-f.dream.yz;
                float3 lens=horizon(xy,unit,t,paper,dark);
                color=mix(color,lens,1.-smoothstep(7.,10.,length(xy)/unit));
            } else if(k<.55) {
                float2 shift=clamp(p*axes-(pixel-ctr),float2(-7.),float2(7.));
                float2 q=pixel-ctr+shift+float2(0.,min(155.,size.y*.213));
                color=mix(color,headland(q,t,color,dark),1.-smoothstep(.0,.55,k));
            }
            float echo=rule((ring-1.48*age)*axes.y,.82,.58)*exp2(-2.9*age);
            color=mix(color,mid,cover*min(.55,echo*.66+push*.14));
            return float4(color,1.);
        }
        """
}
