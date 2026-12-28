import fs from 'node:fs'
import { execFileSync } from 'node:child_process'
import { Resvg } from '@resvg/resvg-js'
import pngToIco from 'png-to-ico'
const dir = 'public/icons/'
fs.mkdirSync(dir, { recursive: true })
const math = '../macOS/Resources/Math/'
for (const f of fs.readdirSync(math)) if (f !== 'katex.min.js') fs.copyFileSync(math + f, 'public/' + f)
// Adapt the WKWebView drawing target to a scoped SVG.
const draw = fs.readFileSync(math + 'diagram.js', 'utf8')
const old = 'return document.body.replaceChildren(n),Tx(n),!0'
if (draw.split(old).length !== 2) throw Error('Review updated diagram library export')
fs.writeFileSync('public/diagram.js', draw.replace(old, 'return n'))
if (process.platform === 'darwin')
  execFileSync('sips', [
    '-s',
    'format',
    'png',
    '-Z',
    '256',
    '../macOS/Resources/Jarvis.icns',
    '--out',
    dir + 'jarvis.png',
  ])
if (!fs.existsSync(dir + 'jarvis.png')) fs.copyFileSync('assets/jarvis.png', dir + 'jarvis.png')
fs.writeFileSync(dir + 'jarvis.ico', await pngToIco(dir + 'jarvis.png'))
for (const key of ['codex', 'claude', 'antigravity', 'dsh', 'notion', 'apple', 'google']) {
  let n = key === 'dsh' ? 'deepseek' : key
  const root = 'node_modules/@lobehub/icons-static-png/dark/' + n
  fs.copyFileSync(
    fs.existsSync(root + '-color.png') ? root + '-color.png' : root + '.png',
    dir + key + '.png',
  )
}
for (let [key, n, c] of [
  ['browser', 'googlechrome', '2883ef'],
  ['whatsapp', '', '25d366'],
  ['wechat', '', '07c160'],
  ['gmail', '', 'de3a36'],
  ['linear', '', '545fcf'],
  ['github', '', '7957c3'],
  ['calendar', 'googlecalendar', '407ef8'],
  ['x', '', '141417'],
  ['zoom', '', '348fff'],
  ['messages', 'messenger', '30b55a'],
  ['youtube', '', 'eb2424'],
  ['slack', 'slack', '8c448e'],
  ['teams', 'teams', '575ec9'],
  ['vscode', 'visualstudiocode', '2883ef'],
  ['feishu', 'lark', '0989dc'],
  ['orca', 'orca', '606dc5'],
]) {
  const src = 'node_modules/simple-icons/icons/' + (n || key) + '.svg'
  const mark = fs.existsSync(src)
    ? fs.readFileSync(src, 'utf8').match(/<path [^>]+>/)?.[0]
    : '<text x="12" y="19" text-anchor="middle" font-size="20" font-family="Arial" font-weight="bold">' +
      key[0].toUpperCase() +
      '</text>'
  const svg =
    '<svg xmlns="http://www.w3.org/2000/svg" width="96" height="96" viewBox="0 0 36 36"><rect width="36" height="36" rx="10" fill="#' +
    c +
    '"/><g fill="white" transform="translate(6 6)">' +
    mark +
    '</g></svg>'
  fs.writeFileSync(dir + key + '.png', new Resvg(svg).render().asPng())
}
