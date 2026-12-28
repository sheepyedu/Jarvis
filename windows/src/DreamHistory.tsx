import React, { useState, useEffect } from 'react'
import { createPortal } from 'react-dom'
import { Download, ScrollText, BookOpen, X } from 'lucide-react'
import { usePresentDialog } from './Dialog'
import { call } from './api'
import { Rich } from './Render'
import { ChevronLeft, ChevronRight, Clock3, Layers, RotateCcw } from 'lucide-react'
import './DreamHistory.css'

export function RunStepper({ data, go, t }: any) {
  if (!data || (!data.offset && data.next === null)) return null
  return (
    <nav className="lf-row dh-step" aria-label={t('记录翻页', 'Run pages')}>
      <button
        type="button"
        className="j-btn"
        aria-label={t('上一页', 'Previous page')}
        disabled={!data.offset}
        onClick={() => go(Math.max(0, data.offset - 20))}
      >
        <ChevronLeft size={15} />
      </button>
      <small>
        {data.offset + 1}–{data.offset + data.items.length} / {data.total}
      </small>
      <button
        type="button"
        className="j-btn"
        aria-label={t('下一页', 'Next page')}
        disabled={data.next === null}
        onClick={() => go(data.next)}
      >
        <ChevronRight size={15} />
      </button>
    </nav>
  )
}
export function RunTools({ trace, t }: any) {
  const values = Object.entries(trace.breakdown || {}) as [string, any][]
  return (
    <>
      {values.length > 0 && (
        <div className="dh-tools" role="table" aria-label={t('各工具统计', 'Tool summary')}>
          <div role="row">
            <b role="columnheader">{t('工具', 'Tool')}</b>
            <b role="columnheader">{t('调用', 'Calls')}</b>
            <b role="columnheader">{t('拒绝', 'Rejected')}</b>
            <b role="columnheader">ms</b>
          </div>
          {values.map(([k, v]) => (
            <div role="row" key={k}>
              <code role="cell">{k}</code>
              <span role="cell">{v.calls}</span>
              <span role="cell" className={v.rejected ? 'dh-issue' : ''}>
                {v.rejected}
              </span>
              <span role="cell">{v.elapsed}</span>
            </div>
          ))}
        </div>
      )}
      {Object.entries(trace.issues || {}).map(([code, count]) => (
        <small key={code} className="dh-issue">
          {code} × {String(count)}
        </small>
      ))}
    </>
  )
}
export function RunDetails({ item, t, names, detail }: any) {
  if (!detail) return <small role="status">{t('读取记录中…', 'Loading run…')}</small>
  const { before, after, sources = [], trace = [] } = detail
  const stamp = (at: number) =>
    new Date(at).toLocaleString(t('zh-CN', 'en-US'), {
      year: 'numeric',
      month: 'short',
      day: 'numeric',
      hour: '2-digit',
      minute: '2-digit',
    })
  const calls = trace.reduce((n, p) => n + (p.calls?.length || 0), 0)
  const rejected = trace.reduce((n, p) => n + (p.rejected || 0), 0)
  return (
    <div data-testid="dream-detail" className="dh-detail">
      {detail.until > 0 && (
        <div className="dh-window">
          <Clock3 size={14} />
          <span>
            {detail.since > 0 ? stamp(detail.since) : t('最早记录', 'First record')} – {stamp(detail.until)}
          </span>
        </div>
      )}
      {!!trace.length && (
        <div className="dh-rollup">
          <div>
            <small>{t('阶段', 'Stages')}</small>
            <b>{trace.length}</b>
          </div>
          <div>
            <small>{t('工具调用', 'Tool calls')}</small>
            <b>{calls}</b>
          </div>
          <div>
            <small>{t('拒绝', 'Rejected')}</small>
            <b className={rejected ? 'dh-issue' : ''}>{rejected}</b>
          </div>
        </div>
      )}
      <div className="lf-row lf-wrap">
        {detail.report && <small>{detail.report}</small>}
        {detail.resumed > 0 && (
          <small>
            <RotateCcw size={13} /> {t('接续成功', 'Recovered')} · {detail.resumed}{' '}
            {t('次中断', 'interruptions')}
          </small>
        )}
        {before && after && (
          <>
            <small>
              <Layers size={13} /> {t('记忆', 'Memories')} {before.memory} → {after.memory}
            </small>
            <small>
              {t('待办', 'To-dos')} {before.todo} → {after.todo}
            </small>
          </>
        )}
        {detail.late > 0 && (
          <small>
            {t('迟到记录', 'Late records')} · {detail.late}
          </small>
        )}
        {detail.retained > 0 && (
          <small>
            {t('保留记录', 'Retained')} · {detail.retained}
          </small>
        )}
      </div>
      <ArchiveActions item={item} detail={detail} t={t} />
      {sources.length > 0 && (
        <div className="lf-row lf-wrap dh-sources">
          {sources.map(({ source, count, status }) => (
            <span key={source} className={status === 'unavailable' ? 'dh-issue' : ''}>
              {source}
              {count != null ? ' · ' + count : ''}
              {status === 'unavailable' ? t(' · 暂不可用', ' · Unavailable') : ''}
            </span>
          ))}
        </div>
      )}
      {trace.map((phase: any, i: number) => {
        const usage = phase.usage
        return (
          <div className="lf-box" key={item.id + i}>
            <div className="lf-row lf-wrap">
              <b>
                {i + 1} · {names[phase.stage] || phase.stage}
              </b>
              {Number.isFinite(phase.elapsed) && (
                <small>
                  <Clock3 size={13} /> {(phase.elapsed / 1000).toFixed(1)} s
                </small>
              )}
              {phase.resumedReceipt && <small>{t('已复用提交回执', 'Resumed from saved receipt')}</small>}
            </div>
            <small>
              {t('本阶段查阅', 'Records read')} {phase.inputs ?? '—'} · {t('工具调用', 'Tool calls')}{' '}
              {phase.calls?.length ?? '—'} · {t('拒绝', 'Rejected')} {phase.rejected ?? '—'}
            </small>
            {usage && (
              <small>
                {t('输入', 'Input')} {usage.input_tokens ?? '—'} · {t('输出', 'Output')}{' '}
                {usage.output_tokens ?? '—'} tokens
                {usage.cached_input_tokens != null
                  ? ' · ' + t('缓存', 'Cached') + ' ' + usage.cached_input_tokens
                  : ''}
                {usage.reasoning_output_tokens != null
                  ? ' · ' + t('推理', 'Reasoning') + ' ' + usage.reasoning_output_tokens
                  : ''}
                {usage.total_tokens != null ? ' · ' + t('合计', 'Total') + ' ' + usage.total_tokens : ''}
              </small>
            )}
            <RunTools trace={phase} t={t} />
            <Sequence calls={Array.isArray(phase.calls) ? phase.calls : []} t={t} />
          </div>
        )
      })}
    </div>
  )
}
function Sequence({ calls, t }: any) {
  const [visible, set] = useState(60)
  if (!calls.length) return null
  return (
    <details className="dh-sequence">
      <summary>
        {t('工具顺序', 'Call order')} · {calls.length}
      </summary>
      <small>{calls.slice(0, visible).join(' → ')}</small>
      {visible < calls.length && (
        <button type="button" className="j-btn" onClick={() => set((n) => n + 60)}>
          {t('继续查看', 'Show more')}
        </button>
      )}
    </details>
  )
}

function ArchiveActions({ item, detail, t }: any) {
  const [kind, select] = useState('')
  return (
    <>
      <div className="lf-row lf-wrap dh-files">
        <button type="button" className="j-btn" data-qa="audit-view" onClick={() => select('audit')}>
          <ScrollText size={14} />
          {t('审计报告', 'Audit report')}
        </button>
        {detail.report && (
          <button type="button" className="j-btn" data-qa="review-view" onClick={() => select('review')}>
            <BookOpen size={14} />
            {t('当时的复盘', 'Original review')}
            {detail.version && ' · v' + detail.version}
          </button>
        )}
      </div>
      {detail.sections?.length > 0 && (
        <details className="dh-sequence">
          <summary>
            {t('段落依据', 'Section evidence')} · {detail.sections.length}
          </summary>
          {detail.sections.map((section, i) => (
            <div key={i} className="lf-row lf-wrap dh-part">
              <span>{section.heading}</span>
              <small>
                {section.sources.join(', ')} · {section.refs}
                {t(' 条依据', ' references')}
                {section.reusedFrom ? ' · ' + t('沿用自', 'Kept from') + ' v' + section.reusedFrom : ''}
              </small>
            </div>
          ))}
        </details>
      )}
      {kind && <ArchiveDialog t={t} kind={kind} id={item.id} close={() => select('')} />}
    </>
  )
}

function ArchiveDialog({ id, kind, t, close }: any) {
  const ref = usePresentDialog(),
    [file, setFile] = useState<any>(),
    [phase, setPhase] = useState('loading'),
    [retry, reload] = useState(0)
  const audit = kind === 'audit',
    english = t(false, true)
  const title = audit ? t('审计报告', 'Audit report') : t('当时的复盘', 'Original review')
  useEffect(() => {
    let current = true
    setFile(undefined)
    setPhase('loading')
    call('life.dream.archive', { id, kind, english }).then(
      (doc) => {
        if (current) {
          setFile(doc)
          setPhase('ready')
        }
      },
      () => {
        if (current) setPhase('missing')
      },
    )
    return () => {
      current = false
    }
  }, [id, kind, english, retry])
  async function save() {
    if (!file || phase === 'saving') return
    setPhase('saving')
    try {
      const { saved } = await call('life.dream.export', { id, kind, english })
      setPhase(saved ? 'saved' : 'ready')
    } catch {
      setPhase('error')
    }
  }
  return createPortal(
    <dialog
      ref={ref}
      aria-label={title}
      className="lf lf-modal lf-wide dh-modal"
      data-qa="archive"
      onCancel={(e) => {
        e.stopPropagation()
        e.preventDefault()
        if (phase !== 'saving') close()
      }}
    >
      <form onSubmit={(e) => e.preventDefault()}>
        <header className="lf-row">
          {audit ? <ScrollText size={20} /> : <BookOpen size={20} />}
          <h2>{title}</h2>
          {file?.version && (
            <small>
              {file.day} · v{file.version}
            </small>
          )}
          <span className="lf-grow" />
          <button
            type="button"
            data-initial-focus
            aria-label={t('关闭', 'Close')}
            onClick={close}
            disabled={phase === 'saving'}
          >
            <X size={16} />
          </button>
        </header>
        <section>
          {file ? (
            <Rich text={file.body} />
          ) : (
            <div role="status" className="dh-missing">
              {phase === 'missing'
                ? t('该版本没有可用的快照。', 'This version has no available snapshot.')
                : t('正在读取…', 'Loading…')}
              {phase === 'missing' && (
                <button type="button" className="j-btn" onClick={() => reload((n) => n + 1)}>
                  {t('重试', 'Retry')}
                </button>
              )}
            </div>
          )}
        </section>
        <footer className="lf-row">
          <small className="lf-grow" role="status">
            {phase === 'error'
              ? t('未能保存，请核对目录和扩展名。', 'Save failed. Check the folder and extension.')
              : phase === 'saved'
                ? t('已保存', 'Saved')
                : audit
                  ? t('仅导出统计与工具顺序。', 'Only statistics and call order are exported.')
                  : t(
                      'JSON 包含原文，可能含有私密信息。',
                      'JSON includes original text and may contain private information.',
                    )}
          </small>
          <button
            type="button"
            disabled={!file || phase === 'saving'}
            className="j-btn"
            data-qa="archive-export"
            onClick={save}
          >
            <Download size={14} />
            {t('另存为', 'Save as')} {audit ? 'Markdown' : 'JSON'}
          </button>
          <button type="button" className="j-btn primary" onClick={close} disabled={phase === 'saving'}>
            {t('完成', 'Done')}
          </button>
        </footer>
      </form>
    </dialog>,
    document.body,
  )
}
