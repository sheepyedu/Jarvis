import React, { useState, useEffect } from 'react'
import {
  Check,
  ChevronLeft,
  ChevronRight,
  Lock,
  BookMarked,
  RefreshCw,
  Plus,
  Sparkles,
  ExternalLink,
} from 'lucide-react'
import { call, on, icon } from './api'

type SyncSummaryItem = {
  source: string
  label: string
  synced: number
  count24h: number
  digest: string
}

export function MemoryChooser({
  c,
  t,
  selected,
  onChoose,
  onInsertSummary,
  onManage,
  initialMode = 'choose',
}: {
  c: any
  t: (zh: string, en: string) => string
  selected: any[]
  onChoose: (rows: any[]) => void
  onInsertSummary?: (text: string) => void
  onManage?: () => void
  initialMode?: 'choose' | 'sync' | ''
}) {
  const [mode, set] = useState<'choose' | 'sync' | ''>(
    c?.scope === 'none' && initialMode === 'choose' ? 'sync' : initialMode,
  )
  const [term, filter] = useState('')
  const [offset, page] = useState(0)
  const [list, update] = useState<any>(null)
  const [picked, mark] = useState<any[]>(selected || [])
  const [edition, refresh] = useState(0)

  useEffect(() => {
    mark(selected || [])
  }, [selected])

  useEffect(() => {
    if (!mode) return
    let valid = true
    update(null)
    const off = on(mode === 'sync' ? 'connectors.changed' : 'life.change', () => {
      if (valid) refresh((n) => n + 1)
    })
    const timer = setTimeout(
      () => {
        const load = async () => {
          if (mode === 'sync') {
            const since = Date.now() - 24 * 60 * 60 * 1000
            const [recent, timeline] = await Promise.all([
              call('connectors.recentSummary').catch(() => []),
              call('life.event.list', { since, limit: 80 }).catch(() => ({ items: [] })),
            ])
            const events = Array.isArray(timeline?.items) ? timeline.items : []
            const bySource = new Map<string, any[]>()
            for (const ev of events) {
              const key = String(ev.source || 'jarvis')
              if (!bySource.has(key)) bySource.set(key, [])
              bySource.get(key)!.push(ev)
            }
            const summaries: SyncSummaryItem[] = []
            const seen = new Set<string>()
            for (const row of Array.isArray(recent) ? recent : []) {
              const src = String(row.source || '')
              seen.add(src)
              const srcEvents = bySource.get(src) || []
              const latest = srcEvents.at(-1)
              const snippet = latest
                ? [latest.title, String(latest.body || '').replace(/\s+/g, ' ').slice(0, 140)]
                    .filter(Boolean)
                    .join(' · ')
                : ''
              summaries.push({
                source: src,
                label: row.label || src,
                synced: row.synced || latest?.at || Date.now(),
                count24h: srcEvents.length,
                digest: snippet,
              })
            }
            for (const [src, srcEvents] of bySource.entries()) {
              if (seen.has(src) || src === 'jarvis') continue
              const latest = srcEvents.at(-1)
              const snippet = [latest?.title, String(latest?.body || '').replace(/\s+/g, ' ').slice(0, 140)]
                .filter(Boolean)
                .join(' · ')
              summaries.push({
                source: src,
                label: src,
                synced: latest?.at || Date.now(),
                count24h: srcEvents.length,
                digest: snippet,
              })
            }
            return summaries
          }
          if (c?.id) {
            return call('chat.memoryChoices', { id: c.id, offset, query: term })
          }
          const effectiveScope =
            !c?.work && c?.access !== 'full' && c?.scope === 'all' ? 'combined' : c?.scope || 'all'
          const res = await call('life.memory.list', {
            scope: effectiveScope,
            query: term || '',
            limit: 30,
            offset,
          })
          return {
            items: (res?.items || []).map(({ id, version, title, isPrivate, category, body }: any) => ({
              id,
              version,
              title,
              isPrivate,
              category,
              body: typeof body === 'string' ? body.slice(0, 140) : '',
            })),
            total: res?.total || 0,
            next: res?.next ?? null,
          }
        }
        load()
          .then((v) => {
            if (valid) update(v)
          })
          .catch(() => {
            if (valid) update({ error: true })
          })
      },
      term ? 120 : 0,
    )
    return () => {
      valid = false
      clearTimeout(timer)
      off()
    }
  }, [mode, offset, term, c?.id, c?.scope, c?.access, edition])

  function select(row: any) {
    mark((old) => (old.some((x) => x.id === row.id) ? old.filter((x) => x.id !== row.id) : [...old, row]))
  }

  function formatSummary(row: SyncSummaryItem) {
    const time = new Date(row.synced).toLocaleString([], {
      month: 'short',
      day: 'numeric',
      hour: '2-digit',
      minute: '2-digit',
    })
    const detail = row.digest
      ? row.digest
      : row.count24h
        ? t(`近 24 小时共 ${row.count24h} 条更新`, `${row.count24h} updates in the last 24h`)
        : t('最近已同步', 'Recently synced')
    return `[${row.label} · ${time}] ${detail}`
  }

  return (
    <div data-qa="memory-chooser" className="j-choose">
      <div className="j-line">
        <button
          type="button"
          className="j-btn"
          data-qa="card-choices"
          aria-pressed={mode === 'choose'}
          disabled={c?.scope === 'none'}
          onClick={() => {
            if (mode !== 'choose') update(null)
            set('choose')
          }}
        >
          <BookMarked size={15} />
          {t('选择记忆', 'Attach memories')}
        </button>
        <button
          type="button"
          className="j-btn"
          data-qa="sync-summary"
          aria-pressed={mode === 'sync'}
          onClick={() => {
            if (mode !== 'sync') update(null)
            set('sync')
          }}
        >
          <RefreshCw size={15} />
          {t('近 24 小时摘要', '24h summary')}
        </button>
        <span className="grow" />
        {onManage && (
          <button type="button" className="j-flat" onClick={onManage}>
            <ExternalLink size={13} />
            {t('管理记忆', 'Manage')}
          </button>
        )}
      </div>
      {mode === 'choose' && (
        <>
          <p>
            {t(
              '选中的标题和正文会随下一条消息发给当前客户端，切换会话或范围会清空选择。',
              'Titles and content are sent with the next message. Switching chats or scope resets the selection.',
            )}
          </p>
          <input
            aria-label={t('搜索可用记忆', 'Search available memories')}
            autoFocus
            value={term}
            onChange={(e) => {
              filter(e.target.value)
              page(0)
            }}
            placeholder={t('搜索记忆', 'Search memories')}
          />
        </>
      )}
      {mode === 'sync' && (
        <div className="j-line">
          <p className="grow">
            {t(
              '已接入来源的近 24 小时同步摘要。点击「+」快速插入到草稿。',
              'Connected sources and 24-hour summaries. Click + to insert into your draft.',
            )}
          </p>
          {onInsertSummary && Array.isArray(list) && list.length > 0 && (
            <button
              type="button"
              className="j-btn"
              data-qa="insert-all-24h-summary"
              onClick={() => onInsertSummary(list.map(formatSummary).join('\n'))}
            >
              <Plus size={14} />
              {t('全部插入', 'Insert all')}
            </button>
          )}
        </div>
      )}
      {mode &&
        (!list ? (
          <small>{t('读取中…', 'Loading…')}</small>
        ) : list.error ? (
          <button type="button" className="j-btn" onClick={() => refresh((n) => n + 1)}>
            {t('重新读取', 'Retry')}
          </button>
        ) : mode === 'sync' ? (
          !Array.isArray(list) ? (
            <small>{t('读取中…', 'Loading…')}</small>
          ) : (
          <div className="j-pick-list j-sync-list">
            {!list.length && <small>{t('暂时没有已同步的来源', 'No synced sources yet')}</small>}
            {list.map((x: SyncSummaryItem, i: number) => (
              <div className="j-line j-sync-row" key={x.source + ':' + i}>
                <img alt="" src={icon(x.source)} width={20} height={20} className="j-sync-icon" />
                <div className="grow truncate">
                  <div className="j-line">
                    <b className="truncate">{x.label}</b>
                    {x.count24h > 0 && (
                      <small className="j-cmd-badge skill">
                        {t(`${x.count24h} 条`, `${x.count24h}`)}
                      </small>
                    )}
                    <span className="grow" />
                    <small>
                      {new Date(x.synced).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}
                    </small>
                  </div>
                  {x.digest && <small className="j-sync-digest truncate">{x.digest}</small>}
                </div>
                {onInsertSummary && (
                  <button
                    type="button"
                    className="ic j-sync-add"
                    data-qa="insert-24h-summary"
                    title={t('插入这条 24h 摘要到草稿', 'Insert 24h summary into draft')}
                    aria-label={t('插入摘要 · ', 'Insert summary · ') + x.label}
                    onClick={() => onInsertSummary(formatSummary(x))}
                  >
                    <Plus size={15} />
                  </button>
                )}
              </div>
            ))}
          </div>
          )
        ) : !Array.isArray(list.items) ? (
          <small>{t('读取中…', 'Loading…')}</small>
        ) : (
          <>
            <div className="j-pick-list" key={offset}>
              {!list.total && <small>{t('没有符合当前范围的记忆', 'No memories in this scope')}</small>}
              {list.items.map((x: any) => {
                const chosen = picked.some((row) => row.id === x.id)
                return (
                  <button
                    type="button"
                    key={x.id}
                    className="j-flat"
                    aria-pressed={chosen}
                    onClick={() => select(x)}
                  >
                    {x.isPrivate ? <Lock size={15} /> : <BookMarked size={15} />}
                    <span className="grow truncate">{x.title}</span>
                    {chosen && <Check size={15} />}
                  </button>
                )
              })}
            </div>
            <div className="j-line">
              <button
                type="button"
                className="ic"
                disabled={!offset}
                aria-label={t('上一页', 'Previous')}
                onClick={() => page(Math.max(0, offset - 30))}
              >
                <ChevronLeft />
              </button>
              <small>
                {list.total ? offset + 1 : 0}–{offset + list.items.length} / {list.total}
              </small>
              <button
                type="button"
                className="ic"
                disabled={list.next == null}
                aria-label={t('下一页', 'Next')}
                onClick={() => page(list.next)}
              >
                <ChevronRight />
              </button>
              <span className="grow" />
              <button type="button" className="j-btn primary" onClick={() => onChoose(picked)}>
                {t('完成', 'Done')} · {picked.length}
              </button>
            </div>
          </>
        ))}
    </div>
  )
}
