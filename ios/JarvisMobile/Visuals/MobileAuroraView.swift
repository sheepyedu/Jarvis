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
                ? MTLClearColorMake(0.102, 0.102, 0.120, 1)
                : MTLClearColorMake(0.980, 0.984, 0.988, 1)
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
        float3 pigment(float a, float time, float phase, float dark) {
            float h = sin(a + 0.31*time + phase);
            float cool = .5+.5*cos(2.*a-0.24*time+phase*1.45);
            float3 blue = float3(.05,.195,1.0);
            float3 cyan = float3(.025,.86,1.0);
            float3 violet = float3(.455,.09,1.0);
            float3 orchid = float3(.892,.185,1.);
            float3 c = mix(mix(blue,cyan,smoothstep(.27,.98,cool)),
                           mix(violet,orchid,smoothstep(.1,.98,cool)),smoothstep(-.82,.74,h));
            return mix(c * float3(.88,.87,.96), c, dark);
        }
        float hash21(float2 p) {
            float3 q = fract(p.xyx * float3(.1031,.1030,.0973));
            q += dot(q,q.yzx+33.33);
            return fract((q.x+q.y)*q.z);
        }
        float noise(float2 st) {
            float2 i=floor(st),f=fract(st); f=f*f*(3.-2.*f);
            return mix(mix(hash21(i),hash21(i+float2(1,0)),f.x),
                       mix(hash21(i+float2(0,1)),hash21(i+1.),f.x),f.y);
        }
        float3 disk(float r,float az,float t,float face) {
            float spin = az - 6.*t*pow(max(r,2.),-1.5) + 3.0*log(r);
            float2 swirl = float2(cos(spin),sin(spin));
            float density=.0, w=.62;
            for(int k=0;k<4;k++){
                density += w*noise(float2(r*(2.+.6*float(k)),.0)+swirl*float(k+1)*2.);
                w*=.53; r+=.005;
            }
            float boost = clamp(1.-.37*face*sqrt(3./r),.52,1.48);
            float flux = smoothstep(2.95,3.6,r)*(1.-smoothstep(6.,13.,r))*pow(4.5/r,1.6);
            float intensity = flux*(.26+2.35*density*density)*pow(boost,3.);
            return float3(.49,.085,.95)*intensity;
        }
        // Only the central opening changes during the first pass. The usual home
        // shader supplies the background, the surrounding filaments and clock.
        float3 horizon(float2 xy, float unit, float t, float3 paper, float dark) {
            float2 p=xy/unit;
            float b=max(length(p),.0001);
            if (b>=11.) return paper;
            // Reuse the two cool strands of the home aurora. One thin edge in
            // points, independent of screen size, with very little bloom.
            float theta=atan2(p.y,p.x)-.58*t;
            float3 edgeColor=mix(pigment(theta,t,-.94,dark),pigment(theta,t,-.144,dark),.28);
            edgeColor=mix(edgeColor,float3(.28,.45,.98),.33);
            float dist=(b-2.59808)*unit;
            float pen=bell(dist/.79);
            float falloff=exp(-abs(dist)*.17);
            if (dark>0.) {
                float3 core=mix(float3(.009,.011,.018),paper,smoothstep(-.7,unit*2.25,dist));
                float phase=theta+1.8*log(max(1.,b-1.65));
                float sheen=.68+.32*cos(2.*phase+.27*t);
                float wisp=pow(max(0.,cos(3.*phase-.22*t)),5.);
                float glint=pow(max(0.,cos(theta-.3*t)),17.);
                float band=bell((b-3.03)/.58)*smoothstep(2.57,2.75,b);
                float3 ice=mix(edgeColor,float3(.72,.87,1.),.43*glint);
                return core+ice*((.61*sheen+.48*glint)*pen+.14*sheen*falloff+
                    band*(.032+.17*wisp+.07*glint));
            }
            float tilt=.175-.24*t;
            float2 q=float2(cos(tilt)*p.x-sin(tilt)*p.y,sin(tilt)*p.x+cos(tilt)*p.y);
            float2 n=q/b;
            float3 light=0.;
            // Integrate u'' = 1.5u² - u along the ray. Intersections with the disk
            // on the far side make the two lensed arcs above and below the shadow.
            float u=0., du=1./b, last=.218;
            if(b<13.) {
                for (int j=1; j<=63; ++j) {
                    float h=.098;
                    du+=h*(1.5*u*u-u);
                    float prev=u; u+=du*h;
                    if(u<=0. || u>1.)break;
                    float f=float(j)*h;
                    float side=.218*cos(f)-n.y*sin(f);
                    if (side*last<0.) {
                        float mixin=last/(last-side), hit=f-h*(1.-mixin);
                        float r=1./max(.00001,mix(prev,u,mixin));
                        float az=atan2(cos(hit),n.x*sin(hit));
                        light+=disk(r,az,t,n.x*sin(hit))*(j<33?1.:.66);
                    }
                    last=side;
                }
            }
            // Daylight: let the paper show through both the shadow and its
            // lensed filaments. No opaque black patch against a pale desktop.
            float3 shadow=mix(float3(.49,.51,.57),paper,smoothstep(2.4,6.8,b));
            float brightness=1.-exp(-light.z*.93);
            float3 arc=mix(edgeColor,float3(.92,.94,1.),.72);
            float3 color=mix(shadow,arc,.68*brightness);
            color=mix(color,mix(edgeColor,paper,.55),.78*pen+.22*falloff);
            return mix(paper,color,1.-smoothstep(7.,11.,b));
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
            float3 paper = mix(float3(.980,.984,.988),float3(.102,.102,.120),dark);
            if (rho > 2.8 && k > .999) return float4(paper,1.);
            float soft = smoothstep(0.,.65,rho)*(1.-smoothstep(1.7,2.8,rho));
            float3 ambient = pigment(a,.52*t,.7,dark);
            float3 haze = .105 * ambient * bell((rho-.98)*2.25);
            float3 glow = 0.;
            float strength = 0.;
            float focus = .24*k + .26*force + .45*push + .35*f.touch.w;
            float mask = smoothstep(.30,.72,rho)*(1.-smoothstep(1.7,2.3,rho));
            // As the ring contracts, both masks are zero outside 2.8. The
            // independent halo at the edges of the window is still drawn below.
            if (rho < 2.8) {
                for (int i=0;i<3;i++) {
                    float j = float(i);
                    float phase = j*2.0943951;
                    float u = a + 0.29*t + phase + .35*sin(.42*t+phase) + .32*(rho-1.);
                    float v = 2.*a - .39*t + phase*.82;
                    float w = 3.*a + .17*t + phase*.47;
                    float radius = .967 + breath + .106*sin(u) + .102*sin(v) + .074*cos(w)
                        + .043*sin(4.*a+.63*t+phase+sin(u)) + .024*cos(5.*a-.17*t+phase);
                    // The first luminous strand carries the connector icons. Ease the very large
                    // crests inwards to clear the window controls, preserving two free outer folds.
                    if (i == 0) {
                        float limit = 1.108 - .098 * smoothstep(.65,1.,-sin(a));
                        radius = mix(radius, limit - .09*log(1.+exp((limit-radius)/.09)), 1.-k);
                    }
                    float fold = sin(u+1.35*sin(v+.6))*.115 + .093*cos(v + .59*sin(w));
                    float delta = rho-radius;
                    float light = .42+.58*pow(.5+.5*cos(u*2.+.84*sin(w)+.23*t),2.);
                    float3 color = pigment(a + .65*delta,t,phase*.38-.94,dark);
                    float width = .032+abs(fold);
                    haze += color * (.05 + light*.09) * bell(delta/(.22+width));
                    if (mask == 0.) continue;
                    float z = (delta-.47*fold)/width;
                    float edge = max(.001,.55/axes.y);
                    // Six Gaussian widths leave less than 2^-52. Bound all
                    // highlights by the widest one at this fold, then narrow
                    // the expensive moving glint to its own ridge.
                    float line = 0., lip = 0., inner = 0., sheen = 0., ridge = 0.;
                    if (abs(delta) < .048 + .56*width + 6.*edge + abs(fold)) {
                        line = bell(delta/(edge+.00094+width*.006));
                        lip = bell(delta/(.008+width*.068));
                        inner = bell((delta-fold)/(.0045+width*.093));
                        sheen = bell((delta-fold*.93)/(.0008+edge+.004*width))*smoothstep(.035,.18,width);
                        if (abs(delta-.14*fold) < 6.*(.0015+edge)) {
                            float gleam = (.45+.55*cos(3.*v+.82*t+sin(w)))*smoothstep(-.4,.6,cos(w+phase*.2));
                            ridge = bell((delta-.14*fold)/(.0015+edge))*(.13+gleam*.38);
                        }
                    }
                    float veil = bell(z*1.72);
                    float flare = bell(delta*11.5)*.23 + bell(z*.68)*.18;
                    // Threads only appear on wide, unfurled folds, inside the veil.
                    float threads = 0.;
                    if (width > .115 && abs(z) < 3.5 && k < 1.) {
                        threads = pow(.5+.5*sin(47.*z+4.*sin(v-.27*t)),6.) * veil * smoothstep(.115,.235,width)*(1.-k);
                    }
                    float intensity = line*.73 + lip*.72 + veil*.43 + threads*.205 + inner*.34 + flare + .40*sheen + ridge;
                    float lum = light*(.79 + focus);
                    glow += color * intensity * lum;
                    glow += float3(.88,.94,1.)*(line*.8+sheen*.28+ridge*.28)*lum*lum;
                    strength += intensity*lum;
                }
            }
            float corner = min(min(pixel.x,size.x-pixel.x),min(pixel.y,size.y-pixel.y));
            float rim = bell(corner/64.)*.13 + bell(corner/18.)*.06;
            float3 halo = ambient*rim*(1.-k)*(.32+.68*abs(cos(1.5*a+.3*t)));
            glow *= mask;
            haze = haze*soft + halo + ambient*(.11*force + .14*push)*soft;
            if (f.dream.x>0.) {
                float unit=clamp(min(size.x,size.y)/42.,9.,23.);
                paper=horizon(pixel-ctr-f.dream.yz,unit,t,paper,dark);
            }
            if (dark > 0.) return float4(paper + (1.-paper)*(1.-exp2(-1.78*(glow+.79*haze))),1.);
            float3 tint = glow/max(max(max(glow.x,glow.y),glow.z),.001);
            // Pearl paper, a narrow blue edge and a translucent ice-blue wash.
            // Apply the light palette only after returning the original night exposure.
            float3 ink = (.37 + .055*k) * (1.-tint) * (1.-exp2(-1.95*strength)) * mask
                       + .185 * max(haze.z - haze, 0.);
            float3 dye = float3(.70*ink.r + .26*ink.g,
                                .10*ink.r + .55*ink.g,
                                .038*ink.r + .055*ink.g);
            float3 lightColor = paper - min(dye, float3(.39,.29,.095));
            lightColor = mix(lightColor, paper + .008, smoothstep(.89,2.25,strength)*.66*mask);
            return float4(lightColor,1.);
        }
        """
}

import os

/// The MSL and point-space frame above are shared verbatim with Mac MemoraX Work.
struct MobileAuroraView: View {
    var focused = false
    var typing = 0
    var dreaming = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.scenePhase) private var phase
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    var body: some View {
        Group {
            if !lowPower, let gpu = AuroraGPU.shared {
                MetalSurface(gpu: gpu, dark: scheme == .dark, focused: focused, typing: typing,
                             dreaming: dreaming, reduced: reduce, active: phase == .active)
            } else {
                PaperAurora(dark: scheme == .dark, focused: focused, dreaming: dreaming)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .accessibilityHidden(true)
    }
}

private struct MetalSurface: UIViewRepresentable {
    let gpu: AuroraGPU
    let dark, focused: Bool
    let typing: Int
    let dreaming, reduced, active: Bool

    func makeUIView(context: Context) -> Surface {
        let view = Surface(frame: .zero, device: gpu.device)
        view.gpu = gpu
        view.framebufferOnly = true
        view.preferredFramesPerSecond = 60
        view.autoResizeDrawable = true
        view.isOpaque = true
        view.isPaused = true
        return view
    }
    func updateUIView(_ view: Surface, context: Context) {
        view.dark = dark
        view.target = focused ? 1 : 0
        if typing != view.key { view.kick = 1; view.key = typing }
        view.dreaming = dreaming
        view.reduced = reduced
        view.enableSetNeedsDisplay = reduced
        view.isPaused = !active || reduced
        if reduced { view.setNeedsDisplay() }
    }
    static func dismantleUIView(_ view: Surface, coordinator: ()) { view.isPaused = true }

    final class Surface: MTKView {
        var gpu: AuroraGPU?
        var dark = false, dreaming = false, reduced = false
        var target = 0.0, kick = 0.0, key = 0
        private var focus = 0.0, strength = 0.0, pressed = false
        private var point = CGPoint.zero, origin = CGPoint.zero, hand = CGPoint.zero
        private var tapped = -10.0, last = CACurrentMediaTime(), time = 0.0
        private var logged = false

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            point = touches.first?.location(in: self) ?? .zero
            hand = point
            origin = point
            tapped = time
            pressed = true
        }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            point = touches.first?.location(in: self) ?? point
        }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { pressed = false }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { pressed = false }

        override func draw(_ rect: CGRect) {
            guard let gpu, bounds.width > 0, bounds.height > 0, let drawable = currentDrawable,
                  let command = gpu.queue.makeCommandBuffer() else { return }
            let now = CACurrentMediaTime(), dt = min(0.05, max(0, now - last))
            last = now
            time += dt
            focus += (target - focus) * (1 - exp(-dt * 8))
            strength += ((pressed ? 1.54 : 0) - strength) * (1 - exp(-dt * 9))
            hand.x += (point.x - hand.x) * (1 - exp(-dt * 15))
            hand.y += (point.y - hand.y) * (1 - exp(-dt * 15))
            kick *= exp(-dt * 7)
            let frame = AuroraFrame(size: bounds.size, time: reduced ? 1.65 : time, dark: dark,
                focus: reduced ? target : focus, hand: .init(hand.x, hand.y, reduced ? 0 : strength),
                origin: origin, age: reduced ? 10 : time - tapped, typing: reduced ? 0 : kick, dreaming: dreaming)
            gpu.draw(to: drawable.texture, frame: frame, on: command)
            if !logged {
                logged = true
                command.addCompletedHandler { cmd in
                    if cmd.status == .completed {
                        Logger(subsystem: "local.jarvis.mobile", category: "Aurora").notice("Metal Aurora frame rendered")
                    }
                }
            }
            command.present(drawable)
            command.commit()
        }
    }
}

private struct PaperAurora: View {
    let dark, focused, dreaming: Bool
    var body: some View {
        Canvas { context, size in
            let colors: [Color] = dark ? [.cyan,.blue,.indigo,.purple,.pink,.cyan] : [.cyan,.blue,.indigo,.cyan]
            let center = CGPoint(x: size.width/2, y: size.height * (focused ? 0.30 : 0.52))
            let paint = GraphicsContext.Shading.conicGradient(Gradient(colors: colors), center: center)
            for strand in 0..<3 {
                let phase = Double(strand) * 2.094
                var path = Path()
                for i in 0...256 {
                    let a = Double(i) * .pi / 128
                    let radius = 0.965 + 0.106 * sin(a + phase) + 0.102 * sin(2*a + phase) + 0.074 * cos(3*a + phase)
                    let p = CGPoint(x: center.x + radius * cos(a) * size.width * (focused ? 0.09 : 0.423),
                                    y: center.y + radius * sin(a) * size.height * (focused ? 0.077 : 0.383))
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                for blur in [26.0, 8.0, 0.0] {
                    context.drawLayer { layer in
                        if blur > 0 { layer.addFilter(.blur(radius: blur)) }
                        layer.opacity = (blur == 0 ? 0.85 : 0.42) * (dark ? 1 : 0.55)
                        layer.stroke(path, with: paint, lineWidth: max(1.2, blur))
                    }
                }
            }
            if dreaming { context.stroke(Path(ellipseIn: .init(x: center.x-24,y:center.y-24,width:48,height:48)), with: paint) }
        }.background(Color.paper)
    }
}

/// Narrow canvases have no window edge to hide the MSL rim behind. Fade just the outermost
/// points of each axis so the sky blends into the surrounding paper at every aspect ratio.
extension View {
    func insetAurora() -> some View {
        let gradient = Gradient(stops:[.init(color:.clear,location:0),.init(color:.white,location:0.11),
            .init(color:.white,location:0.89),.init(color:.clear,location:1)])
        return mask(LinearGradient(gradient:gradient,startPoint:.top,endPoint:.bottom))
            .mask(LinearGradient(gradient:gradient,startPoint:.leading,endPoint:.trailing))
    }
}
