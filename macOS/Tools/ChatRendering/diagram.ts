// This script runs only in the app's isolated WKContentWorld.
// The WebView receives diagram data through callAsyncJavaScript arguments.
import * as pele from 'pele'
import purify from 'dompurify'
import {createMermaidRendererStore, readableMermaidLabels} from './orca/document-preview/mermaid-diagram'

const renderer = createMermaidRendererStore(
  async () => ({pele, purify}), async () => globalThis.katex
)

export async function draw(source: string) {
  await renderer.load(source)
  const render=renderer.read(source)
  if (!render) throw new Error('Diagram unavailable')
  const result=render(source,'jv-')
  const container=document.createElement('div')
  container.innerHTML=result.svg
  const svg=container.querySelector('svg')
  if (!svg) throw new Error('Diagram unavailable')
  // Keep external references, links and embedded controls out of a local preview.
  svg.querySelectorAll('a,script,iframe,object,embed,video,audio,image,style').forEach(e=>{
    if(e.tagName.toLowerCase()==='a') e.replaceWith(...e.childNodes)
    else e.remove()
  })
  for (const el of svg.querySelectorAll('*')) {
    for (const attr of Array.from(el.attributes)) {
      if ((attr.name.endsWith('href') && !attr.value.startsWith('#')) || attr.name.startsWith('on')) el.removeAttribute(attr.name)
    }
  }
  document.body.replaceChildren(svg)
  readableMermaidLabels(svg)
  return true
}
