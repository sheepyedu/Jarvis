// Port of macOS/Jarvis/Aurora.swift, home pass. Positions use logical
// CSS points and an upper-left origin, independent of backing resolution.
const vertex = `#version 300 es
out vec2 uv;
void main() {
 vec2 p=vec2((gl_VertexID<<1)&2, gl_VertexID&2);
 gl_Position=vec4(p*vec2(2.,-2.)+vec2(-1.,1.),0.,1.);
 uv=p;
}`
const fragment = `#version 300 es
precision highp float;
in vec2 uv;
out vec4 result;
uniform vec4 surface, motion, touch;
float bell(float x) { return exp2(-1.45*x*x); }
vec3 pigment(float a, float time, float phase, float dark) {
    float h = sin(a + 0.31*time + phase);
    float cool = .5+.5*cos(2.*a-0.24*time+phase*1.45);
    vec3 blue = vec3(.05,.195,1.0);
    vec3 cyan = vec3(.025,.86,1.0);
    vec3 violet = vec3(.455,.09,1.0);
    vec3 orchid = vec3(.892,.185,1.);
    vec3 c = mix(mix(blue,cyan,smoothstep(.27,.98,cool)),
                   mix(violet,orchid,smoothstep(.1,.98,cool)),smoothstep(-.82,.74,h));
    return mix(c * vec3(.88,.87,.96), c, dark);
}
vec4 aurora(vec2 pixel) {
    vec2 size = surface.xy;
    float t = surface.z;
    float dark = surface.w;
    float k = motion.x;
    

    vec2 ctr = vec2(.5*size.x, mix(.52*size.y, .5*size.y - min(152.,.207*size.y),k));
    vec2 axes = mix(vec2(size.x*.423, size.y*.383),vec2(min(60.,size.y*.077)),k);
    vec2 p = (pixel-ctr) / axes;
    vec2 hand = (motion.yz-ctr) / axes;
    float grab = motion.w;
    float dist = length(p-hand);
    float force = grab*bell(1.86*dist);
    vec2 d = p-hand;
    p += (d*.58+vec2(d.y,-d.x)*.25)*force;
    p -= .074 * clamp(hand,-1.0,1.0)*grab;
    float age = touch.z;
    float ring = length((pixel-touch.xy)/axes);
    float push = bell((ring-1.48*age)*4.0)*exp2(-2.9*age);
    p -= .16*push*(pixel-touch.xy)/axes;
    p *= 1.-.059*touch.w;
    float rho = max(0.00001,length(p));
    float a = atan(p.y,p.x);
    float breath = cos(.79*t)*.028;
    vec3 paper = mix(vec3(.980,.984,.988),vec3(.102,.102,.120),dark);
    if (rho > 2.8 && k > .999) return vec4(paper,1.);
    float softness = smoothstep(0.,.65,rho)*(1.-smoothstep(1.7,2.8,rho));
    vec3 ambient = pigment(a,.52*t,.7,dark);
    vec3 haze = .105 * ambient * bell((rho-.98)*2.25);
    vec3 glow = vec3(0.);
    float strength = 0.;
    float focus = .24*k + .26*force + .45*push + .35*touch.w;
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
            vec3 color = pigment(a + .65*delta,t,phase*.38-.94,dark);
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
            glow += vec3(.88,.94,1.)*(line*.8+sheen*.28+ridge*.28)*lum*lum;
            strength += intensity*lum;
        }
    }
    float corner = min(min(pixel.x,size.x-pixel.x),min(pixel.y,size.y-pixel.y));
    float rim = bell(corner/64.)*.13 + bell(corner/18.)*.06;
    vec3 halo = ambient*rim*(1.-k)*(.32+.68*abs(cos(1.5*a+.3*t)));
    glow *= mask;
    haze = haze*softness + halo + ambient*(.11*force + .14*push)*softness;
    if (dark > 0.) return vec4(paper + (1.-paper)*(1.-exp2(-1.78*(glow+.79*haze))),1.);
    vec3 tint = glow/max(max(max(glow.x,glow.y),glow.z),.001);
    // Pearl paper, a narrow blue edge and a translucent ice-blue wash.
    // Apply the light palette only after returning the original night exposure.
    vec3 ink = (.37 + .055*k) * (1.-tint) * (1.-exp2(-1.95*strength)) * mask
               + .185 * max(haze.z - haze, 0.);
    vec3 dye = vec3(.70*ink.r + .26*ink.g,
                        .10*ink.r + .55*ink.g,
                        .038*ink.r + .055*ink.g);
    vec3 lightColor = paper - min(dye, vec3(.39,.29,.095));
    lightColor = mix(lightColor, paper + .008, smoothstep(.89,2.25,strength)*.66*mask);
    return vec4(lightColor,1.);
}

void main(){ result=aurora(uv*surface.xy); }
`
export type Frame = {
  time: number
  focus: number
  typing: number
  age: number
  x: number
  y: number
  grab: number
  originX: number
  originY: number
}
export interface Surface {
  fps: number
  paint: (width: number, height: number, light: boolean, m: Frame, still: boolean) => boolean
  close: () => void
}
export function shader(canvas: HTMLCanvasElement): Surface | null {
  const gl = canvas.getContext('webgl2', {
    alpha: false,
    antialias: false,
    depth: false,
    stencil: false,
    powerPreference: 'low-power',
    // Prefer the continuous vector renderer over a software fragment program.
    failIfMajorPerformanceCaveat: true,
  })
  if (!gl) return null
  // Some ANGLE builds ignore failIfMajorPerformanceCaveat. Detect these
  // before allocating shader resources. The caller replaces the WebGL
  // canvas, since a canvas cannot switch context types in place.
  const info = gl.getExtension('WEBGL_debug_renderer_info')
  if (
    info &&
    /swiftshader|software|llvmpipe|basic render|warp/i.test(gl.getParameter(info.UNMASKED_RENDERER_WEBGL))
  ) {
    gl.getExtension('WEBGL_lose_context')?.loseContext()
    throw Error('Use vector renderer')
  }
  const program = gl.createProgram()
  function attach(type: number, source: string) {
    const code = gl.createShader(type)
    gl.shaderSource(code, source)
    gl.compileShader(code)
    gl.attachShader(program, code)
    gl.deleteShader(code)
  }
  attach(gl.VERTEX_SHADER, vertex)
  attach(gl.FRAGMENT_SHADER, fragment)
  gl.linkProgram(program)
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
    gl.deleteProgram(program)
    throw Error('Aurora shader unavailable')
  }
  const surface = gl.getUniformLocation(program, 'surface')
  const motion = gl.getUniformLocation(program, 'motion')
  const touch = gl.getUniformLocation(program, 'touch')
  gl.useProgram(program)
  const target = gl.createFramebuffer(),
    color = gl.createRenderbuffer()
  let tw = 0,
    th = 0,
    fence: WebGLSync | null = null
  canvas.dataset.engine = 'webgl'
  return {
    fps: 60,
    paint(w, h, light, m, still) {
      if (gl.isContextLost()) return false
      if (fence) {
        if (!still && gl.clientWaitSync(fence, 0, 0) === gl.TIMEOUT_EXPIRED) return false
        gl.deleteSync(fence)
        fence = null
      }
      const W = canvas.width,
        H = canvas.height
      const density = Math.min(1, Math.sqrt(4000000 / Math.max(1, W * H)))
      const width = Math.round(W * density),
        height = Math.round(H * density)
      if (density < 1) {
        gl.bindFramebuffer(gl.FRAMEBUFFER, target)
        if (width !== tw || height !== th) {
          gl.bindRenderbuffer(gl.RENDERBUFFER, color)
          gl.renderbufferStorage(gl.RENDERBUFFER, gl.RGBA8, width, height)
          gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.RENDERBUFFER, color)
          tw = width
          th = height
        }
      }
      gl.viewport(0, 0, width, height)
      gl.uniform4f(surface, w, h, m.time, light ? 0 : 1)
      gl.uniform4f(motion, m.focus, m.x, m.y, m.grab)
      gl.uniform4f(touch, m.originX, m.originY, m.age, m.typing)
      // In the fully focused state the shader returns paper beyond radius 2.8.
      if (m.focus > 0.999 && m.focus <= 1) {
        if (light) gl.clearColor(0.98, 0.984, 0.988, 1)
        else gl.clearColor(0.102, 0.102, 0.12, 1)
        gl.clear(gl.COLOR_BUFFER_BIT)
        const y = h * 0.52 - (h * 0.02 + Math.min(152, h * 0.207)) * m.focus
        const r = Math.min(60, h * 0.077) * m.focus
        const extent = 2.81 / (1 - 0.059 * m.typing) + 0.23 * Math.abs(m.grab) + 0.07
        const dx = (w * 0.423 * (1 - m.focus) + r) * extent,
          dy = (h * 0.383 * (1 - m.focus) + r) * extent
        gl.enable(gl.SCISSOR_TEST)
        gl.scissor(
          Math.floor(((w * 0.5 - dx) * width) / w) - 1,
          Math.floor(((h - y - dy) * height) / h) - 1,
          Math.ceil((2 * dx * width) / w) + 3,
          Math.ceil((2 * dy * height) / h) + 3,
        )
      }
      gl.drawArrays(gl.TRIANGLES, 0, 3)
      gl.disable(gl.SCISSOR_TEST)
      if (density < 1) {
        gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, null)
        gl.blitFramebuffer(0, 0, width, height, 0, 0, W, H, gl.COLOR_BUFFER_BIT, gl.LINEAR)
        gl.bindFramebuffer(gl.FRAMEBUFFER, null)
      }
      fence = gl.fenceSync(gl.SYNC_GPU_COMMANDS_COMPLETE, 0)
      gl.flush()
      return true
    },
    close() {
      if (fence) gl.deleteSync(fence)
      gl.deleteRenderbuffer(color)
      gl.deleteFramebuffer(target)
      gl.deleteProgram(program)
      // Free the backing surface when a new conversation replaces Home.
      // Do not lose a context remounted by React in the same commit.
      queueMicrotask(() => {
        if (!canvas.isConnected && !gl.isContextLost()) gl.getExtension('WEBGL_lose_context')?.loseContext()
      })
    },
  }
}
