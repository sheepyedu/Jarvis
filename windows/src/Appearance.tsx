import React from 'react'
import { Check } from 'lucide-react'
import './Appearance.css'

const tones = {
  system: ['跟随系统', 'System', 'conic-gradient(#ee5a63,#f4bf4a,#60ba60,#46cdd5,#3478f6,#9c57df,#ee5a63)'],
  blue: ['海蓝', 'Blue', '#3478f6'],
  violet: ['紫罗兰', 'Violet', '#7d50f4'],
  jade: ['翡翠', 'Jade', '#059e85'],
  coral: ['珊瑚', 'Coral', '#f25c47'],
  graphite: ['石墨', 'Graphite', '#787d89'],
}
// Compute relative luminance after sRGB decoding, including the rounding
// that will be applied when the color is rendered.
function luminance(rgb: number[]) {
  const [r, g, b] = rgb.map((v) => {
    const c = v / 255
    return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4
  })
  return 0.2126 * r + 0.7152 * g + 0.0722 * b
}
function readable(rgb: number[], minimum: number, maximum: number) {
  const initial = luminance(rgb)
  if (initial >= minimum && initial <= maximum) return rgb
  const lighter = initial < minimum
  let low = 0,
    high = 1
  const mix = (fraction: number) => rgb.map((c) => Math.round(c + ((lighter ? 255 : 0) - c) * fraction))
  for (let i = 0; i < 12; i++) {
    const mid = (low + high) / 2
    const value = luminance(mix(mid))
    if (lighter ? value < minimum : value > maximum) low = mid
    else high = mid
  }
  return mix(high)
}
export function applyTone(root: HTMLElement, selected: string, system: string, light: boolean) {
  const custom = selected && selected !== 'system' && Object.hasOwn(tones, selected)
  const tint = custom ? tones[selected][2] : /^#[0-9a-f]{6}$/i.test(system || '') ? system : tones.blue[2]
  const rgb = tint
    .slice(1)
    .match(/../g)
    .map((v) => parseInt(v, 16))
  const css = (channels: number[]) => 'rgb(' + channels.join(',') + ')'
  // Filled controls have white labels in both appearances. Accent text
  // instead needs contrast against panels, including tinted card surfaces.
  root.style.setProperty('--tone', tint)
  root.style.setProperty('--blue', css(readable(rgb, 0.155, 0.17)))
  root.style.setProperty('--accent', css(light ? readable(rgb, 0, 0.145) : readable(rgb, 0.325, 1)))
  root.style.setProperty('accent-color', 'var(--blue)')
}
export function Appearance({ settings: s, update, t }: any) {
  const selected = Object.hasOwn(tones, s.tone) ? s.tone : 'system'
  const themes = [
    ['system', t('跟随系统', 'System')],
    ['light', t('浅色', 'Light')],
    ['dark', t('深色', 'Dark')],
  ]
  return (
    <>
      <div className="j-appearance">
        <strong>{t('外观', 'Appearance')}</strong>
        <div className="j-themes" role="group" aria-label={t('外观', 'Appearance')}>
          {themes.map(([value, name]) => (
            <button
              key={value}
              type="button"
              data-theme={value}
              aria-pressed={s.theme === value}
              onClick={() => update({ theme: value })}
            >
              <span className="j-thumbnail" aria-hidden="true">
                <i />
                <span>
                  <i />
                  <i />
                  <i />
                  <i />
                </span>
              </span>
              {name}
            </button>
          ))}
        </div>
      </div>
      <div className="sp-card sp-colors">
        <div className="j-tone-row" role="group" aria-label={t('强调色', 'Accent color')}>
          <span>{t('强调色', 'Accent color')}</span>
          <small>{t(tones[selected][0], tones[selected][1])}</small>
          {Object.entries(tones).map(([id, [zh, en, fill]]) => (
            <button
              key={id}
              className="j-tone"
              data-tone={id}
              type="button"
              title={t(zh, en)}
              aria-label={t(zh, en)}
              aria-pressed={selected === id}
              style={{ background: fill }}
              onClick={() => update({ tone: id })}
            >
              {selected === id && <Check size={16} strokeWidth={3} />}
            </button>
          ))}
        </div>
        <label className="sp-language">
          {t('界面语言', 'Language')}
          <select
            aria-label="Language"
            size={2}
            value={s.lang}
            onChange={(e) => update({ lang: e.target.value })}
          >
            <option value="zh">{t('简体中文', 'Simplified Chinese')}</option>
            <option value="en">English</option>
          </select>
        </label>
      </div>
    </>
  )
}
