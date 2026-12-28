import { vectorSurface } from './AuroraVector'
// Limit backing pixels on software adapters, never the logical coordinates.
// The dimensions adapt slowly to sustained load rather than a single slow draw.
if (typeof document === 'undefined') {
  const surface = new OffscreenCanvas(1, 1)
  const renderer = vectorSurface(surface)
  let budget = 900000,
    elapsed = 0,
    frames = 0
  self.onmessage = ({ data: { w, h, light, m, width, height } }) => {
    try {
      const scale = Math.min(1, Math.sqrt(budget / (width * height)))
      const pw = Math.max(1, Math.round(width * scale)),
        ph = Math.max(1, Math.round(height * scale))
      if (surface.width !== pw) surface.width = pw
      if (surface.height !== ph) surface.height = ph
      const t = performance.now()
      if (!renderer.paint(w, h, light, m, false)) throw Error('Canvas 2D unavailable')
      const bitmap = surface.transferToImageBitmap()
      elapsed += performance.now() - t
      if (++frames === 12) {
        if (elapsed > 12 * 47) budget = Math.max(440000, Math.round(budget * 0.74))
        else if (elapsed < 12 * 22) budget = Math.min(1650000, Math.round(budget * 1.18))
        frames = 0
        elapsed = 0
      }
      self.postMessage({ bitmap, w, h, light }, { transfer: [bitmap] })
    } catch {
      self.postMessage({ failed: true })
    }
  }
}
// Bundlers without Vite's worker transform use the main-thread fallback.
export default class DirectOnly {
  constructor() {
    throw Error('Worker bundle unavailable')
  }
}
