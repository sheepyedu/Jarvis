import type { Frame, Surface } from './AuroraShader'
const { sin, cos, abs, min, max, exp, hypot, PI } = Math
const clamp = (n: number, low = 0, high = 1) => max(low, min(high, n))
const smooth = (t: number) => t * t * (3 - 2 * t)
const mix = (a: number, b: number, t: number) => a + (b - a) * t

// The same first filament as the fragment program and UpdateFlight in
// UpdateCloud.swift. A lens or click changes the polar angle as well as r.
function ridge(a: number, t: number, r: number, phase = 0, k = 0) {
  const u = a + 0.29 * t + phase + 0.35 * sin(0.42 * t + phase) + 0.32 * (r - 1)
  const radius =
    0.967 +
    0.028 * cos(0.79 * t) +
    0.106 * sin(u) +
    0.102 * sin(2 * a - 0.39 * t + phase * 0.82) +
    0.074 * cos(3 * a + 0.17 * t + phase * 0.47) +
    0.043 * sin(4 * a + 0.63 * t + phase + sin(u)) +
    0.024 * cos(5 * a - 0.17 * t + phase)
  if (phase !== 0) return radius
  const limit = 1.108 - 0.098 * smooth(clamp((-sin(a) - 0.65) / 0.35))
  return mix(limit - 0.09 * Math.log1p(exp((limit - radius) / 0.09)), radius, k)
}
export function orbit(a: number, w: number, h: number, m: Frame) {
  if (m.grab <= 0.0001 && m.age >= 3) {
    let r = 1
    for (let i = 0; i < 4; i++) r = ridge(a, m.time, r)
    return r
  }
  const x = (m.x / w - 0.5) / 0.423,
    y = (m.y / h - 0.52) / 0.383
  const x0 = (m.originX / w - 0.5) / 0.423,
    y0 = (m.originY / h - 0.52) / 0.383
  let lo = 0.56,
    hi = 1.42,
    below = 0,
    above = 0
  for (let i = 0; i < 11; i++) {
    const r = (lo + hi) * 0.5,
      px = cos(a) * r,
      py = sin(a) * r,
      dx = px - x,
      dy = py - y
    const force = m.grab * 2 ** (-1.45 * 1.86 * 1.86 * (dx * dx + dy * dy))
    const ox = px - x0,
      oy = py - y0,
      wave = (hypot(ox, oy) - 1.48 * m.age) * 4
    const click = 0.16 * 2 ** (-1.45 * wave * wave - 2.9 * m.age)
    const u = px + (0.58 * dx + 0.25 * dy) * force - 0.074 * m.grab * clamp(x, -1, 1) - ox * click
    const v = py + (0.58 * dy - 0.25 * dx) * force - 0.074 * m.grab * clamp(y, -1, 1) - oy * click
    const rho = hypot(u, v) * (1 - 0.059 * m.typing)
    const delta = rho - ridge(Math.atan2(v, u), m.time, rho)
    if (delta < 0) {
      lo = r
      below = delta
    } else {
      hi = r
      above = delta
    }
  }
  return above > below ? mix(lo, hi, -below / (above - below)) : (lo + hi) * 0.5
}
// A non-WebGL machine can still animate the same three strands and lens.
// Build the strokes in CSS points. Broad low-opacity washes supply the glow.
export function vectorSurface(c: HTMLCanvasElement | OffscreenCanvas): Surface {
  const ctx = c.getContext('2d', { alpha: false }) as
    | CanvasRenderingContext2D
    | OffscreenCanvasRenderingContext2D
  const wash = typeof document === 'undefined' ? new OffscreenCanvas(1, 1) : document.createElement('canvas')
  const haze = wash.getContext('2d') as CanvasRenderingContext2D | OffscreenCanvasRenderingContext2D
  const pigment = (a: number, t: number, shift: number, light: boolean) => {
    const purple = smooth(clamp((sin(a + 0.31 * t + shift) + 0.82) / 1.56))
    const cool = 0.5 + 0.5 * cos(2 * a - 0.24 * t + shift * 1.45)
    const R = mix(mix(0.05, 0.025, cool), mix(0.455, 0.892, cool), purple)
    const G = mix(mix(0.195, 0.86, cool), mix(0.09, 0.185, cool), purple)
    return light
      ? [Math.round(92 + 72 * R), Math.round(130 + 78 * G), 250]
      : [Math.round(R * 255), Math.round(G * 255), 255]
  }
  return {
    fps: 20,
    close() {},
    paint(w, h, light, m) {
      if (!ctx || !haze) return false
      ctx.setTransform(c.width / w, 0, 0, c.height / h, 0, 0)
      ctx.globalCompositeOperation = 'source-over'
      ctx.globalAlpha = 1
      ctx.filter = 'none'
      ctx.fillStyle = light ? '#fafbfd' : '#1a1a1f'
      ctx.fillRect(0, 0, w, h)
      const k = m.focus,
        t = m.time,
        r = min(60, h * 0.077),
        cx = w / 2,
        cy = mix(h * 0.52, h * 0.5 - min(152, h * 0.207), k)
      const ax = mix(w * 0.423, r, k),
        ay = mix(h * 0.383, r, k)
      // Subtle window-edge atmospheric rim/halo matching Aurora.swift (fades out as k -> 1).
      const rimStrength = 1 - k
      if (rimStrength > 0.01) {
        const depth = min(84, min(w, h) * 0.14)
        const edges: [number, number, number, number, number, number, number, number, number][] = [
          [0, 0, 0, depth, 0, 0, w, depth, -PI / 2],
          [0, h, 0, h - depth, 0, h - depth, w, depth, PI / 2],
          [0, 0, depth, 0, 0, 0, depth, h, PI],
          [w, 0, w - depth, 0, w - depth, 0, depth, h, 0],
        ]
        ctx.globalCompositeOperation = light ? 'source-over' : 'lighter'
        for (const [x0, y0, x1, y1, rx, ry, rw, rh, angle] of edges) {
          const [R, G, B] = pigment(angle, 0.52 * t, 0.7, light)
          const pulse = 0.32 + 0.68 * abs(cos(1.5 * angle + 0.3 * t))
          const alpha = (light ? 0.14 : 0.17) * rimStrength * pulse
          const grad = ctx.createLinearGradient(x0, y0, x1, y1)
          grad.addColorStop(0, `rgba(${R},${G},${B},${alpha.toFixed(4)})`)
          grad.addColorStop(0.32, `rgba(${R},${G},${B},${(alpha * 0.45).toFixed(4)})`)
          grad.addColorStop(1, `rgba(${R},${G},${B},0)`)
          ctx.fillStyle = grad
          ctx.fillRect(rx, ry, rw, rh)
        }
      }
      // Blur only a small secondary buffer. The hairlines stay full-resolution.
      const sx = max(1, Math.ceil(w / 5)),
        sy = max(1, Math.ceil(h / 5))
      if (wash.width !== sx || wash.height !== sy) {
        wash.width = sx
        wash.height = sy
      }
      haze.setTransform(sx / w, 0, 0, sy / h, 0, 0)
      haze.clearRect(0, 0, w, h)
      // Avoid additive wash blowout to white in light mode (which vanishes under multiply).
      haze.globalCompositeOperation = light ? 'source-over' : 'lighter'
      haze.lineJoin = 'round'
      ctx.globalCompositeOperation = light ? 'multiply' : 'lighter'
      ctx.lineJoin = 'round'
      const hx = (m.x - cx) / max(1, ax),
        hy = (m.y - cy) / max(1, ay)
      const ox0 = (m.originX - cx) / max(1, ax),
        oy0 = (m.originY - cy) / max(1, ay)
      const shiftX = 0.074 * m.grab * clamp(hx, -1, 1),
        shiftY = 0.074 * m.grab * clamp(hy, -1, 1)
      const typeScale = 1 + 0.059 * m.typing
      for (let band = 0; band < 3; band++) {
        const phase = band * 2.0943951
        const ink = ctx.createConicGradient(0, cx, cy)
        for (let j = 0; j <= 32; j++) {
          const a = Math.atan2(sin((j * PI) / 16) / ay, cos((j * PI) / 16) / ax),
            shift = phase * 0.38 - 0.94
          const [R, G, B] = pigment(a, t, shift, light)
          ink.addColorStop(j / 32, `rgb(${R},${G},${B})`)
        }
        const coords: { bx: number; by: number; fx: number; fy: number }[] = []
        for (let j = 0; j < 192; j++) {
          const a = (j * PI) / 96,
            ca = cos(a),
            sa = sin(a),
            u = a + 0.29 * t + phase + 0.35 * sin(0.42 * t + phase)
          const v = 2 * a - 0.39 * t + phase * 0.82,
            z = 3 * a + 0.17 * t + phase * 0.47
          const fold = sin(u + 1.35 * sin(v + 0.6)) * 0.115 + 0.093 * cos(v + 0.59 * sin(z))
          let nx: number, ny: number
          if (!band && k < 0.001) {
            const radius = orbit(a, w, h, m)
            nx = ca * radius
            ny = sa * radius
          } else {
            const radius = ridge(a, t, 1, phase, k)
            const px = ca * radius,
              py = sa * radius
            // Subtle mouse lens vortex + click ripple applied smoothly across all 3 bands.
            const rx = px - hx,
              ry = py - hy
            const force = m.grab > 0.0001 ? m.grab * 2 ** (-1.45 * 1.86 * 1.86 * (rx * rx + ry * ry)) : 0
            const vortex = force / (1 + 0.78 * force)
            const ox = px - ox0,
              oy = py - oy0
            const clickDist = hypot(ox, oy)
            const push =
              m.age < 3 ? 0.16 * 2 ** (-1.45 * ((clickDist - 1.48 * m.age) * 4) ** 2 - 2.9 * m.age) : 0
            nx = (px - (0.52 * rx + 0.22 * ry) * vortex + shiftX + ox * push) * typeScale
            ny = (py - (0.52 * ry - 0.22 * rx) * vortex + shiftY + oy * push) * typeScale
          }
          coords.push({ bx: cx + ax * nx, by: cy + ay * ny, fx: ax * ca * fold, fy: ay * sa * fold })
        }
        const stroke = (
          target: CanvasRenderingContext2D | OffscreenCanvasRenderingContext2D,
          p: number,
          width: number,
          alpha: number,
          blur = 0,
        ) => {
          target.beginPath()
          for (const q of coords) target.lineTo(q.bx + p * q.fx, q.by + p * q.fy)
          target.closePath()
          target.strokeStyle = ink
          target.lineWidth = width
          target.globalAlpha = alpha
          target.filter = blur ? 'blur(' + blur + 'px)' : 'none'
          target.stroke()
        }
        const ribbon = (p0: number, p1: number, alpha: number) => {
          ctx.beginPath()
          for (let j = 0; j < coords.length; j++) {
            const q = coords[j]
            if (j === 0) ctx.moveTo(q.bx + p0 * q.fx, q.by + p0 * q.fy)
            else ctx.lineTo(q.bx + p0 * q.fx, q.by + p0 * q.fy)
          }
          ctx.closePath()
          for (let j = coords.length - 1; j >= 0; j--) {
            const q = coords[j]
            if (j === coords.length - 1) ctx.moveTo(q.bx + p1 * q.fx, q.by + p1 * q.fy)
            else ctx.lineTo(q.bx + p1 * q.fx, q.by + p1 * q.fy)
          }
          ctx.closePath()
          ctx.fillStyle = ink
          ctx.globalAlpha = alpha
          ctx.filter = 'none'
          ctx.fill('evenodd')
        }
        stroke(haze, 0.15, 0.54 * ay, light ? 0.2 : 0.22, ay * 0.055)
        stroke(haze, 0.45, 0.19 * ay, light ? 0.24 : 0.26, ay * 0.016)
        stroke(haze, 0.12, 0.055 * ay, light ? 0.3 : 0.36, ay * 0.005)
        // Soft translucent layered aurora veil instead of harsh stepped contour lines.
        ribbon(0, 1, light ? 0.055 : 0.075)
        ribbon(0.05, 0.68, light ? 0.05 : 0.07)
        ribbon(0.18, 0.92, light ? 0.035 : 0.048)
        stroke(ctx, 0.94, max(1.1, ay * 0.007), light ? 0.1 : 0.14)
        stroke(ctx, 0, max(2.4, ay * 0.02), light ? 0.14 : 0.17)
        stroke(ctx, 0, 1.45, light ? 0.52 : 0.6)
        if (!light) {
          ctx.strokeStyle = '#c8e4ff'
          ctx.lineWidth = 0.85
          ctx.globalAlpha = 0.3
          ctx.stroke()
        }
      }
      ctx.filter = 'none'
      ctx.globalAlpha = light ? 0.44 : 0.64
      ctx.drawImage(wash, 0, 0, w, h)
      return true
    },
  }
}
