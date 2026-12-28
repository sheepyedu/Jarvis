import { usePresentDialog } from './Dialog'
import React, { useContext, createContext, useId, useState } from 'react'
import { createPortal } from 'react-dom'
import { X } from 'lucide-react'
import { icon,call,on } from './api'
const Artwork=createContext<Record<string,string>>({})
export function ClientArtwork({children,sandbox}:any){
  const [icons,update]=useState({})
  React.useEffect(()=>{
    if(sandbox)return
    let revision=0
    const refresh=()=>{
      const n=++revision
      call('appArtwork').then(v=>{if(v && n===revision)update(v)}).catch(()=>{})
    }
    const off=on('native.config',refresh)
    const frame=requestAnimationFrame(refresh)
    return ()=>{revision++;cancelAnimationFrame(frame);off()}
  },[sandbox])
  return <Artwork.Provider value={icons}>{children}</Artwork.Provider>
}
export const useClientIcon=(name:string)=>useContext(Artwork)[name]||''

export const ViewActions = createContext<any>({})
export const useView = () => useContext(ViewActions)
export const Shell = createContext<any>({})
export const useApp = () => useContext(Shell)
export function Logo({ name = 'jarvis', size = 22 }) {
  const local = useClientIcon(name)
  const gradId = useId()
  if (name === 'jarvis') {
    return <span aria-hidden="true" className="desk-prism" style={{ width: size, height: size }} />
  }
  const radius = Math.max(4, Math.round(size * 0.24))
  if (!local && name === 'codex') {
    return (
      <span
        aria-hidden="true"
        className="j-client-tile j-client-codex"
        data-origin="bundle"
        data-client-icon="codex"
        style={{ width: size, height: size, borderRadius: radius }}
      >
        <svg viewBox="0 0 48 48" fill="none" aria-hidden="true">
          <defs>
            <linearGradient id={gradId} x1="10" y1="8" x2="38" y2="40" gradientUnits="userSpaceOnUse">
              <stop offset="0%" stopColor="#d4d7ff" />
              <stop offset="52%" stopColor="#8fa0ff" />
              <stop offset="100%" stopColor="#5b72ff" />
            </linearGradient>
          </defs>
          <path
            d="M24 9.5c3.4 0 6.3 1.8 7.9 4.5 3.8.5 6.8 3.8 6.8 7.8 0 1.4-.4 2.8-1 3.9 1.2 1.4 1.9 3.2 1.9 5.2 0 4.4-3.6 8-8 8H16.5c-4.7 0-8.5-3.8-8.5-8.5 0-3.1 1.7-5.8 4.2-7.3-.2-.8-.3-1.6-.3-2.5 0-4.4 3.4-8 7.7-8.4C20.9 10.6 22.4 9.5 24 9.5Z"
            fill={`url(#${gradId})`}
            fillOpacity="0.22"
            stroke={`url(#${gradId})`}
            strokeWidth="1.6"
          />
          <path
            d="M16.5 19.5 22 24.5l-5.5 5"
            stroke="#f4f6ff"
            strokeWidth="3.1"
            strokeLinecap="round"
            strokeLinejoin="round"
          />
          <path d="M25 29.5h7" stroke="#c7d2fe" strokeWidth="3.1" strokeLinecap="round" />
        </svg>
      </span>
    )
  }
  if (!local && name === 'claude') {
    return (
      <span
        aria-hidden="true"
        className="j-client-tile j-client-claude"
        data-origin="bundle"
        data-client-icon="claude"
        style={{ width: size, height: size, borderRadius: radius }}
      >
        <svg viewBox="0 0 48 48" fill="none" aria-hidden="true">
          <g stroke="#ffffff" strokeWidth="3.2" strokeLinecap="round">
            <line x1="24" y1="9.5" x2="24" y2="38.5" />
            <line x1="9.5" y1="24" x2="38.5" y2="24" />
            <line x1="13.7" y1="13.7" x2="34.3" y2="34.3" />
            <line x1="34.3" y1="13.7" x2="13.7" y2="34.3" />
            <line x1="16.8" y1="11.4" x2="31.2" y2="36.6" />
            <line x1="36.6" y1="16.8" x2="11.4" y2="31.2" />
          </g>
          <circle cx="24" cy="24" r="4.6" fill="#ffffff" />
        </svg>
      </span>
    )
  }
  if (!local && name === 'dsh') {
    return (
      <span
        aria-hidden="true"
        className="j-client-tile j-client-dsh"
        data-origin="bundle"
        data-client-icon="dsh"
        style={{ width: size, height: size, borderRadius: radius }}
      >
        <img alt="" src={icon('dsh')} draggable={false} />
      </span>
    )
  }
  if (!local && name === 'antigravity') {
    return (
      <span
        aria-hidden="true"
        className="j-client-tile j-client-antigravity"
        data-origin="bundle"
        data-client-icon="antigravity"
        style={{ width: size, height: size, borderRadius: radius }}
      >
        <img alt="" src={icon('antigravity')} draggable={false} />
      </span>
    )
  }
  return (
    <img
      alt=""
      width={size}
      height={size}
      src={local || icon(name)}
      data-origin={local ? 'installed' : 'bundle'}
      data-client-icon={name}
      style={{ objectFit: 'contain', borderRadius: size / 4 }}
      draggable={false}
    />
  )
}
export function Modal({
  title,
  children,
  close,
  wide = false,
  extra = null,
  symbol = null,
  doneLabel,
  hideClose = false,
}: {
  title: string
  children: any
  close: () => void
  wide?: boolean
  extra?: any
  symbol?: React.ReactNode
  doneLabel?: string
  hideClose?: boolean
}) {
  const ref = usePresentDialog()
  return createPortal(
    <dialog
      className={'j-modal' + (wide ? ' j-wide' : '')}
      aria-label={title}
      ref={ref}
      onCancel={(e) => {
        e.stopPropagation()
        e.preventDefault()
        close()
      }}
      onPointerDown={(e) => {
        if (e.target !== e.currentTarget) return
        const r = e.currentTarget.getBoundingClientRect()
        if (e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom) close()
      }}
    >
      <div className="j-sheet">
        <div className="j-line j-heading">
          {symbol && <span className="desk-symbol">{symbol}</span>}
          <strong className="truncate grow">{title}</strong>
          {extra}
          {!hideClose && (
            <button className={doneLabel ? 'j-btn desk-done' : 'ic'} aria-label="Close" onClick={close}>
              {doneLabel || <X />}
            </button>
          )}
        </div>
        <section>{children}</section>
      </div>
    </dialog>,
    document.body,
  )
}
export function Ask({ prompt, initial = '', done, close, danger = false }: any) {
  const [v, set] = useState(initial),
    { t } = useApp()
  return (
    <Modal title={prompt} close={close}>
      <form
        className="j-form"
        onSubmit={(e) => {
          e.preventDefault()
          if (danger || v.trim()) {
            done(v.trim())
            close()
          }
        }}
      >
        {!danger && (
          <input
            data-initial-focus=""
            value={v}
            onChange={(e) => set(e.target.value)}
            onFocus={(e) => e.target.select()}
          />
        )}
        <div className="j-line end">
          <button type="button" className="j-btn" onClick={close}>
            {t('取消', 'Cancel')}
          </button>
          <button className={'j-btn ' + (danger ? 'danger' : 'primary')}>
            {danger ? t('删除', 'Delete') : t('完成', 'Done')}
          </button>
        </div>
      </form>
    </Modal>
  )
}
export function Seg({ items, value, set }: any) {
  return (
    <div className="j-seg" style={{'--tab-position':Math.max(0,items.findIndex(([k])=>value===k)),'--tab-count':items.length} as React.CSSProperties}>
      {items.map(([k, l, I]) => (
        <button
          data-nav={k}
          aria-pressed={value === k}
          key={k}
          className={value === k ? 'chosen' : ''}
          onClick={() => set(k)}
        >
          {I && <I size={15} />}
          {l}
        </button>
      ))}
    </div>
  )
}
