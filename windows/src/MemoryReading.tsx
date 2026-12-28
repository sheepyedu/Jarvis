import React from 'react'
import Markdown from 'react-markdown'
import remarkGfm from 'remark-gfm'
import remarkMath from 'remark-math'
import rehypeKatex from 'rehype-katex'

// Imported notes are untrusted text. Their images and links must not request a
// preview, load remote data or gain access to a conversation's attachments.
const components = {
  a: ({ children }: any) => <span className="mp-citation">{children}</span>,
  img: ({ alt }: any) => (alt ? <span className="mp-citation">{alt}</span> : null),
}
const plugins = [remarkGfm, remarkMath]
const math: any = [[rehypeKatex, { trust: false, maxSize: 10, maxExpand: 300 }]]

export default React.memo(function MemoryReading({ text }: { text: string }) {
  if (text.length > 32000 || !/[*_#`$[\]|~>]|(^|\n)\s*(?:-|\d+\.)\s/.test(text))
    return <div className="lf-pre">{text}</div>
  return (
    <div className="j-md mp-reading">
      <Markdown skipHtml components={components} remarkPlugins={plugins} rehypePlugins={math}>
        {text}
      </Markdown>
    </div>
  )
})
