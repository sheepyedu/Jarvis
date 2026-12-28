import React, { memo, useEffect, useState, useRef, useMemo } from 'react'
import Markdown, { defaultUrlTransform } from 'react-markdown'
import remarkGfm from 'remark-gfm'
import remarkMath from 'remark-math'
import rehypeKatex from 'rehype-katex'
import 'katex/dist/katex.min.css'
import purify from 'dompurify'
import {
  Copy,
  Undo,
  WrapText,
  Maximize2,
  Download,
  FileText,
  FolderOpen,
  ChevronLeft,
  ChevronRight,
  ZoomIn,
  ZoomOut,
  ImageOff,
} from 'lucide-react'
import { call, run, toast, basename } from './api'
import { Modal, useView, useApp } from './Shared'
const plugins = [remarkGfm, remarkMath],
  rehype: any = [[rehypeKatex, { trust: false, maxSize: 20, maxExpand: 500 }]]
const local = (s: string) =>
  !!s &&
  !/^(?:https?:|mailto:|data:|javascript:|#|\/\/)/i.test(s) &&
  (!/^[\w+.-]+:/i.test(s) || /^(?:file:|sandbox:|[a-z]:[\\/])/i.test(s))
const urlTransform = (s: string) => (local(s) ? s : defaultUrlTransform(s))
function PDF({ url }) {
  const { t } = useView()
  const [doc, load] = useState<any>(),
    [page, go] = useState(1),
    [scale, zoom] = useState(1),
    [err, error] = useState('')
  const canvas = useRef<HTMLCanvasElement>(null),
    host = useRef<HTMLDivElement>(null)
  useEffect(() => {
    const controller = new AbortController()
    let disposed = false,
      task
    ;(async () => {
      const pdf = await import('pdfjs-dist')
      pdf.GlobalWorkerOptions.workerSrc = (await import('pdfjs-dist/build/pdf.worker.min.mjs?url')).default
      const file = await fetch(url, { signal: controller.signal })
      if (!file.ok) throw Error('Unable to open PDF')
      const data = await file.arrayBuffer()
      if (disposed) return
      task = pdf.getDocument({ data, enableXfa: false, isEvalSupported: false, useSystemFonts: true } as any)
      const result = await task.promise
      if (!disposed) load(result)
    })().catch(() => {
      if (!disposed)
        error(
          t(
            '无法预览此 PDF，请检查文件是否完整。',
            'Could not preview this PDF. Check that the file is complete.',
          ),
        )
    })
    return () => {
      disposed = true
      controller.abort()
      task?.destroy().catch(() => {})
    }
  }, [url])
  useEffect(() => {
    if (!doc) return
    let job,
      disposed = false,
      frame,
      serial = 0
    const draw = () => {
      cancelAnimationFrame(frame)
      frame = requestAnimationFrame(async () => {
        const n = ++serial
        try {
          const p = await doc.getPage(page)
          if (disposed || n !== serial) return
          job?.cancel()
          const c = canvas.current,
            room = host.current.clientWidth - 32,
            base = p.getViewport({ scale: 1 })
          const w = Math.max(100, room * scale),
            vp = p.getViewport({ scale: Math.min(3, (w * devicePixelRatio) / base.width) })
          delete c.dataset.painted
          c.width = vp.width
          c.height = vp.height
          c.style.width = w + 'px'
          job = p.render({ canvas: c, viewport: vp })
          await job.promise
          if (!disposed && n === serial) {
            error('')
            c.dataset.painted = String(page)
          }
        } catch (e) {
          if (!disposed && e.name !== 'RenderingCancelledException') error(e.message)
        }
      })
    }
    const observer = new ResizeObserver(draw)
    observer.observe(host.current)
    draw()
    return () => {
      disposed = true
      observer.disconnect()
      cancelAnimationFrame(frame)
      job?.cancel()
    }
  }, [doc, page, scale])
  return (
    <div className="pdf">
      <div className="j-line mid">
        <button className="ic" disabled={page === 1} onClick={() => go(page - 1)}>
          <ChevronLeft />
        </button>
        {page} / {doc?.numPages || '…'}
        <button className="ic" disabled={!doc || page === doc.numPages} onClick={() => go(page + 1)}>
          <ChevronRight />
        </button>
        <button className="ic" onClick={() => zoom(Math.max(0.5, scale - 0.2))}>
          <ZoomOut />
        </button>
        <button className="ic" onClick={() => zoom(Math.min(3, scale + 0.2))}>
          <ZoomIn />
        </button>
        {err}
      </div>
      <div ref={host}>
        <canvas ref={canvas} />
      </div>
    </div>
  )
}
const REMOTE_IMAGES = new Set(['png', 'jpg', 'jpeg', 'gif', 'webp', 'avif', 'bmp', 'ico'])
const REMOTE_VIDEOS = new Set(['webm', 'mp4', 'mov', 'm4v', 'ogv'])
const REMOTE_AUDIOS = new Set(['wav', 'mp3', 'm4a', 'ogg', 'aac', 'flac', 'opus'])
const REMOTE_TEXTS = new Set([
  'txt', 'md', 'mdx', 'sql', 'js', 'ts', 'jsx', 'tsx', 'java', 'cs', 'c', 'h', 'cpp',
  'py', 'sh', 'ini', 'css', 'json', 'jsonl', 'csv', 'xml', 'tex', 'log', 'rs', 'toml',
  'html', 'htm', 'svg', 'yaml', 'yml', 'swift',
])
function classifyRemoteExt(ext: string) {
  if (REMOTE_IMAGES.has(ext)) return 'image'
  if (REMOTE_VIDEOS.has(ext)) return 'video'
  if (REMOTE_AUDIOS.has(ext)) return 'audio'
  if (ext === 'pdf') return 'pdf'
  if (REMOTE_TEXTS.has(ext)) return 'text'
  return 'file'
}
function Media({ a, thumb = false, onImageError }: any) {
  if (a.kind === 'image')
    return (
      <img
        className={thumb ? 'inpic' : 'viewpic'}
        src={a.url}
        loading="lazy"
        alt={a.name}
        onError={onImageError}
      />
    )
  if (a.kind === 'audio') return <audio controls preload="metadata" src={a.url} />
  if (a.kind === 'video') return <video controls preload="metadata" src={a.url} />
}
function saveError(message: string, t) {
  if (message === 'save_changed')
    return t('文件已变更，请确认内容后重新另存。', 'The file changed. Check its contents and save again.')
  if (message === 'save_invalid')
    return t('请选择普通文件作为保存目标。', 'Choose a regular file as the destination.')
  if (message === 'save_cleanup')
    return t(
      '另存失败，目标目录中可能有临时文件。',
      'Save failed. A temporary file may remain in the destination folder.',
    )
  if (/ENOSPC|EDQUOT/.test(message))
    return t('磁盘空间不足，另存失败。', 'Not enough space to save the file.')
  if (/EBUSY/.test(message))
    return t('文件正在使用，请关闭后重试。', 'The file is in use. Close it and try again.')
  if (/save_readonly|EROFS|EACCES|EPERM/.test(message))
    return t(
      '无法写入，请检查目标是否只读或选择其他位置。',
      'Cannot write here. Check permissions or choose another location.',
    )
  if (/ENOENT/.test(message))
    return t('找不到文件或目标文件夹，请重新选择。', 'File or destination folder not found. Choose again.')
  return t('另存失败，请检查文件和保存位置。', 'Save failed. Check the file and destination.')
}
export function Attachment({ chatId, file, label, inline = false }: any) {
  const { t } = useView(),
    app = useApp(),
    [info, set] = useState<any>(),
    [open, show] = useState(false),
    [error, fail] = useState(''),
    [saveState, setSaveState] = useState('idle'),
    saving = useRef(false),
    thumbFallbackTried = useRef(false)
  const chat = app?.all?.items?.find((x: any) => x.id === chatId)
  const isRemotePath =
    typeof file === 'string' &&
    !/^[A-Za-z]:[\\/]/.test(file) &&
    (/^remote:/i.test(file) ||
      (Boolean(chat?.host) && (file.startsWith('/') || file.startsWith('~/') || !file.includes('\\'))))
  const isRemote = Boolean(chat?.host) || isRemotePath
  const remotePath = typeof file === 'string' ? file.replace(/^remote:/i, '') : ''
  const props = { chatId, file }
  async function save() {
    if (saving.current) return
    saving.current = true
    setSaveState('saving')
    try {
      const saved = isRemote
        ? await call<boolean>('remote.download', { chatId, path: remotePath })
        : await call<boolean>('files.save', props)
      setSaveState(saved ? 'saved' : 'cancelled')
      if (saved) toast(t('文件已另存', 'File saved'))
    } catch (e) {
      setSaveState('failed')
      toast(saveError(String(e?.message || e), t))
    } finally {
      saving.current = false
    }
  }
  useEffect(() => {
    let ok = true
    let mediaToken = ''
    let blobUrl = ''
    thumbFallbackTried.current = false
    fail('')
    set(null)
    if (!isRemote) {
      call('files.info', { ...props, content: open })
        .then((a) => ok && set(a))
        .catch((e) => ok && fail(e.message))
      return () => {
        ok = false
      }
    }
    ;(async () => {
      const ext = remotePath.includes('.') ? remotePath.split('.').pop()!.toLowerCase() : ''
      const guessedKind = classifyRemoteExt(ext)
      const media = await call('remote.mediaUrl', { chatId, path: remotePath })
      if (!ok) {
        if (media?.token) call('remote.mediaClose', { token: media.token }).catch(() => {})
        return
      }
      mediaToken = media?.token || ''
      const stat = media?.stat || null
      const kind =
        stat?.kind && stat.kind !== 'binary' && stat.kind !== 'office' ? stat.kind : guessedKind
      const next: any = {
        file: remotePath,
        name: basename(stat?.path || remotePath),
        ext,
        size: stat?.size || 0,
        kind,
        url: media?.url || '',
        remote: true,
        token: mediaToken,
      }
      if (open && (kind === 'text' || kind === 'pdf')) {
        try {
          const readRes = await call('remote.read', { chatId, path: remotePath })
          if (!ok) return
          if (kind === 'text') {
            next.content = readRes?.content || ''
            next.truncated = (readRes?.stat?.size || 0) > 4 * 1024 * 1024
          } else if (kind === 'pdf' && readRes?.base64) {
            const bytes = Uint8Array.from(atob(readRes.base64), (ch) => ch.charCodeAt(0))
            blobUrl = URL.createObjectURL(new Blob([bytes], { type: 'application/pdf' }))
            next.url = blobUrl
          }
        } catch (err: any) {
          if (ok) fail(err?.message || String(err))
          return
        }
      }
      if (ok) set(next)
    })().catch((e) => ok && fail(e?.message || String(e)))
    return () => {
      ok = false
      if (mediaToken) call('remote.mediaClose', { token: mediaToken }).catch(() => {})
      if (blobUrl) URL.revokeObjectURL(blobUrl)
    }
  }, [file, chatId, open, isRemote, remotePath])
  const handleRemoteImageError = () => {
    if (!isRemote || thumbFallbackTried.current) return
    thumbFallbackTried.current = true
    call('remote.thumbnail', { chatId, path: remotePath })
      .then((thumb) => {
        if (thumb?.dataUrl) {
          set((prev: any) => (prev ? { ...prev, url: thumb.dataUrl } : prev))
        }
      })
      .catch(() => {})
  }
  const actions = (
    <>
      <button
        className="ic"
        title={t('另存为', 'Save as')}
        aria-busy={saveState === 'saving'}
        disabled={saveState === 'saving' || !!error}
        data-save={saveState}
        onClick={save}
      >
        <Download />
      </button>
      {!isRemote && (
        <button
          className="ic"
          title={t('在文件资源管理器中显示', 'Show in Explorer')}
          onClick={() => run('files.reveal', props)}
        >
          <FolderOpen />
        </button>
      )}
    </>
  )
  const name = info?.name || basename(isRemote ? remotePath : file)
  return (
    <span className={inline ? 'j-attachment in' : 'j-attachment'} title={error || file}>
      {inline && info && ['image', 'audio', 'video'].includes(info.kind) && (
        <span onClick={() => info.kind === 'image' && show(true)}>
          <Media a={info} thumb onImageError={handleRemoteImageError} />
        </span>
      )}
      <span className="j-file">
        <button onClick={() => (error ? toast(error) : show(true))}>
          {error ? <ImageOff /> : <FileText />}
          <span className="truncate">{label || name}</span>
        </button>
        {!error && actions}
      </span>
      {open && (
        <Modal wide close={() => show(false)} extra={actions} title={name}>
          <div className="docview">
            {error ||
              (!info ? (
                '…'
              ) : info.kind === 'pdf' ? (
                <PDF key={info.url} url={info.url} />
              ) : info.kind === 'text' ? (
                <>
                  {info.truncated && <p>{t('文件较长，此处仅预览前 4 MB。', 'Showing the first 4 MB.')}</p>}
                  {['md', 'mdx'].includes(info.ext) ? (
                    <Rich text={info.content || ''} chatId={chatId} />
                  ) : ['html', 'htm', 'svg'].includes(info.ext) ? (
                    <StaticDocument source={info.content || ''} />
                  ) : (
                    <pre>{info.content}</pre>
                  )}
                </>
              ) : info.kind === 'file' ? (
                <div className="j-center">
                  <FileText size={50} />
                  <h3>{name}</h3>
                  <p>{Math.ceil(info.size / 1024)} KB</p>
                  {isRemote ? (
                    <button className="j-btn" onClick={save}>
                      {t('下载到本地', 'Download file')}
                    </button>
                  ) : (
                    <button className="j-btn" onClick={() => run('files.reveal', props)}>
                      {t('在文件资源管理器中显示', 'Show in Explorer')}
                    </button>
                  )}
                </div>
              ) : (
                <Media a={info} onImageError={handleRemoteImageError} />
              ))}
          </div>
        </Modal>
      )}
    </span>
  )
}
const CodeActions = React.createContext<{ quote?: (source: string) => void; streaming?: boolean }>({})
function StaticDocument({ source }: { source: string }) {
  // The preview gets no scripts, external resources, clickable destinations
  // or form actions. Keep the same restrictions for snippets and local files.
  const html = useMemo(
    () =>
      '<meta http-equiv="Content-Security-Policy" content="default-src &apos;none&apos;; img-src data:; style-src &apos;unsafe-inline&apos;">' +
      purify.sanitize(source, {
        FORBID_TAGS: [
          'iframe',
          'form',
          'object',
          'embed',
          'base',
          'link',
          'meta',
          'script',
          'frame',
          'portal',
        ],
        FORBID_ATTR: ['href', 'action', 'srcdoc', 'xlink:href', 'formaction', 'target'],
      }),
    [source],
  )
  return <iframe title="Local preview" sandbox="" srcDoc={html} />
}

function Code({ children }: any) {
  const { t } = useView(),
    { quote, streaming } = React.useContext(CodeActions)
  const [copied, mark] = useState(false),
    [wrapped, wrap] = useState(false),
    [expanded, expand] = useState(false),
    [size, zoom] = useState(13)
  const language = String(children?.props?.className || '').match(/(?:^|\s)language-([^\s]+)/)?.[1] || ''
  const raw = String(children?.props?.children ?? '')
  const diagram = language.toLowerCase() === 'mermaid'
  const previewable = (diagram || /^html?$/i.test(language)) && !streaming
  const [preview, show] = useState(diagram),
    [large, resize] = useState(false)
  const viewing = preview && previewable
  const source = raw.replace(/\n$/, '')
  const lines = source.split('\n', 25)
  const foldable = lines.length > 24 && (!streaming || source.length > 32768)
  const snippet = foldable && !expanded ? lines.slice(0, 24).join('\n') : source
  const previewNode = () => (diagram ? <Diagram source={source} /> : <StaticDocument source={source} />)
  return (
    <div className="j-code j-code-panel">
      <div className="j-code-head j-line">
        <b className="truncate grow">{language.toUpperCase() || t('代码', 'Code')}</b>
        {previewable && (
          <>
            <button className="j-code-action" onClick={() => show(!preview)}>
              {viewing ? t('源码', 'Source') : t('预览', 'Preview')}
            </button>
            <button className="ic" title={t('放大预览', 'Large preview')} onClick={() => resize(true)}>
              <Maximize2 />
            </button>
          </>
        )}
        {!viewing && (
          <>
            <button
              className="ic"
              title={wrapped ? t('取消自动换行', 'Disable line wrap') : t('自动换行', 'Wrap lines')}
              aria-pressed={wrapped}
              onClick={() => wrap(!wrapped)}
            >
              <WrapText />
            </button>
            <button
              className="ic"
              title={t('减小字号', 'Smaller text')}
              disabled={size <= 11}
              onClick={() => zoom(size - 2)}
            >
              <ZoomOut />
            </button>
            <button
              className="j-code-action"
              title={t('恢复默认字号', 'Reset text size')}
              disabled={size === 13}
              onClick={() => zoom(13)}
            >
              {size}px
            </button>
            <button
              className="ic"
              title={t('增大字号', 'Larger text')}
              disabled={size >= 23}
              onClick={() => zoom(size + 2)}
            >
              <ZoomIn />
            </button>
          </>
        )}
        {quote && !streaming && (
          <button
            className="ic"
            title={t('引用代码到草稿', 'Quote code in draft')}
            onClick={() => quote(source)}
          >
            <Undo />
          </button>
        )}
        <button
          title={t('复制代码', 'Copy code')}
          className="ic"
          onClick={() =>
            navigator.clipboard
              .writeText(raw)
              .then(() => {
                mark(true)
                setTimeout(() => mark(false), 1400)
              })
              .catch(toast)
          }
        >
          {copied ? '✓' : <Copy />}
        </button>
      </div>
      {viewing ? (
        <div className="j-code-preview">{previewNode()}</div>
      ) : (
        <>
          <pre style={{ fontSize: size }} data-wrap={wrapped}>
            <code className={children?.props?.className}>{snippet}</code>
          </pre>
          {foldable && (
            <button className="j-code-fold" aria-expanded={expanded} onClick={() => expand(!expanded)}>
              {expanded ? t('收起代码', 'Collapse') : t('展开全部代码', 'Show all code')}
            </button>
          )}
        </>
      )}
      {large && previewable && (
        <Modal title={t('放大预览', 'Large preview')} wide close={() => resize(false)}>
          <div className="docview j-md j-code-large">{previewNode()}</div>
        </Modal>
      )}
    </div>
  )
}

function MarkdownTable({ children }: any) {
  const { t } = useView()
  const [position, set] = useState(0)
  const sections = React.Children.toArray(children).filter(React.isValidElement) as React.ReactElement<any>[]
  const head = sections.find((el) => el.type === 'thead'),
    body = sections.find((el) => el.type === 'tbody')
  const rows = React.Children.toArray(body?.props.children).filter(
    React.isValidElement,
  ) as React.ReactElement<any>[]
  const cols = React.Children.toArray(rows[0]?.props.children).filter(React.isValidElement).length
  const stride = Math.max(8, Math.min(60, Math.floor(240 / Math.max(1, cols))))
  const pages = Math.ceil(rows.length / stride),
    page = Math.min(position, Math.max(0, pages - 1))
  return (
    <div className="j-table">
      {pages > 1 && (
        <div className="j-line j-table-nav">
          <small className="grow">
            {page * stride + 1}–{Math.min((page + 1) * stride, rows.length)} / {rows.length}
          </small>
          <button
            className="ic"
            title={t('上一页', 'Previous page')}
            disabled={!page}
            onClick={() => set(page - 1)}
          >
            <ChevronLeft />
          </button>
          <small>
            {page + 1}/{pages}
          </small>
          <button
            className="ic"
            title={t('下一页', 'Next page')}
            disabled={page === pages - 1}
            onClick={() => set(page + 1)}
          >
            <ChevronRight />
          </button>
        </div>
      )}
      <div className="table-wrap">
        <table>
          {pages > 1 ? (
            <>
              {head}
              <tbody>{rows.slice(page * stride, (page + 1) * stride)}</tbody>
            </>
          ) : (
            children
          )}
        </table>
      </div>
    </div>
  )
}
let diagramLibrary: Promise<void> | undefined
function Diagram({ source }) {
  const mount = useRef(null)
  useEffect(() => {
    let active = true
    if (!diagramLibrary)
      diagramLibrary = new Promise<void>((resolve, reject) => {
        const script = document.createElement('script')
        script.src = './diagram.js'
        script.onload = () => resolve()
        script.onerror = () => {
          diagramLibrary = undefined
          reject(new Error('Diagram unavailable'))
        }
        document.head.append(script)
      })
    const draw = async () => {
      await diagramLibrary
      ;(window as any).katex ??= (await import('katex')).default
      const svg = await (window as any).JarvisDiagram.draw(source)
      if (active && svg instanceof SVGElement) mount.current.replaceChildren(svg)
    }
    draw().catch(() => {
      if (active) mount.current.textContent = source
    })
    return () => {
      active = false
    }
  }, [source])
  return <div className="diagram" ref={mount} />
}
function mathInProse(text: string) {
  return text
    .replace(/\\\[([\s\S]*?)\\\]/g, (_, v) => '\n$$\n' + v + '\n$$\n')
    .replace(/\\\((.*?)\\\)/g, (_, v) => '$' + v + '$')
}
// Convert alternate formula delimiters only in prose. Changing them in
// fenced code alters copied source, especially regexes and LaTeX examples.
function normalizeMath(text: string) {
  if (!text.includes('\\(') && !text.includes('\\[')) return text
  const result: string[] = []
  let fence = '',
    block = 0
  for (const hit of text.matchAll(/^ {0,3}(`{3,}|~{3,})([^\n]*)/gm)) {
    const marker = hit[1]
    if (!fence) {
      result.push(mathInProse(text.slice(block, hit.index)))
      block = hit.index
      fence = marker
    } else if (marker.startsWith(fence) && !hit[2].trim()) {
      result.push(text.slice(block, hit.index + hit[0].length))
      block = hit.index + hit[0].length
      fence = ''
    }
  }
  result.push(fence ? text.slice(block) : mathInProse(text.slice(block)))
  return result.join('')
}
export const Rich = memo(function Rich({ text, chatId, quote, streaming }: any) {
  const actions = useMemo(() => ({ quote, streaming }), [quote, streaming])
  const components = useMemo(
    () => ({
      a: ({ href, children }: any) =>
        local(href) ? (
          <Attachment chatId={chatId} file={href} label={children} />
        ) : (
          <a
            href={href}
            onClick={(e) => {
              e.preventDefault()
              run('open', { url: href })
            }}
          >
            {children}
          </a>
        ),
      img: ({ src, alt }: any) =>
        local(src) ? (
          <Attachment chatId={chatId} file={src} inline />
        ) : (
          <button className="j-btn" onClick={() => run('open', { url: src })}>
            {alt || 'Image'} ↗
          </button>
        ),
      pre: Code,
      table: MarkdownTable,
    }),
    [chatId],
  )
  const normalized = normalizeMath(text)
  return (
    <div className="j-md">
      <CodeActions.Provider value={actions}>
        <Markdown
          remarkPlugins={plugins}
          rehypePlugins={rehype}
          components={components}
          urlTransform={urlTransform}
          skipHtml
        >
          {normalized}
        </Markdown>
      </CodeActions.Provider>
    </div>
  )
})
