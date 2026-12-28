import React, { useState, useEffect, useRef, useCallback, useId } from 'react'
import {
  Folder,
  FileText,
  ArrowUp,
  Search,
  Clipboard,
  Wrench,
  Settings2,
  Gauge,
  FileDiff,
  Sparkles,
  ScrollText,
  Zap,
  Check,
  Clock,
  CalendarClock,
  Pause,
  Play,
  Pencil,
  Trash2,
  CornerDownLeft,
  FolderOpen,
  Globe,
  ListChecks,
  Repeat,
  RefreshCw,
} from 'lucide-react'
import { Logo, Modal } from './Shared'
import { call, on, labels, toast, navigate } from './api'
import { reservedFor, parseCommand, badgeLabel } from './Commands'

export type NormalizedModel = {
  id: string
  name: string
  detail?: string
  efforts?: string[]
  speeds?: string[]
}

export type NormalizedCatalog = {
  models: NormalizedModel[]
  efforts: string[]
  speeds: string[]
}

export function normalizeModelCatalog(raw: any, agent: string): NormalizedCatalog {
  const defaultEfforts = [
    ...(agent === 'antigravity' ? ['none'] : []),
    'low',
    'medium',
    'high',
    'xhigh',
    ...(['claude', 'antigravity'].includes(agent) ? ['max'] : []),
  ]
  const defaultSpeeds = agent === 'codex' ? ['standard', 'fast'] : []
  if (!raw) return { models: [], efforts: defaultEfforts, speeds: defaultSpeeds }

  const rawModels = Array.isArray(raw) ? raw : Array.isArray(raw.models) ? raw.models : []
  const models: NormalizedModel[] = []
  const seen = new Set<string>()
  for (const entry of rawModels) {
    if (typeof entry === 'string') {
      const id = entry.trim()
      if (id && !seen.has(id)) {
        seen.add(id)
        models.push({ id, name: id })
      }
    } else if (entry && typeof entry === 'object') {
      const id = String(entry.id ?? entry.model ?? '').trim()
      if (!id || seen.has(id)) continue
      seen.add(id)
      const tiers = Array.isArray(entry.tiers)
        ? entry.tiers.map((x: any) => (typeof x === 'string' ? x : String(x?.id || ''))).filter(Boolean)
        : undefined
      models.push({
        id,
        name: String(entry.name || entry.label || id),
        detail: typeof entry.detail === 'string' ? entry.detail : typeof entry.description === 'string' ? entry.description : undefined,
        efforts: Array.isArray(entry.efforts) ? entry.efforts.map(String).filter(Boolean) : undefined,
        speeds: Array.isArray(entry.speeds)
          ? entry.speeds.map((s: any) => (typeof s === 'string' ? s : String(s?.id || ''))).filter(Boolean)
          : tiers,
      })
    }
  }
  const collectedEfforts = Array.from(
    new Set(models.flatMap((m) => m.efforts || []).filter(Boolean)),
  )
  const collectedSpeeds = Array.from(
    new Set(models.flatMap((m) => m.speeds || []).filter(Boolean)),
  )
  const efforts =
    !Array.isArray(raw) && Array.isArray(raw.efforts) && raw.efforts.length
      ? raw.efforts.map(String).filter(Boolean)
      : collectedEfforts.length
        ? collectedEfforts
        : defaultEfforts
  const speeds =
    !Array.isArray(raw) && Array.isArray(raw.speeds)
      ? raw.speeds
          .map((s: any) => (typeof s === 'string' ? s : String(s?.id || '')))
          .filter(Boolean)
      : collectedSpeeds.length
        ? collectedSpeeds
        : defaultSpeeds
  return { models, efforts, speeds }
}

export function supportsFastTier(agent: string, speeds: string[], host?: any, mobile?: boolean) {
  if (agent !== 'codex' || mobile || host) return false
  if (speeds.some((s) => ['fast', 'priority'].includes(s.toLowerCase()))) return true
  return speeds.length === 0
}

export function effortLabel(key: string, t: (zh: string, en: string) => string) {
  return (
    {
      low: t('低', 'Low'),
      medium: t('中', 'Medium'),
      high: t('高', 'High'),
      xhigh: t('极高', 'Extra high'),
      max: t('最高', 'Max'),
      none: t('无', 'None'),
      off: t('关闭', 'Off'),
    }[key] || t('自动', 'Auto')
  )
}

export function ModelPickerModal({
  c,
  t,
  edit,
  switchAgent,
  close,
  locked = false,
}: {
  c: any
  t: (zh: string, en: string) => string
  edit: (patch: any) => Promise<any>
  switchAgent?: (patch: { agent: string; model: string; effort: string; tier?: string }) => Promise<any>
  close: () => void
  locked?: boolean
}) {
  const [agent, pickAgent] = useState<string>(c.agent || 'codex')
  const [model, setModel] = useState<string>(c.model || '')
  const [effort, setEffort] = useState<string>(c.effort || '')
  const [tier, setTier] = useState<string>(c.tier || '')
  const [catalog, setCatalog] = useState<NormalizedCatalog>(() => normalizeModelCatalog(null, c.agent || 'codex'))
  const [loading, setLoading] = useState(false)
  const [query, setQuery] = useState('')
  const [hasHistory, setHasHistory] = useState<boolean | null>(c.mobile || locked ? true : c.id ? null : false)
  const [pending, setPending] = useState(false)
  const [refreshTick, setRefreshTick] = useState(0)

  const agents = (c.host ? ['codex', 'antigravity', 'claude'] : ['codex', 'antigravity', 'claude', 'dsh']) as string[]

  useEffect(() => {
    if (c.mobile || locked) {
      setHasHistory(true)
      return
    }
    if (!c.id) {
      setHasHistory(false)
      return
    }
    let live = true
    call('chat.history', { id: c.id, n: 1 })
      .then((rows) => {
        if (live) setHasHistory(Array.isArray(rows) && rows.length > 0)
      })
      .catch(() => {
        if (live) setHasHistory(true)
      })
    return () => {
      live = false
    }
  }, [c.id, c.mobile, c.updated, locked])

  useEffect(() => {
    let live = true
    setLoading(true)
    call('agents.models', {
      agent,
      ...(c.host ? { host: c.host } : {}),
      ...(c.cwd ? { cwd: c.cwd } : {}),
      ...(refreshTick > 0 ? { refresh: true } : {}),
      detailed: true,
    })
      .then((v) => {
        if (live) setCatalog(normalizeModelCatalog(v, agent))
      })
      .catch(() => {
        if (live) setCatalog(normalizeModelCatalog(null, agent))
      })
      .finally(() => {
        if (live) setLoading(false)
      })
    return () => {
      live = false
    }
  }, [agent, c.host, c.cwd, refreshTick])

  const extraClaude = agent === 'claude' ? ['sonnet', 'opus', 'haiku'] : []
  const modelList: NormalizedModel[] = [
    { id: '', name: t('默认', 'Default') },
    ...catalog.models,
    ...extraClaude
      .filter((id) => !catalog.models.some((m) => m.id === id))
      .map((id) => ({ id, name: id })),
    ...(agent === c.agent && c.model && !catalog.models.some((m) => m.id === c.model) && !extraClaude.includes(c.model)
      ? [{ id: c.model, name: c.model }]
      : []),
  ]
  const q = query.trim().toLowerCase()
  const visibleModels = q
    ? modelList.filter((m) => !m.id || m.id.toLowerCase().includes(q) || m.name.toLowerCase().includes(q))
    : modelList
  const selectedEntry = catalog.models.find((m) => m.id === model)
  const effortLevels = ['', ...(selectedEntry?.efforts?.length ? selectedEntry.efforts : catalog.efforts)]
  const speedChoices = selectedEntry?.speeds?.length ? selectedEntry.speeds : catalog.speeds
  const allowFast = supportsFastTier(agent, speedChoices, c.host, c.mobile)
  const clientLocked = hasHistory !== false || !!c.mobile

  return (
    <Modal
      title={t('模型与推理等级', 'Model and reasoning')}
      close={close}
      extra={
        <button
          type="button"
          className="ic"
          title={t('刷新模型列表', 'Refresh models')}
          onClick={() => setRefreshTick((v) => v + 1)}
        >
          <RefreshCw size={15} className={loading ? 'j-spin' : ''} />
        </button>
      }
    >
      <form
        className="j-form"
        onSubmit={async (e) => {
          e.preventDefault()
          if (pending) return
          setPending(true)
          const nextTier = allowFast ? tier : ''
          const payload = {
            model: model.trim(),
            effort,
            ...(agent === 'codex' && !c.host && !c.mobile ? { tier: nextTier } : {}),
          }
          const ok =
            agent !== c.agent && switchAgent
              ? await switchAgent({ agent, ...payload })
              : await edit(payload)
          if (ok !== false) close()
          setPending(false)
        }}
      >
        <div className="j-line j-engine-row" role="group" aria-label={t('选择客户端', 'Choose AI provider')}>
          {agents.map((a) => (
            <button
              key={a}
              type="button"
              className="j-btn"
              data-qa={'model-agent-' + a}
              disabled={clientLocked || pending}
              aria-pressed={a === agent}
              title={labels[a]}
              onClick={() => {
                if (a === agent) return
                pickAgent(a)
                setModel(a === c.agent ? c.model || '' : '')
                setEffort(a === c.agent ? c.effort || '' : '')
                setTier(a === c.agent ? c.tier || '' : '')
              }}
            >
              <Logo name={a} size={16} />
              <span>{a === 'claude' ? 'Claude' : labels[a]}</span>
            </button>
          ))}
        </div>
        {!c.work && (
          <small className="j-model-hint">
            {clientLocked
              ? t(
                  '已发送消息的对话已锁定客户端。新建对话可切换其他客户端。',
                  'Provider is locked after the first message. Start a new chat to switch.',
                )
              : t(
                  '发送第一条消息后将锁定客户端配置。新建对话可以重新选择。',
                  'Provider locks after the first message. Start a new chat to change it.',
                )}
          </small>
        )}
        {modelList.length > 6 && (
          <input
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            placeholder={t('搜索模型…', 'Filter models…')}
          />
        )}
        <div className="j-line j-model-choices">
          <Logo name={agent} />
          <b>{labels[agent]}</b>
          {visibleModels.map((m) => (
            <button
              key={m.id || '__default__'}
              className="j-btn truncate"
              type="button"
              aria-pressed={m.id === model}
              title={m.detail ? `${m.id} · ${m.detail}` : m.id || labels[agent]}
              onClick={() => {
                setModel(m.id)
                if (m.id.includes('haiku')) setEffort('')
              }}
            >
              {m.name}
            </button>
          ))}
        </div>
        <label>
          {t('模型 ID', 'Model ID')}
          <input
            value={model}
            onChange={(e) => setModel(e.target.value)}
            placeholder={t('留空使用客户端默认模型', 'Client default')}
          />
        </label>
        <label>
          {t('思考强度', 'Reasoning effort')}
          <select value={effort} onChange={(e) => setEffort(e.target.value)}>
            {effortLevels.map((k) => (
              <option key={k} value={k}>
                {effortLabel(k, t)}
              </option>
            ))}
          </select>
        </label>
        {allowFast && (
          <div className="j-line j-speed-row">
            <span className="grow">{t('速度档位', 'Speed')}</span>
            <button
              type="button"
              className="j-btn"
              aria-pressed={!tier}
              onClick={() => setTier('')}
            >
              {t('标准', 'Standard')}
            </button>
            <button
              type="button"
              className="j-btn"
              aria-pressed={tier === 'fast'}
              onClick={() => setTier('fast')}
            >
              <Zap size={13} />
              {t('快速', 'Fast')}
            </button>
          </div>
        )}
        <button
          className="j-btn primary"
          disabled={pending || (!!model.trim() && !/^[\w][\w.\/+:-]{0,255}$/.test(model.trim()))}
        >
          {t('完成', 'Done')}
        </button>
      </form>
    </Modal>
  )
}

export function CommandPanel({ kind, c, t, close, show, overlay, edit, insert }: any) {
  const [data, set] = useState<any>(null),
    [query, filter] = useState(''),
    [error, fail] = useState(''),
    [staged, toggle] = useState(false)
  const [more, extend] = useState(50)
  const [zh, en, Icon] = {
    skills: ['本地技能', 'Client skills', Sparkles],
    mcp: ['当前会话的 MCP 工具', 'Session MCP tools', Wrench],
    tools: ['工具和快捷操作', 'Tools and shortcuts', Wrench],
    usage: ['账号与用量', 'Account and usage', Gauge],
    speed: ['模型速度', 'Service tier', Zap],
    raw: ['CLI 执行记录', 'CLI activity', ScrollText],
    diff: ['工作区改动', 'Workspace changes', FileDiff],
  }[kind]
  useEffect(() => {
    let current = true
    const fetch =
      kind === 'skills'
        ? call('commands.skills', { id: c.id, agent: c.agent })
        : kind === 'diff'
          ? call('commands.diff', { id: c.id })
          : ['usage', 'raw'].includes(kind)
            ? call('chat.history', { id: c.id, n: more })
            : kind === 'speed'
              ? Promise.resolve([])
              : call('chat.toolList', { id: c.id })
    fetch
      .then((v) => {
        if (current) set(v)
      })
      .catch((e) => {
        if (current) fail(e.message)
      })
    return () => {
      current = false
    }
  }, [kind, c.id, c.agent, c.scope, c.board, c.cwd, more])
  const q = query.trim().toLowerCase()
  const agentReserved = reservedFor(c.agent)
  const filtered =
    Array.isArray(data) &&
    data.filter((x) => {
      if (kind === 'skills') {
        const lower = String(x.name || '').toLowerCase()
        const resolved = parseCommand('/' + x.name)?.name
        if (agentReserved.has(lower) || (resolved && agentReserved.has(resolved))) return false
      }
      return (
        !q ||
        [x.name, x.description, x.content, x.role, x.progress?.map((r) => r.text || r.name).join(' ')]
          .join(' ')
          .toLowerCase()
          .includes(q)
      )
    })
  const diff = data?.[staged ? 'staged' : 'working']
  const measured = kind === 'usage' && data?.filter((m) => m.usage && m.role === 'assistant').reverse()
  return (
    <Modal
      title={t(zh, en)}
      symbol={<Icon />}
      close={close}
      wide={['raw', 'diff'].includes(kind)}
      doneLabel={t('完成', 'Done')}
    >
      <div className="j-command-panel" data-qa={'cmd-' + kind}>
        <div className="j-line">
          <b>{labels[c.agent]}</b>
          <span className="grow truncate">{c.model || t('客户端默认', 'Client default')}</span>
          {['usage', 'tools'].includes(kind) && (
            <button className="j-btn" onClick={() => overlay('settings', 'agents')}>
              <Settings2 />
              {t('客户端设置', 'Client settings')}
            </button>
          )}
        </div>
        {['mcp', 'skills', 'raw', 'tools'].includes(kind) && (
          <label className="j-line">
            <Search />
            <input
              className="grow"
              data-initial-focus=""
              value={query}
              placeholder={t('搜索', 'Search')}
              onChange={(e) => filter(e.target.value)}
            />
          </label>
        )}
        {kind === 'tools' && (
          <div className="j-line">
            <button className="j-btn" onClick={() => show('help')}>
              / {t('全部命令', 'All commands')}
            </button>
            <button className="j-btn" onClick={() => show('skills')}>
              <Sparkles />
              {t('技能', 'Skills')}
            </button>
          </div>
        )}
        {error ? (
          <p role="alert">{error}</p>
        ) : !data ? (
          <p>{t('正在读取…', 'Loading…')}</p>
        ) : kind === 'speed' ? (
          c.agent === 'codex' && !c.host ? (
            <>
              <p>
                {t(
                  '快速模式由客户端和账号决定是否可用，可能消耗更多额度。',
                  'Fast mode depends on the client and account and may cost more.',
                )}
              </p>
              {['', 'fast'].map((k) => (
                <button
                  key={k}
                  className="j-option"
                  aria-pressed={(c.tier || '') === k}
                  onClick={async () => {
                    if (await edit({ tier: k })) close()
                  }}
                >
                  <span className="grow">{k ? t('快速', 'Fast') : t('标准', 'Standard')}</span>
                  {(c.tier || '') === k && <Check />}
                </button>
              ))}
            </>
          ) : (
            <p>{t('此客户端使用自身的速度设置。', 'This client manages its own service tier.')}</p>
          )
        ) : kind === 'usage' ? (
          <>
            <p>
              {t(
                '本会话中客户端报告的用量，每轮独立显示。账户剩余额度请在客户端核对。',
                'Provider usage by turn. Check remaining quota in your client.',
              )}
            </p>
            {!measured.length && <small>{t('暂无用量记录', 'No usage data yet')}</small>}
            {measured.map((m) => {
              const u = m.usage
              const input = u.inputTokens ?? u.input_tokens ?? u.prompt_tokens,
                output = u.outputTokens ?? u.output_tokens ?? u.completion_tokens
              const total =
                u.totalTokens ??
                u.total_tokens ??
                u.tokensUsed ??
                u.used ??
                (input != null && output != null ? input + output : null)
              return (
                <div className="j-line j-option" key={m.id}>
                  <span className="grow">
                    #{m.seq}　{t('输入', 'Input')} {input ?? '—'}　{t('输出', 'Output')} {output ?? '—'}
                  </span>
                  <b>{total?.toLocaleString() ?? '—'} tokens</b>
                </div>
              )
            })}
          </>
        ) : kind === 'diff' ? (
          <>
            <div className="j-line">
              {[false, true].map((v) => (
                <button
                  className={'j-btn ' + (staged === v ? 'primary' : '')}
                  key={String(v)}
                  onClick={() => toggle(v)}
                >
                  {v ? t('已暂存', 'Staged') : t('未暂存', 'Unstaged')}
                </button>
              ))}
              <span className="grow" />
              {diff && (
                <button
                  className="ic"
                  aria-label={t('复制差异', 'Copy diff')}
                  onClick={() => navigator.clipboard.writeText(diff).catch(toast)}
                >
                  <Clipboard />
                </button>
              )}
            </div>
            {data.error ? (
              <p>
                {data.error === 'missing'
                  ? t('未找到 Git 客户端', 'Git is unavailable')
                  : data.error === 'large'
                    ? t('差异过大，请在终端检查', 'Open the terminal for this large diff')
                    : t(
                        '请检查所选目录是否为可读取的 Git 仓库',
                        'Check that the folder is a readable Git repository',
                      )}
              </p>
            ) : !diff ? (
              <p>{t('没有受跟踪文件的改动', 'No tracked changes')}</p>
            ) : (
              <pre>{diff}</pre>
            )}
          </>
        ) : (
          <>
            {!filtered.length && (
              <p>
                {q
                  ? t('没有匹配项', 'No matches')
                  : kind === 'skills'
                    ? t('当前目录和此客户端中未发现本地技能', 'No skills found in this workspace or client')
                    : t('暂无记录', 'No entries yet')}
              </p>
            )}
            {kind === 'raw'
              ? filtered
                  .slice()
                  .reverse()
                  .map((m) => (
                    <details key={m.id} className="j-cli-log">
                      <summary>
                        #{m.seq} · {m.role}　{String(m.content || '').slice(0, 70)}
                      </summary>
                      <pre>
                        {(m.progress || [])
                          .map((item) =>
                            [item.type, item.name, item.status, item.text].filter(Boolean).join(' · '),
                          )
                          .join('\n')}
                        {'\n'}
                        {m.content}
                        {m.error}
                      </pre>
                    </details>
                  ))
              : filtered.map((row) =>
                  kind === 'skills' ? (
                    <button
                      className="j-option"
                      key={row.name}
                      onClick={() =>
                        insert((c.agent === 'codex' && row.kind !== 'command' ? '$' : '/') + row.name + ' ')
                      }
                    >
                      <Sparkles />
                      <span className="grow">/{row.name}</span>
                      {row.badge && (
                        <span className={'j-cmd-badge ' + (row.kind === 'command' ? 'native' : 'skill')}>
                          {badgeLabel(row.badge, t)}
                        </span>
                      )}
                    </button>
                  ) : (
                    <details className="j-cli-log" key={row.name}>
                      <summary>{row.name}</summary>
                      <p>{row.description}</p>
                    </details>
                  ),
                )}
          </>
        )}
        {['raw', 'usage'].includes(kind) && data?.length === more && (
          <button className="j-btn" onClick={() => extend(more + 50)}>
            {t('加载更早的记录', 'Load earlier records')}
          </button>
        )}
      </div>
    </Modal>
  )
}

export type InlineMentionItem = {
  name: string
  relPath: string
  parts: string[]
  directory: boolean
  path?: string
}

export function normalizeMentionItem(item: any): InlineMentionItem {
  const parts = Array.isArray(item?.parts)
    ? item.parts.map((p: any) => String(p)).filter(Boolean)
    : String(item?.relPath || item?.path || item?.name || '')
        .split(/[\\/]/)
        .filter(Boolean)
  const name = String(item?.name || parts.at(-1) || item?.relPath || item?.path || '')
  const relPath = String(item?.relPath || item?.path || parts.join('/') || name)
  return {
    name,
    relPath,
    parts,
    directory: !!item?.directory,
  }
}

export function useInlineMention({
  chatId,
  disabled,
  value,
  caret,
  t,
  onSelect,
  onBrowse,
}: {
  chatId?: string
  disabled?: boolean
  value: string
  caret: number
  t: (zh: string, en: string) => string
  onSelect: (item: InlineMentionItem, tokenStart: number, tokenEnd: number) => void
  onBrowse?: () => void
}) {
  const [owner, focus] = useState(false)
  const [dismissed, setDismissed] = useState<string | null>(null)
  const [items, setItems] = useState<InlineMentionItem[]>([])
  const [loading, setLoading] = useState(false)
  const [index, setIndex] = useState(0)
  const listRef = useRef<HTMLDivElement>(null)
  const serial = useRef(0)
  const id = useId()

  const pos = Math.min(Math.max(caret, 0), value.length)
  const before = value.slice(0, pos)
  const match = !disabled && owner ? /(?:^|\s)@([^\s@]*)$/.exec(before) : null
  const query = match ? match[1] : ''
  const tokenStart = match ? pos - query.length - 1 : -1
  const tokenEnd = pos
  const activeKey = match ? `${tokenStart}:${query}` : ''
  const open = !!match && dismissed !== activeKey

  useEffect(() => {
    if (!match) {
      setDismissed(null)
      setItems([])
      setLoading(false)
      return
    }
    if (dismissed === activeKey) return
    const req = ++serial.current
    setLoading(true)
    const timer = window.setTimeout(
      () => {
        call('chat.workspaceSearch', { chatId: chatId || undefined, query, limit: 20 })
          .then((res) => {
            if (serial.current !== req) return
            const rawList = Array.isArray(res?.items) ? res.items : Array.isArray(res) ? res : []
            setItems(rawList.filter(Boolean).map(normalizeMentionItem))
            setIndex(0)
          })
          .catch(() => {
            if (serial.current === req) setItems([])
          })
          .finally(() => {
            if (serial.current === req) setLoading(false)
          })
      },
      query ? 70 : 0,
    )
    return () => window.clearTimeout(timer)
  }, [chatId, query, open, activeKey])

  const activeIndex = items.length ? Math.min(index, items.length - 1) : -1

  useEffect(() => {
    if (activeIndex >= 0) {
      listRef.current?.children[activeIndex]?.scrollIntoView({ block: 'nearest', inline: 'nearest' })
    }
  }, [activeIndex])

  const pick = useCallback(
    (j: number) => {
      if (j < 0 || !items[j] || tokenStart < 0) return
      const chosen = normalizeMentionItem(items[j])
      setDismissed(null)
      onSelect(chosen, tokenStart, tokenEnd)
    },
    [items, tokenStart, tokenEnd, onSelect],
  )

  function key(e: React.KeyboardEvent) {
    if (
      !open ||
      e.nativeEvent?.isComposing ||
      e.keyCode === 229 ||
      e.altKey ||
      e.ctrlKey ||
      e.shiftKey ||
      e.metaKey
    )
      return false
    if (e.key === 'Escape') {
      setDismissed(activeKey)
      e.stopPropagation()
      e.preventDefault()
      return true
    }
    if (!items.length) {
      if (e.key === 'Enter' && query === '') {
        e.stopPropagation()
        e.preventDefault()
        return true
      }
      return false
    }
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      setIndex((activeIndex + (e.key === 'ArrowDown' ? 1 : -1) + items.length) % items.length)
      e.stopPropagation()
      e.preventDefault()
      return true
    }
    if (e.key === 'Enter' || e.key === 'Tab') {
      pick(activeIndex)
      e.stopPropagation()
      e.preventDefault()
      return true
    }
    return false
  }

  return {
    open,
    expanded: open && activeIndex >= 0,
    id,
    index: activeIndex,
    focus,
    key,
    menu: !open ? null : (
      <div className="j-cmd j-mention-pop" data-qa="inline-mention" onMouseDown={(e) => e.preventDefault()}>
        <header className="j-line j-cmd-head">
          <b className="grow">
            @ {query ? query : t('引用工作区文件', 'Mention workspace file')}
          </b>
          {onBrowse && (
            <button
              type="button"
              className="j-cmd-tab"
              data-qa="mention-browse"
              onClick={() => {
                setDismissed(activeKey)
                onBrowse()
              }}
            >
              <FolderOpen size={13} />
              {t('浏览目录', 'Browse')}
            </button>
          )}
          <small>↑ ↓　Enter　Esc</small>
        </header>
        <div
          id={id}
          ref={listRef}
          className="j-command-list"
          role="listbox"
          aria-label={t('工作区文件', 'Workspace files')}
        >
          {loading && !items.length ? (
            <div className="j-cmd-empty">{t('正在搜索工作区…', 'Searching workspace…')}</div>
          ) : !items.length ? (
            <div className="j-cmd-empty">{t('没有匹配的工作区文件', 'No matching workspace files')}</div>
          ) : (
            items.map((item, j) => {
              const parts = Array.isArray(item.parts)
                ? item.parts
                : String(item.relPath || item.path || item.name || '')
                    .split(/[\\/]/)
                    .filter(Boolean)
              const relPath = item.relPath || item.path || parts.join('/') || item.name || String(j)
              const displayName = item.name || parts.at(-1) || relPath
              const parent = parts.length > 1 ? parts.slice(0, -1).join('/') : ''
              return (
                <button
                  key={relPath + ':' + j}
                  id={id + j}
                  type="button"
                  role="option"
                  aria-selected={activeIndex === j}
                  tabIndex={-1}
                  title={relPath}
                  onPointerMove={() => {
                    if (activeIndex !== j) setIndex(j)
                  }}
                  onClick={() => pick(j)}
                >
                  <FileText size={15} />
                  <span className="grow">
                    <span className="j-cmd-title truncate">{displayName}</span>
                    {parent && <small className="truncate">{parent}</small>}
                  </span>
                  {activeIndex === j && <CornerDownLeft size={14} />}
                </button>
              )
            })
          )}
        </div>
      </div>
    ),
  }
}

export function WorkspacePicker({ c, t, attach, close, add, initialQuery = '' }: any) {
  const [parts, walk] = useState<string[]>([])
  const [list, set] = useState<any[]>([])
  const [query, filter] = useState(initialQuery)
  const [limit, more] = useState(80)
  const [error, fail] = useState('')
  const [busy, wait] = useState(true)
  const serial = React.useRef(0)
  const initialized = React.useRef(false)
  const dismiss = () => {
    serial.current++
    close()
  }
  React.useLayoutEffect(
    () => () => {
      serial.current++
    },
    [c.id, c.cwd, parts],
  )
  useEffect(() => {
    let active = true
    wait(true)
    set([])
    if (initialized.current) filter('')
    else {
      initialized.current = true
      filter(initialQuery)
    }
    fail('')
    more(80)
    call('commands.files', { id: c.id, parts })
      .then((data) => {
        if (active) set(data)
      })
      .catch((e) => {
        if (active) fail(e.message)
      })
      .finally(() => {
        if (active) wait(false)
      })
    return () => {
      active = false
    }
  }, [c.id, parts])
  const files = list.filter((f) => !query || f.name.toLowerCase().includes(query.toLowerCase()))
  async function choose(item) {
    if (busy) return
    const next = [...parts, item.name]
    if (item.directory) return walk(next)
    wait(true)
    const request = ++serial.current
    try {
      const file = await call('commands.select', { id: c.id, parts: next })
      if (serial.current === request) add(file)
    } catch (e) {
      if (serial.current === request) {
        fail(e.message)
        wait(false)
      }
    }
  }
  return (
    <Modal
      title={t('引用文件', 'Mention a file')}
      symbol={<Folder />}
      close={dismiss}
      extra={
        <button
          className="j-btn"
          onClick={() => {
            serial.current++
            attach()
          }}
        >
          {t('浏览其他文件', 'Browse other files')}
        </button>
      }
    >
      <section className="j-command-panel" data-qa="workspace-picker">
        <div className="j-line">
          <button
            className="ic"
            disabled={!parts.length}
            title={t('返回上一级', 'Parent folder')}
            onClick={() => walk(parts.slice(0, -1))}
          >
            <ArrowUp />
          </button>
          <span className="grow truncate" title={c.cwd}>
            {['Workspace', ...parts].join(' / ')}
          </span>
        </div>
        <input
          data-initial-focus=""
          aria-label={t('筛选文件', 'Filter files')}
          placeholder={t('按名称查找', 'Filter by name')}
          value={query}
          onChange={(e) => {
            filter(e.target.value)
            more(80)
          }}
          onKeyDown={(e) => {
            if (!e.nativeEvent.isComposing && e.key === 'Enter' && files.length === 1) void choose(files[0])
          }}
        />
        {error ? (
          <p role="alert">{error}</p>
        ) : busy ? (
          <p>{t('读取中…', 'Loading…')}</p>
        ) : files.length === 0 ? (
          <p>{t('此目录没有匹配的文件', 'No matching files in this folder')}</p>
        ) : null}
        <div className="j-command-list">
          {files.slice(0, limit).map((f) => (
            <button
              key={f.name}
              className="j-option"
              disabled={busy}
              title={f.name}
              onClick={() => choose(f)}
            >
              {f.directory ? <Folder /> : <FileText />}
              <span className="grow truncate">{f.name}</span>
            </button>
          ))}
        </div>
        {files.length > limit && (
          <button className="j-btn" onClick={() => more(limit + 80)}>
            {t('显示更多', 'Show more')}
          </button>
        )}
      </section>
    </Modal>
  )
}

function toDatetimeLocal(ms: number) {
  const d = new Date(ms)
  const pad = (v: number) => String(v).padStart(2, '0')
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T${pad(d.getHours())}:${pad(d.getMinutes())}`
}

const FREQUENCIES: Array<[string, string, string]> = [
  ['once', '仅一次', 'Once'],
  ['hourly', '每小时', 'Hourly'],
  ['daily', '每天', 'Daily'],
  ['weekdays', '周一至周五', 'Weekdays'],
  ['weekly', '每周', 'Weekly'],
  ['monthly', '每月', 'Monthly'],
]

function frequencyName(freq: string, t: (zh: string, en: string) => string) {
  const found = FREQUENCIES.find(([k]) => k === freq)
  return found ? t(found[1], found[2]) : freq
}

export function ScheduleEditorModal({
  c,
  initial,
  t,
  close,
  onSaved,
}: {
  c?: any
  initial?: {
    id?: string
    prompt?: string
    at?: number
    minutes?: number
    frequency?: string
    enabled?: boolean
    web?: boolean
    todos?: boolean
    isTimer?: boolean
  }
  t: (zh: string, en: string) => string
  close: () => void
  onSaved?: (job: any) => void
}) {
  const isEditing = !!initial?.id
  const startCountdown =
    !isEditing && (initial?.minutes != null || (initial?.isTimer === true && !initial?.at))
  const [timingMode, setTimingMode] = useState<'minutes' | 'datetime'>(
    startCountdown ? 'minutes' : 'datetime',
  )
  const [prompt, setPrompt] = useState(initial?.prompt || '')
  const [minutes, setMinutes] = useState<number>(initial?.minutes || 15)
  const [atInput, setAtInput] = useState(() =>
    toDatetimeLocal(initial?.at && initial.at > Date.now() ? initial.at : Date.now() + 3600000),
  )
  const [frequency, setFrequency] = useState(initial?.frequency || 'once')
  const [enabled, setEnabled] = useState(initial?.enabled ?? true)
  const [todos, setTodos] = useState(!!initial?.todos)
  const [web, setWeb] = useState(!!initial?.web)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')

  const previewMs =
    timingMode === 'minutes' ? Date.now() + Math.max(1, minutes) * 60000 : Date.parse(atInput)
  const validTime =
    timingMode === 'minutes'
      ? Number.isInteger(minutes) && minutes >= 1 && minutes <= 525600
      : Number.isFinite(previewMs) && (!enabled || previewMs > Date.now())

  async function save(e: React.FormEvent) {
    e.preventDefault()
    if (busy || !prompt.trim()) return
    if (!validTime) {
      setError(t('请设置未来的有效时间（倒计时 1~525600 分钟）。', 'Choose a valid future time (1–525600 min).'))
      return
    }
    setBusy(true)
    setError('')
    try {
      const payload: any = {
        ...(initial?.id ? { id: initial.id } : {}),
        prompt: prompt.trim(),
        frequency: timingMode === 'minutes' && !isEditing ? frequency : frequency,
        enabled,
        ...(timingMode === 'minutes' ? { minutes } : { at: previewMs }),
        ...(!c?.work ? { todos, web: todos ? false : web } : {}),
      }
      const saved = c?.id
        ? await call('chat.scheduleSave', { ...payload, chatId: c.id })
        : await call('life.schedule.save', payload)
      toast(
        isEditing
          ? t('已更新定时任务', 'Schedule updated')
          : t('已创建定时任务，将在指定时间自动执行', 'Scheduled task saved'),
      )
      onSaved?.(saved)
      close()
    } catch (err: any) {
      setError(String(err?.message || err))
    } finally {
      setBusy(false)
    }
  }

  return (
    <Modal
      title={isEditing ? t('编辑定时任务', 'Edit scheduled task') : t('定时任务', 'Schedule task')}
      symbol={<CalendarClock size={18} />}
      close={close}
    >
      <form className="j-form j-schedule-editor" data-qa="schedule-editor" onSubmit={(e) => void save(e)}>
        <div className="j-line">
          <div className="j-cmd-tabs" role="tablist">
            <button
              type="button"
              role="tab"
              aria-selected={timingMode === 'minutes'}
              className={'j-cmd-tab' + (timingMode === 'minutes' ? ' active' : '')}
              onClick={() => setTimingMode('minutes')}
            >
              <Clock size={13} />
              {t('倒计时', 'Countdown')}
            </button>
            <button
              type="button"
              role="tab"
              aria-selected={timingMode === 'datetime'}
              className={'j-cmd-tab' + (timingMode === 'datetime' ? ' active' : '')}
              onClick={() => setTimingMode('datetime')}
            >
              <CalendarClock size={13} />
              {t('指定时间 / 周期', 'Date & repeat')}
            </button>
          </div>
          <span className="grow" />
          <label className="j-line j-schedule-toggle">
            <input type="checkbox" checked={enabled} onChange={(e) => setEnabled(e.target.checked)} />
            <span>{t('启用', 'Enabled')}</span>
          </label>
        </div>

        <label>
          {t('任务内容', 'Task instructions')}
          <textarea
            data-initial-focus=""
            rows={3}
            value={prompt}
            onChange={(e) => setPrompt(e.target.value)}
            placeholder={t('让 Jarvis 到时执行什么？', 'What should Jarvis run at trigger time?')}
          />
        </label>

        {timingMode === 'minutes' ? (
          <div className="j-schedule-countdown">
            <div className="j-line j-schedule-presets">
              {[5, 15, 30, 60, 120].map((m) => (
                <button
                  key={m}
                  type="button"
                  className="j-btn"
                  aria-pressed={minutes === m}
                  onClick={() => setMinutes(m)}
                >
                  {m < 60 ? `${m} ${t('分钟', 'min')}` : `${m / 60} ${t('小时', 'hr')}`}
                </button>
              ))}
            </div>
            <label>
              {t('自定义分钟数', 'Minutes from now')}
              <input
                type="number"
                min={1}
                max={525600}
                value={minutes}
                onChange={(e) => setMinutes(Math.max(1, Math.min(525600, Math.floor(Number(e.target.value) || 1))))}
              />
            </label>
          </div>
        ) : (
          <label>
            {t('下次执行时间', 'Next run')}
            <input type="datetime-local" value={atInput} onChange={(e) => setAtInput(e.target.value)} />
          </label>
        )}

        <label>
          <span className="j-line">
            <Repeat size={14} />
            {t('重复频率', 'Repeat')}
          </span>
          <select value={frequency} onChange={(e) => setFrequency(e.target.value)}>
            {FREQUENCIES.map(([k, zh, en]) => (
              <option key={k} value={k}>
                {t(zh, en)}
              </option>
            ))}
          </select>
        </label>

        {!c?.work && (
          <div className="j-schedule-opts">
            <label className="j-line">
              <input
                type="checkbox"
                checked={todos}
                onChange={(e) => {
                  setTodos(e.target.checked)
                  if (e.target.checked) setWeb(false)
                }}
              />
              <ListChecks size={14} />
              <span>{t('附上未完成待办（不含私密）', 'Include open non-private to-dos')}</span>
            </label>
            <label className="j-line">
              <input
                type="checkbox"
                disabled={todos}
                checked={!todos && web}
                onChange={(e) => setWeb(e.target.checked)}
              />
              <Globe size={14} />
              <span>{t('允许搜索公开网页', 'Allow public web search')}</span>
            </label>
          </div>
        )}

        <div className="j-schedule-confirm" data-qa="schedule-confirmation">
          <div className="j-line">
            <CalendarClock size={15} />
            <strong>{t('执行确认', 'Execution summary')}</strong>
          </div>
          <small>
            {c?.work
              ? t(
                  `绑定至当前 Work 会话（${labels[c.agent] || c.agent}），按当前权限与目录运行。`,
                  `Bound to this Work session (${labels[c.agent] || c.agent}) with current permissions and folder.`,
                )
              : t(
                  '由本机 Jarvis 在后台运行，结果会记录在当前会话并通知你。',
                  'Runs locally while Jarvis is open and posts the result in this chat.',
                )}
          </small>
          {validTime && (
            <small className="j-schedule-when">
              {t('预计触发：', 'Scheduled for: ')}
              {new Date(previewMs).toLocaleString()} · {frequencyName(frequency, t)}
            </small>
          )}
        </div>

        {error && (
          <p className="j-error" role="alert">
            {error}
          </p>
        )}

        <div className="j-line end">
          {isEditing && initial?.id && (
            <>
              <button
                type="button"
                className="j-btn"
                disabled={busy}
                onClick={() => {
                  void call('life.schedule.run', { id: initial.id }).catch(toast)
                  toast(t('已立即触发定时任务', 'Triggered scheduled task'))
                  close()
                }}
              >
                <Play size={14} />
                {t('立即运行', 'Run now')}
              </button>
              <button
                type="button"
                className="j-btn danger"
                disabled={busy}
                onClick={async () => {
                  setBusy(true)
                  try {
                    await call('life.schedule.delete', { id: initial.id })
                    toast(t('已删除定时任务', 'Schedule deleted'))
                    close()
                  } catch (err) {
                    toast(err)
                  } finally {
                    setBusy(false)
                  }
                }}
              >
                <Trash2 size={14} />
                {t('删除', 'Delete')}
              </button>
            </>
          )}
          <span className="grow" />
          <button type="button" className="j-btn" onClick={close}>
            {t('取消', 'Cancel')}
          </button>
          <button type="submit" className="j-btn primary" disabled={busy || !prompt.trim() || !validTime}>
            {t('保存任务', 'Save schedule')}
          </button>
        </div>
      </form>
    </Modal>
  )
}

export function SessionScheduleBar({
  c,
  t,
  onEdit,
}: {
  c: any
  t: (zh: string, en: string) => string
  onEdit: (job: any) => void
}) {
  const [jobs, setJobs] = useState<any[]>([])
  const [tick, setTick] = useState(0)

  useEffect(() => {
    if (!c?.id || c.mobile) {
      setJobs([])
      return
    }
    let alive = true
    const load = () => {
      call('life.schedule.list')
        .then((res) => {
          if (!alive) return
          const list = Array.isArray(res?.items) ? res.items : []
          setJobs(list.filter((j: any) => j.chatId === c.id))
        })
        .catch(() => {})
    }
    load()
    const off = on('life.change', (ev) => {
      if (!ev?.kind || String(ev.kind).startsWith('schedule')) load()
    })
    return () => {
      alive = false
      off()
    }
  }, [c?.id, c?.mobile, tick])

  if (!jobs.length) return null

  const formatTime = (job: any) => {
    if (job.running) return t('执行中', 'Running')
    if (job.error) return t('执行失败', 'Failed')
    if (!job.enabled) return job.lastRun ? t('已完成', 'Completed') : t('已暂停', 'Paused')
    const diffMin = Math.round((job.at - Date.now()) / 60000)
    if (diffMin >= 1 && diffMin < 60) return t(`${diffMin} 分钟后`, `in ${diffMin}m`)
    return new Date(job.at).toLocaleString([], {
      month: 'short',
      day: 'numeric',
      hour: '2-digit',
      minute: '2-digit',
    })
  }

  return (
    <section
      className={'j-schedule-bar ' + (c.work ? 'work' : 'home')}
      data-qa={c.work ? 'work-schedule-bar' : 'home-run-bar'}
      aria-label={t('会话定时任务', 'Session schedules')}
    >
      {jobs.map((job) => (
        <div key={job.id} className="j-line j-schedule-pill" data-schedule-id={job.id}>
          <Clock size={14} className={job.running ? 'j-spin' : ''} />
          <button
            type="button"
            className="j-flat grow truncate j-schedule-title"
            disabled={job.running}
            title={job.prompt}
            onClick={() => onEdit(job)}
          >
            <span className="truncate">{job.prompt}</span>
          </button>
          <small className="j-schedule-status">
            {formatTime(job)}
            {job.frequency && job.frequency !== 'once' ? ' · ' + frequencyName(job.frequency, t) : ''}
          </small>
          <button
            type="button"
            className="ic"
            disabled={job.running}
            data-qa="schedule-toggle"
            title={job.enabled ? t('暂停定时任务', 'Pause schedule') : t('恢复定时任务', 'Resume schedule')}
            onClick={async () => {
              try {
                const nextEnabled = !job.enabled
                const patch: any = { id: job.id, enabled: nextEnabled }
                if (nextEnabled && job.at <= Date.now() && (!job.frequency || job.frequency === 'once')) {
                  patch.minutes = 15
                }
                await call('life.schedule.save', patch)
                setTick((v) => v + 1)
              } catch (err) {
                toast(err)
              }
            }}
          >
            {job.enabled ? <Pause size={13} /> : <Play size={13} />}
          </button>
          <button
            type="button"
            className="ic"
            disabled={job.running}
            data-qa="schedule-run-now"
            title={t('立即运行', 'Run now')}
            onClick={() =>
              call('life.schedule.run', { id: job.id })
                .then(() => {
                  toast(t('已触发执行', 'Triggered'))
                  setTick((v) => v + 1)
                })
                .catch(toast)
            }
          >
            <Zap size={13} />
          </button>
          <button
            type="button"
            className="ic"
            disabled={job.running}
            data-qa="schedule-edit"
            title={t('编辑', 'Edit')}
            onClick={() => onEdit(job)}
          >
            <Pencil size={13} />
          </button>
          <button
            type="button"
            className="ic"
            disabled={job.running}
            data-qa="schedule-delete"
            title={t('删除', 'Delete')}
            onClick={() =>
              call('life.schedule.delete', { id: job.id })
                .then(() => setTick((v) => v + 1))
                .catch(toast)
            }
          >
            <Trash2 size={13} />
          </button>
        </div>
      ))}
      {!c.work && (
        <button
          type="button"
          className="j-flat j-schedule-all"
          onClick={() => navigate('todos', 'scheduled')}
        >
          {t('全部计划', 'All schedules')}
        </button>
      )}
    </section>
  )
}
