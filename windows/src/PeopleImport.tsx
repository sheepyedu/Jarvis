import React, { useEffect, useMemo, useRef, useState } from 'react'
import { createPortal } from 'react-dom'
import { Check, ChevronLeft, ChevronRight, LockKeyhole, RefreshCw, Search, Users, X } from 'lucide-react'
import { call, icon, navigate, on, toast } from './api'
import { usePresentDialog } from './Dialog'
import './PeopleImport.css'

export type PeopleGroup = 'friends' | 'family'
type Account = { id: string; label: string; snapshot: string }
type Candidate = { key: string; title: string; interactions: number; occurred: number; imported: boolean }
type Preview = { items: Candidate[]; revision: string }
type Props = { group: PeopleGroup; en: boolean; close: () => void; done: () => void }

// Only the open view owns counts. Drop a stale result immediately on revocation
// or a card change, even if the next read is slow or fails.
export function usePeopleActivity(
  enabled: boolean,
  version: number,
  id?: string,
  route?: { visible: React.RefObject<boolean>; dirty: React.RefObject<boolean> },
) {
  const [state, set] = useState<any>()
  useEffect(() => {
    let generation = 0
    const refresh = () => {
      const request = ++generation
      set(undefined)
      if (!enabled) return
      // A route change alone does not invalidate counts. A source change
      // invalidates immediately, even when the map is out of view.
      if (route && !route.visible.current) {
        route.dirty.current = true
        return
      }
      if (document.hidden) return
      call(id ? 'life.memory.contacts' : 'life.people.activity', id ? { id } : {}).then(
        (value) => {
          if (request === generation) set({ id, version, value })
        },
        () => {},
      )
    }
    refresh()
    if (!enabled) return
    const off = on('connectors.changed', refresh)
    const timer = window.setInterval(refresh, 3600000)
    document.addEventListener('visibilitychange', refresh)
    return () => {
      generation++
      off()
      window.clearInterval(timer)
      document.removeEventListener('visibilitychange', refresh)
    }
  }, [id, version, enabled, route])
  return enabled && state?.id === id && state?.version === version ? state.value : undefined
}

export default function PeopleImport({ group, en, close, done }: Props) {
  const t = (zh: string, english: string) => (en ? english : zh)
  const dialog = usePresentDialog()
  const [accounts, setAccounts] = useState<Account[]>()
  const [current, choose] = useState('')
  const [query, search] = useState('')
  const [page, go] = useState(0)
  const [selected, select] = useState<Set<string>>(() => new Set())
  const [preview, setPreview] = useState<Preview>()
  const [error, fail] = useState('')
  const [attempt, reload] = useState(0)
  const [busy, setBusy] = useState(false)
  const saving = useRef(false)
  const account = accounts?.find((a) => a.id === current) || (!current ? accounts?.[0] : undefined)
  const clear = () => {
    setPreview(undefined)
    select(new Set())
    search('')
    go(0)
  }
  useEffect(() => {
    let generation = 0
    const refresh = () => {
      const request = ++generation
      call<Account[]>('life.people.accounts').then(
        (rows) => {
          if (request !== generation) return
          choose((old) => old || rows[0]?.id || '')
          setAccounts((before) => (JSON.stringify(before) === JSON.stringify(rows) ? before : rows))
        },
        () => {
          if (request !== generation) return
          setAccounts(undefined)
          clear()
          fail('source_unavailable')
        },
      )
    }
    refresh()
    const off = on('connectors.changed', refresh)
    const offMemory = on('life.change', (event) => {
      if (
        !saving.current &&
        (event?.kind === 'mobile' || event?.kind?.startsWith('memory') || event?.kind === 'dream.commit')
      ) {
        clear()
        reload((i) => i + 1)
      }
    })
    return () => {
      generation++
      off()
      offMemory()
    }
  }, [attempt])
  useEffect(() => {
    let live = true
    clear()
    if (!accounts) return
    fail('')
    if (account)
      call<Preview>('life.people.preview', { account: account.id, snapshot: account.snapshot }).then(
        (result) => {
          if (live) setPreview(result)
        },
        () => {
          if (live) fail('source_unavailable')
        },
      )
    return () => {
      live = false
    }
  }, [account?.id, account?.snapshot, attempt, !!accounts])
  const matches = useMemo(() => {
    const term = query.trim().toLocaleLowerCase()
    return preview?.items.filter((r) => r.title.toLocaleLowerCase().includes(term)) || []
  }, [preview, query])
  const date = useMemo(
    () =>
      new Intl.DateTimeFormat(en ? 'en-US' : 'zh-CN', { year: 'numeric', month: 'short', day: 'numeric' }),
    [en],
  )
  const limit = 60
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    if (saving.current || !selected.size || !preview || !account || error) return
    saving.current = true
    setBusy(true)
    try {
      const result = await call('life.people.import', {
        account: account.id,
        snapshot: account.snapshot,
        revision: preview.revision,
        keys: [...selected],
        group,
      })
      toast(t('已私密导入 ' + result.count + ' 人', 'Imported ' + result.count + ' private contacts'))
      done()
    } catch (err) {
      clear()
      fail(err.message === 'write_conflict' ? 'write_conflict' : 'source_unavailable')
    } finally {
      saving.current = false
      setBusy(false)
    }
  }
  const setup = () => {
    close()
    navigate('connectors', 'feishu')
  }
  return createPortal(
    <dialog
      ref={dialog}
      className="lf lf-modal pi-modal"
      data-testid="people-import"
      aria-labelledby="pi-title"
      onCancel={(e) => {
        e.preventDefault()
        if (!busy) close()
      }}
    >
      <form onSubmit={submit}>
        <header className="lf-row">
          <img src={icon('feishu')} width={26} height={26} alt="" />
          <h2 id="pi-title">{t('从飞书导入人物', 'Import from Feishu')}</h2>
          <span className="lf-grow" />
          <button type="button" disabled={busy} onClick={close} aria-label={t('关闭', 'Close')}>
            <X size={16} />
          </button>
        </header>
        <section>
          <p className="pi-intro">
            <LockKeyhole size={15} />
            {t(
              '仅导入私聊名称、消息总数和最后联系时间，默认私密。关系图按本机缓存统计近 30 天的消息数，不读取正文。',
              'Names, message totals and last contact dates are private by default. The graph counts 30 days of cached direct messages without reading their contents.',
            )}
          </p>
          <div className="lf-row lf-wrap">
            <span className="pi-group">
              <Users size={14} />
              {group === 'family' ? t('亲人', 'Family') : t('朋友', 'Friends')}
            </span>
            {accounts && accounts.length > 0 && (
              <select
                className="lf-grow"
                aria-label={t('飞书账号', 'Feishu account')}
                disabled={busy}
                value={account?.id || ''}
                onChange={(e) => {
                  if (account?.id !== e.target.value) clear()
                  choose(e.target.value)
                }}
              >
                {!account && (
                  <option value="" disabled>
                    {t('选择账号', 'Select an account')}
                  </option>
                )}
                {accounts.map((a) => (
                  <option key={a.id} value={a.id}>
                    {a.label}
                  </option>
                ))}
              </select>
            )}
          </div>
          {error ? (
            <div className="pi-empty" role="alert">
              <p>
                {error === 'write_conflict'
                  ? t('人物列表已更新，请重新选择。', 'Your contacts changed. Please select again.')
                  : t('无法读取当前飞书快照，请检查授权及同步状态。', 'Check Feishu access and sync status.')}
              </p>
              <button
                type="button"
                onClick={() => {
                  fail('')
                  reload((i) => i + 1)
                }}
              >
                <RefreshCw size={14} />
                {t('重新加载', 'Reload')}
              </button>
            </div>
          ) : accounts?.length === 0 ? (
            <div className="pi-empty">
              <p>{t('请先在连接器中启用并同步飞书', 'Enable and sync Feishu in Connectors first')}</p>
              <button type="button" onClick={setup}>
                {t('前往连接器', 'Open Connectors')}
              </button>
            </div>
          ) : accounts && !account ? (
            <div className="pi-empty">
              {t('原账号已停用，请重新选择。', 'Account unavailable. Select another account.')}
            </div>
          ) : !preview ? (
            <div className="pi-empty" role="status">
              {t('正在读取私聊…', 'Loading direct chats…')}
            </div>
          ) : !preview.items.length ? (
            <div className="pi-empty">
              <p>
                {t(
                  '没有可导入的私聊。旧缓存需要重新同步。',
                  'No direct chats available. Sync again to update older caches.',
                )}
              </p>
              <button type="button" onClick={setup}>
                {t('前往连接器', 'Open Connectors')}
              </button>
            </div>
          ) : (
            <>
              <label className="lf-search">
                <Search size={15} />
                <input
                  type="search"
                  placeholder={t('搜索姓名', 'Search names')}
                  value={query}
                  disabled={busy}
                  onChange={(e) => {
                    search(e.target.value)
                    go(0)
                  }}
                />
              </label>
              <div className="pi-list" key={page + ':' + query}>
                {matches.slice(page * limit, (page + 1) * limit).map((r) => (
                  <label className="pi-person" key={r.key}>
                    <input
                      type="checkbox"
                      checked={r.imported || selected.has(r.key)}
                      disabled={busy || r.imported}
                      onChange={(e) => {
                        const next = new Set(selected)
                        if (e.target.checked) next.add(r.key)
                        else next.delete(r.key)
                        select(next)
                      }}
                    />
                    <span className="pi-avatar" aria-hidden="true">
                      {Array.from(r.title)[0]}
                    </span>
                    <b title={r.title}>{r.title}</b>
                    <small>
                      {r.imported ? (
                        <>
                          <Check size={13} />
                          {t('已导入', 'Imported')}
                        </>
                      ) : (
                        t(r.interactions + ' 条', r.interactions + ' msgs')
                      )}
                    </small>
                    <time>{date.format(r.occurred)}</time>
                  </label>
                ))}
                {!matches.length && (
                  <div className="pi-empty">{t('没有匹配的私聊', 'No matching direct chats')}</div>
                )}
              </div>
              {matches.length > limit && (
                <div className="lf-row pi-pages">
                  <button
                    type="button"
                    disabled={page === 0}
                    onClick={() => go(page - 1)}
                    aria-label={t('上一页', 'Previous')}
                  >
                    <ChevronLeft size={14} />
                  </button>
                  <small>
                    {page + 1} / {Math.ceil(matches.length / limit)}
                  </small>
                  <button
                    type="button"
                    disabled={(page + 1) * limit >= matches.length}
                    onClick={() => go(page + 1)}
                    aria-label={t('下一页', 'Next')}
                  >
                    <ChevronRight size={14} />
                  </button>
                </div>
              )}
            </>
          )}
        </section>
        <footer className="lf-row">
          <span className="lf-grow" />
          <button type="button" disabled={busy} onClick={close}>
            {t('取消', 'Cancel')}
          </button>
          <button
            className="lf-primary"
            type="submit"
            disabled={!account || !preview || !selected.size || busy || !!error}
          >
            {busy
              ? t('导入中…', 'Importing…')
              : t('导入 ' + selected.size + ' 人', 'Import ' + selected.size)}
          </button>
        </footer>
      </form>
    </dialog>,
    document.body,
  )
}
