import React, { useEffect, useMemo, useRef, useState } from 'react'
import {
  Camera,
  ChevronRight,
  LockKeyhole,
  Pencil,
  Plus,
  RefreshCw,
  Sparkles,
  Trash2,
  X,
} from 'lucide-react'
import { call, toast } from './api'
import './PeopleProfile.css'

type Profile = { version: number; heat: number | null; hasPhoto: boolean }
type Request = { id: string; version: number }
type Draft = { portrait?: string | null; heatOverride?: number | null; preview?: string }
type T = (zh: string, en: string) => string
const edge = 192

export function distanceScore(heat: number | null | undefined, count: number | undefined) {
  if (heat != null) return heat / 100
  return count == null ? -1 : 1 - Math.pow(1 + Math.max(0, count) / 9, -0.58)
}

// Read dimensions before invoking the decoder, including progressive JPEGs
// whose EXIF and color-profile segments may precede the frame header.
export function checkDimensions(bytes: ArrayBuffer) {
  const view = new DataView(bytes)
  let width = 0,
    height = 0
  if (
    view.getUint32(0) === 0x89504e47 &&
    view.getUint32(4) === 0x0d0a1a0a &&
    view.getUint32(8) === 13 &&
    view.getUint32(12) === 0x49484452
  ) {
    width = view.getUint32(16)
    height = view.getUint32(20)
  } else if (view.getUint16(0) === 0xffd8) {
    let pos = 2
    while (pos + 4 <= view.byteLength && view.getUint8(pos++) === 255) {
      while (view.getUint8(pos) === 255) pos++
      const marker = view.getUint8(pos++)
      if (marker === 0xda || marker === 0xd9) break
      const n = view.getUint16(pos)
      if (n < 2 || pos + n > view.byteLength) break
      if ([0xc0, 0xc1, 0xc2].includes(marker) && n >= 8) {
        width = view.getUint16(pos + 5)
        height = view.getUint16(pos + 3)
        break
      }
      pos += n
    }
  }
  if (!width || !height || width > 20000 || height > 20000 || width * height > 100000000)
    throw Error('invalid_portrait')
}
async function thumbnail(file: File) {
  if (!file.size || file.size > 32 * 1024 * 1024) throw Error('invalid_portrait')
  const bytes = await file.arrayBuffer()
  checkDimensions(bytes)
  const image = await createImageBitmap(new Blob([bytes]), { imageOrientation: 'from-image' })
  try {
    const surface = document.createElement('canvas')
    surface.width = surface.height = edge
    const ctx = surface.getContext('2d', { alpha: false })!
    const side = Math.min(image.width, image.height)
    ctx.fillStyle = '#ededed'
    ctx.fillRect(0, 0, edge, edge)
    ctx.imageSmoothingQuality = 'high'
    ctx.drawImage(image, (image.width - side) / 2, (image.height - side) / 2, side, side, 0, 0, edge, edge)
    const raw = ctx.getImageData(0, 0, edge, edge).data
    let pixelText = ''
    for (let start = 0; start < raw.length; start += 8192)
      pixelText += String.fromCharCode(...raw.subarray(start, start + 8192))
    return { portrait: btoa(pixelText), preview: surface.toDataURL('image/jpeg', 0.86) }
  } finally {
    image.close()
  }
}

type Waiting = { item: Request; receive: (url: string) => void; active: boolean }
const waiting = new Set<Waiting>()
let task: number | undefined
function queue(item: Request, receive: (url: string) => void) {
  const entry = { item, receive, active: true }
  waiting.add(entry)
  task ??= window.setTimeout(() => {
    task = undefined
    const batch = Array.from(waiting)
    waiting.clear()
    for (let start = 0; start < batch.length; start += 24) {
      const part = batch.slice(start, start + 24)
      call('life.people.portraits', { items: part.map((e) => e.item) })
        .then((data) => {
          for (const e of part) if (e.active && data[e.item.id]) e.receive(data[e.item.id])
        })
        .catch(() => {})
    }
  }, 0)
  return () => {
    entry.active = false
    waiting.delete(entry)
  }
}
export function Portrait({
  row,
  profile,
  children,
}: React.PropsWithChildren<{ row: Request; profile?: Profile }>) {
  const [picture, set] = useState<{ key: string; url: string }>()
  const ref = useRef<HTMLSpanElement>(null)
  const enabled = profile?.hasPhoto && row.version === profile.version
  const key = row.id + ':' + row.version
  useEffect(() => {
    if (!enabled) return
    let cancel: () => void
    const observer = new IntersectionObserver(([e]) => {
      if (e.isIntersecting) {
        observer.disconnect()
        cancel = queue({ id: row.id, version: row.version }, (url) => set({ key, url }))
      }
    })
    observer.observe(ref.current!)
    return () => {
      observer.disconnect()
      cancel?.()
    }
  }, [enabled, key])
  if (!enabled) return <>{children}</>
  return (
    <span className="pp-photo" ref={ref}>
      {picture?.key === key ? <img alt="" draggable={false} src={picture.url} /> : children}
    </span>
  )
}

export function PersonOptions({
  row,
  profile,
  draft,
  change,
  busy,
  loading,
  count,
  t,
}: {
  row: any
  profile?: Profile
  draft: Draft
  change: React.Dispatch<React.SetStateAction<Draft>>
  busy: boolean
  loading: (v: boolean) => void
  count?: number
  t: T
}) {
  const input = useRef<HTMLInputElement>(null)
  const request = useRef(0)
  useEffect(
    () => () => {
      request.current++
      loading(false)
    },
    [],
  )
  const heat = draft.heatOverride === undefined ? profile?.heat : draft.heatOverride
  const hasPhoto = draft.portrait === undefined ? profile?.hasPhoto : !!draft.portrait
  const choose = async (file?: File) => {
    if (!file) return
    const id = ++request.current
    loading(true)
    try {
      const result = await thumbnail(file)
      if (id === request.current) change((old) => ({ ...old, ...result }))
    } catch {
      if (id === request.current)
        toast(
          t(
            '无法读取头像。请选择 32 MB 以内的本机 JPEG 或 PNG 图片。',
            'Choose a local JPEG or PNG image up to 32 MB.',
          ),
        )
    } finally {
      if (id === request.current) loading(false)
    }
  }
  return (
    <div className="lf-box lf-stack pp-options">
      <div className="lf-row lf-wrap">
        <input
          type="file"
          data-testid="portrait-file"
          hidden
          ref={input}
          accept="image/png,image/jpeg"
          disabled={busy}
          onChange={(e) => {
            const file = e.target.files?.[0]
            e.target.value = ''
            void choose(file)
          }}
        />
        <button
          type="button"
          disabled={busy}
          className="pp-avatar"
          aria-label={t('选择头像', 'Choose photo')}
          onClick={() => input.current?.click()}
        >
          {draft.preview ? (
            <img alt="" src={draft.preview} />
          ) : hasPhoto ? (
            <Portrait row={row} profile={profile}>
              <Camera size={19} />
            </Portrait>
          ) : (
            <Camera size={19} />
          )}
        </button>
        <button type="button" disabled={busy} onClick={() => input.current?.click()}>
          {busy
            ? t('处理中…', 'Processing…')
            : hasPhoto
              ? t('更换头像', 'Change photo')
              : t('添加头像', 'Add photo')}
        </button>
        {hasPhoto && (
          <button
            type="button"
            className="lf-danger"
            disabled={busy}
            onClick={() => change((old) => ({ ...old, portrait: null, preview: '' }))}
          >
            {t('移除头像', 'Remove photo')}
          </button>
        )}
        <small>{t('仅在本机保存缩略图', 'Thumbnail stored on this device only')}</small>
      </div>
      <div className="lf-row lf-wrap">
        <label>
          <input
            type="checkbox"
            checked={heat != null}
            onChange={(e) => {
              const next = e.target.checked
                ? count == null
                  ? 50
                  : Math.round(100 * distanceScore(null, count))
                : null
              change((old) => ({ ...old, heatOverride: next }))
            }}
          />
          {t('手动调整距离', 'Set distance manually')}
        </label>
        {heat != null ? (
          <>
            <small>{t('远', 'Far')}</small>
            <input
              className="lf-grow"
              type="range"
              min={0}
              max={100}
              step={1}
              aria-label={t('手动调整距离，越大越近', 'Higher values place this person closer')}
              value={heat}
              onChange={(e) => {
                const n = Number(e.target.value)
                change((old) => ({ ...old, heatOverride: n }))
              }}
            />
            <small>{t('近', 'Near')}</small>
            <b>{heat}</b>
          </>
        ) : (
          <small>{t('按可用的近期私聊统计排列', 'Use recent direct message counts when available')}</small>
        )}
      </div>
    </div>
  )
}

const SOURCE_LABELS: Record<string, [string, string]> = {
  wechat: ['微信', 'WeChat'],
  'wechat-export': ['微信导入', 'WeChat Export'],
  feishu: ['飞书', 'Feishu'],
  messages: ['信息', 'Messages'],
  imessage: ['信息', 'Messages'],
  whatsapp: ['WhatsApp', 'WhatsApp'],
  email: ['邮件', 'Email'],
  gmail: ['Gmail', 'Gmail'],
  mail: ['邮件', 'Email'],
  imap: ['邮件', 'Email'],
  eml: ['邮件', 'Email'],
  wecom: ['企业微信', 'WeCom'],
}

function sampleSparkline(total: number): Array<{ key: string; n: number }> {
  const days: Array<{ key: string; n: number }> = []
  const now = Date.now()
  let remaining = Math.max(0, Math.round(total || 0))
  for (let i = 29; i >= 0; i--) {
    const d = new Date(now - i * 86400000)
    const key = [
      d.getFullYear(),
      String(d.getMonth() + 1).padStart(2, '0'),
      String(d.getDate()).padStart(2, '0'),
    ].join('-')
    const weight = ((i * 7 + 3) % 5) === 0 ? 2 : (i % 3 === 0 ? 1 : 0)
    const n = remaining > 0 ? Math.min(remaining, Math.max(0, Math.round((total / 18) * weight))) : 0
    remaining = Math.max(0, remaining - n)
    days.push({ key, n })
  }
  if (remaining > 0 && days.length) days[days.length - 1].n += remaining
  return days
}

export function PeopleProfile({
  item,
  profile,
  rows,
  close,
  edit,
  rename,
  remove,
  add,
  count,
  frequency,
  preview = false,
  en = false,
  t,
  date,
  status,
}: any) {
  const [limit, more] = useState(10)
  const [summaryData, setSummaryData] = useState<any>(null)
  const [loadingSummary, setLoadingSummary] = useState(false)
  const [enhancing, setEnhancing] = useState(false)
  useEffect(() => {
    if (preview || !item?.id) {
      setSummaryData(null)
      setLoadingSummary(false)
      return
    }
    let alive = true
    setLoadingSummary(true)
    call('life.people.summary', { id: item.id, english: !!en })
      .then((res) => {
        if (alive) setSummaryData(res)
      })
      .catch(() => {
        if (alive) setSummaryData(null)
      })
      .finally(() => {
        if (alive) setLoadingSummary(false)
      })
    return () => {
      alive = false
    }
  }, [item?.id, item?.version, preview, en])
  const related = useMemo(() => {
    const linked = new Set(item.links)
    return rows.filter(
      (r) => r.id !== item.id && !r.frozen && (linked.has(r.id) || r.links?.includes(item.id)),
    )
  }, [rows, item])
  const role = item.fields['关系与角色'] || item.fields['Relationship & role'] || item.fields[0] || status
  const freq = summaryData?.frequency || frequency || null
  const totalCount =
    profile?.heat != null
      ? null
      : freq?.total > 0
        ? freq.total
        : count != null
          ? count
          : freq?.total != null
            ? freq.total
            : preview && item.sampleInteractions != null
              ? item.sampleInteractions
              : null
  const sparkDays: Array<{ key: string; n: number }> = useMemo(() => {
    if (Array.isArray(freq?.days) && freq.days.length) return freq.days
    if (preview && item.sampleInteractions != null) return sampleSparkline(item.sampleInteractions)
    return []
  }, [freq?.days, preview, item.sampleInteractions])
  const peakDay = useMemo(() => Math.max(1, ...sparkDays.map((d) => d.n || 0)), [sparkDays])
  const bySource = useMemo(() => {
    if (freq?.bySource && Object.keys(freq.bySource).length) return Object.entries<number>(freq.bySource)
    if (preview && item.sampleInteractions != null) return [['wechat', item.sampleInteractions]] as [string, number][]
    return []
  }, [freq?.bySource, preview, item.sampleInteractions])
  const sampleSummaryText = useMemo(() => {
    if (!preview) return ''
    const grp = item.peopleGroup === 'family' ? t('亲人', 'Family') : t('朋友', 'Friends')
    const base = en
      ? `${item.title}${role ? ` (${role})` : ''} is in your ${grp} circle. ${item.sampleInteractions ?? 0} sample interactions in the past 30 days. ${item.body || ''}`
      : `${item.title}${role ? `（${role}）` : ''}属于「${grp}」分组，近 30 天示例联系 ${item.sampleInteractions ?? 0} 次。${item.body || ''}`
    return base.trim()
  }, [preview, item, role, en, t])
  const summaryText = preview ? sampleSummaryText : summaryData?.summary || ''
  const refreshAI = async () => {
    if (preview || enhancing || !item?.id) return
    setEnhancing(true)
    try {
      const res = await call('life.people.summary', { id: item.id, english: !!en, ai: true, refresh: true })
      setSummaryData(res)
    } catch {
      toast(t('暂时无法生成 AI 摘要，已显示本机整理摘要。', 'AI summary unavailable; showing local summary.'))
    } finally {
      setEnhancing(false)
    }
  }
  return (
    <aside className="pp-sidebar lf-card" aria-label={t('人物资料', 'Profile')} data-testid="people-profile">
      <div className="pp-detail">
        <button
          type="button"
          className="pp-close"
          aria-label={t('收起详情', 'Close details')}
          onClick={close}
        >
          <X size={15} />
        </button>
        <div className="pp-avatar" aria-hidden="true">
          <Portrait row={item} profile={profile}>
            {Array.from(item.title).slice(0, 2).join('')}
          </Portrait>
        </div>
        <h2>{item.title}</h2>
        <small>{role}</small>
        <div className="lf-row lf-wrap">
          <small>{item.peopleGroup === 'family' ? t('亲人', 'Family') : t('朋友', 'Friends')}</small>
          {preview && <small className="pp-pill">{t('示例资料', 'Sample profile')}</small>}
          {item.isPrivate && (
            <small>
              <LockKeyhole size={13} />
              {t('私密', 'Private')}
            </small>
          )}
          {!preview && item.source === 'dream' && <small>Dreaming</small>}
        </div>
        {!preview && (
          <div className="lf-row lf-wrap">
            <button type="button" onClick={rename}>
              <Pencil size={14} />
              {t('重命名与分组', 'Rename and group')}
            </button>
            <button
              type="button"
              className="lf-danger"
              aria-label={t('删除人物', 'Delete person')}
              onClick={remove}
            >
              <Trash2 size={15} />
            </button>
          </div>
        )}
        <div className="pp-section pp-summary-card lf-stack" data-testid="people-summary">
          <div className="lf-row">
            <Sparkles size={14} className="pp-accent-icon" />
            <b className="lf-grow">{t('关系摘要', 'Relationship summary')}</b>
            {!preview && (
              <button
                type="button"
                className="pp-mini-btn"
                disabled={enhancing || loadingSummary}
                title={t('用 AI 重新提炼关系摘要', 'Refresh AI summary')}
                onClick={refreshAI}
              >
                <RefreshCw size={12} className={enhancing ? 'lf-spin' : ''} />
                {summaryData?.mode === 'ai' ? 'AI' : t('提炼', 'AI')}
              </button>
            )}
          </div>
          <p className="pp-summary-text">
            {loadingSummary && !summaryText
              ? t('正在整理人物脉络…', 'Summarizing relationship context…')
              : summaryText || item.body || t('暂无摘要信息', 'No summary yet')}
          </p>
          {(summaryData?.sharedProjects?.length > 0 || summaryData?.sharedTasks?.length > 0) && (
            <div className="pp-chip-row">
              {summaryData.sharedProjects.slice(0, 3).map((proj: any) => (
                <button
                  type="button"
                  key={proj.id}
                  className="pp-pill pp-pill-link"
                  onClick={() => {
                    const target = rows.find((r: any) => r.id === proj.id)
                    if (target) edit(target)
                  }}
                >
                  {t('项目', 'Project')} · {proj.title}
                </button>
              ))}
              {summaryData.sharedTasks.slice(0, 2).map((task: any) => (
                <button
                  type="button"
                  key={task.id}
                  className="pp-pill pp-pill-link"
                  onClick={() => {
                    const target = rows.find((r: any) => r.id === task.id)
                    if (target) edit(target)
                  }}
                >
                  {t('任务', 'Task')} · {task.title}
                </button>
              ))}
            </div>
          )}
        </div>
        <div className="pp-section pp-freq-card lf-stack" data-testid="people-frequency">
          <div className="lf-row">
            <b className="lf-grow">{t('近 30 天联系频率', '30-day frequency')}</b>
            <small className="pp-freq-badge">
              {profile?.heat != null
                ? t('手动 · ', 'Manual · ') + profile.heat
                : totalCount != null
                  ? t(totalCount + ' 次', totalCount + ' msgs')
                  : t('暂无统计', 'No data')}
            </small>
          </div>
          {bySource.length > 0 && profile?.heat == null && (
            <div className="pp-chip-row">
              {bySource.map(([src, n]) => {
                const pair = SOURCE_LABELS[src]
                const label = pair ? t(pair[0], pair[1]) : src
                return (
                  <small key={src} className="pp-pill">
                    {label} · {n}
                  </small>
                )
              })}
            </div>
          )}
          {sparkDays.length > 0 && profile?.heat == null && (
            <div className="pp-spark-wrap" aria-label={t('近 30 天联系趋势', '30-day contact sparkline')}>
              <div className="pp-sparkline">
                {sparkDays.map((d) => (
                  <i
                    key={d.key}
                    data-empty={!d.n || undefined}
                    style={{ height: d.n ? Math.max(4, Math.round((d.n / peakDay) * 28)) : 2 }}
                    title={`${d.key} · ${d.n}`}
                  />
                ))}
              </div>
              <div className="pp-spark-axis">
                <small>{t('30 天前', '30d ago')}</small>
                <small>{t('今天', 'Today')}</small>
              </div>
            </div>
          )}
          <small>
            {profile?.heat != null
              ? t('手动设置，100 为最近', 'Manual position, closer at 100')
              : preview
                ? t('示例数据 · 连接微信或飞书后自动更新', 'Sample data · updates after connecting WeChat or Feishu')
                : totalCount != null && totalCount > 0
                  ? t('统计自本机已同步的微信、飞书、信息与邮件记录', 'Computed from local WeChat, Feishu, Messages & Email records')
                  : t('暂无近 30 天联系记录', 'No recent 30-day contact records')}
          </small>
        </div>
        <div className="pp-section lf-stack">
          <div className="lf-row">
            <b className="lf-grow">{t('人物笔记', 'Notes')}</b>
            <small>{date}</small>
          </div>
          <p>{item.body || t('暂无笔记', 'No notes yet')}</p>
          <div className="lf-row">
            <b className="lf-grow">
              {t('关联记忆', 'Linked memories')} · {related.length}
            </b>
            {!preview && (
              <button type="button" aria-label={t('关联新记忆', 'Add linked memory')} onClick={add}>
                <Plus size={15} />
              </button>
            )}
          </div>
          {!related.length && <small>{t('暂无关联', 'No links yet')}</small>}
          {related.slice(0, limit).map((r) => (
            <button type="button" className="lf-left" key={r.id} onClick={() => edit(r)}>
              <span className="lf-ellipsis lf-grow">{r.title}</span>
              <ChevronRight size={14} />
            </button>
          ))}
          {limit < related.length && (
            <button type="button" onClick={() => more((n) => n + 20)}>
              {t('加载更多', 'Load more')}
            </button>
          )}
        </div>
      </div>
      <button type="button" className="lf-primary" onClick={() => edit(item)}>
        {t('查看详情', 'View details')}
      </button>
    </aside>
  )
}
