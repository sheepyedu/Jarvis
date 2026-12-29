'use strict';
const $ = (id) => document.getElementById(id),
  el = $('text');
const regions = {
  CN: '中国大陆',
  HK: '中国香港',
  MO: '中国澳门',
  TW: '中国台湾',
  US: '美国',
  GB: '英国',
  CA: '加拿大',
  JP: '日本',
  KR: '韩国',
  SG: '新加坡',
  AU: '澳大利亚',
  FR: '法国',
  DE: '德国',
  IN: '印度',
  MY: '马来西亚',
  TH: '泰国',
  VN: '越南',
  IT: '意大利',
  ES: '西班牙',
  NL: '荷兰',
  AE: '阿联酋',
  RU: '俄罗斯',
  NZ: '新西兰',
  BR: '巴西',
  MX: '墨西哥',
  ID: '印尼',
  PH: '菲律宾',
  CH: '瑞士',
};
for (const [iso, name] of Object.entries(regions))
  $('region').add(new Option(name + ' ' + iso, iso));
const labels = { private: '确认隐私', review: '需要复核', no_evidence: '未发现证据' };
const samples = [
  '我的邮箱是 april.k+paper@example.org。\n你在 Steam 搜 SoftPebble 加我，头像是帽子。',
  'SoftPebble',
  '这款键帽的配色叫 SoftPebble，已经停产了。',
];
const auth = location.hash.slice(1) || sessionStorage.getItem('local-session');
if (location.hash) {
  sessionStorage.setItem('local-session', auth);
  history.replaceState(null, '', '/');
}
let info = { revision: 0, steps: 0 },
  last = null,
  mode = 'now',
  chosen = null,
  pending = false,
  closed = false;
async function api(action, values = {}) {
  const r = await fetch('/api', {
    method: 'POST',
    cache: 'no-store',
    credentials: 'omit',
    redirect: 'error',
    headers: { 'Content-Type': 'application/json', 'X-Local-Session': auth || '' },
    body: JSON.stringify({ action, revision: info.revision, ...values }),
  });
  if (r.status === 403) throw Error('请从启动窗口重新打开专用链接。');
  const res = await r.json();
  if (!r.ok) throw Error(res.error || '请求失败。');
  return res;
}
function notify(s, k = '') {
  $('message').textContent = s;
  $('message').className = 'note ' + k;
}
function controls() {
  const count = Array.from(el.value).length,
    valid = count > 0 && count <= 32768;
  $('count').textContent = count.toLocaleString() + ' / 32,768';
  $('count').className = count > 32768 ? 'warn' : '';
  $('steps').textContent = '已学习 ' + info.steps + ' 次';
  $('undo').disabled = pending || !info.undo;
  $('reset').disabled = pending || (!info.active && !info.steps);
  $('save').disabled = pending || !info.active;
  $('detect').disabled = pending || !valid || !el.value.trim();
  $('whole').disabled = pending || !count || count > 512;
  $('positive').disabled = $('negative').disabled =
    pending || !valid || !chosen || chosen[1] - chosen[0] > 512;
  $('copy').disabled = pending || mode === 'base' || !last || !last.current.spans.length;
  for (const key of ['base', 'mask', 'now']) $(key).disabled = pending || !last;
  for (const key of ['region', 'sensitive', 'open', 'clear', 'batch', 'manage', 'exit', 'upload'])
    $(key).disabled = pending;
  for (const b of document.querySelectorAll('[data-sample]')) b.disabled = pending;
  el.readOnly = pending;
}
function state(res) {
  if (res.reviewMemory) $('memoryNotice').hidden = false;
  info = { revision: res.revision, steps: res.steps, undo: res.undo, active: res.active };
}
async function work(fn) {
  if (pending || closed) return;
  pending = true;
  controls();
  try {
    await fn();
  } catch (e) {
    const msg = e instanceof TypeError ? '无法连接本地服务，请检查启动窗口。' : e.message;
    notify(msg, 'warn');
    if ($('settings').open) {
      $('fileMsg').className = 'warn';
      $('fileMsg').textContent = msg;
    }
  } finally {
    pending = false;
    if (!closed) controls();
  }
}
function setSelection(span) {
  chosen = span;
  const size = span ? span[1] - span[0] : 0;
  $('selection').textContent = span
    ? '已选 ' +
      size +
      ' 字　「' +
      Array.from(el.value)
        .slice(span[0], Math.min(span[1], span[0] + 70))
        .join('') +
      (size > 70 ? '…' : '') +
      '」'
    : '选中输入框中的文字，或点击检测结果中的高亮片段。';
  $('instruction').textContent =
    size > 512
      ? '一次最多调整 512 字，请缩小选区。'
      : '反馈只针对选中部分。单独输入一个值时，可直接选中全文。';
  controls();
}
function choose(a, b) {
  const str = Array.from(el.value);
  el.focus({ preventScroll: true });
  el.setSelectionRange(str.slice(0, a).join('').length, str.slice(0, b).join('').length);
  setSelection([a, b]);
}
function readSelection() {
  if (pending || closed || document.activeElement !== el) return;
  const a = el.selectionStart,
    b = el.selectionEnd;
  setSelection(
    b > a
      ? [Array.from(el.value.slice(0, a)).length, Array.from(el.value.slice(0, b)).length]
      : null,
  );
}
for (const evt of ['select', 'mouseup', 'keyup', 'touchend'])
  el.addEventListener(evt, readSelection);
document.addEventListener('selectionchange', readSelection);
function invalidate() {
  last = null;
  setSelection(null);
  $('preview').replaceChildren();
  $('stats').textContent = '仅在本机处理';
  $('blank').hidden = false;
  $('filled').hidden = true;
  notify('反馈只在本次运行中生效。点击参数管理可加密导出。');
  controls();
}
el.addEventListener('input', invalidate);
el.addEventListener('keydown', (e) => {
  if (e.key === 'Enter' && (e.metaKey || e.ctrlKey)) {
    e.preventDefault();
    $('detect').click();
  }
});
function redacted(r) {
  const chars = Array.from(el.value),
    pieces = [];
  let cursor = 0;
  for (const [a, b] of r.spans) {
    pieces.push(chars.slice(cursor, a).join(''), '〔已遮挡〕');
    cursor = b;
  }
  return pieces.join('') + chars.slice(cursor).join('');
}
function show(v = 'now') {
  if (!last) return;
  mode = v;
  for (const k of ['now', 'base', 'mask']) $(k).setAttribute('aria-pressed', String(k === mode));
  const r = mode === 'base' ? last.original : last.current;
  $('blank').hidden = true;
  $('filled').hidden = false;
  $('decision').className = r.decision;
  $('decision').textContent = labels[r.decision];
  $('summary').textContent = r.spans.length + ' 个候选 · ' + r.strong.length + ' 处强命中';
  const p = $('preview');
  p.replaceChildren();
  if (mode === 'mask') {
    p.textContent = redacted(r);
  } else {
    const chars = Array.from(el.value);
    let cursor = 0,
      si = 0;
    for (const [a, b] of r.spans) {
      p.append(chars.slice(cursor, a).join(''));
      cursor = a;
      while (si < r.strong.length && r.strong[si][1] <= a) si++;
      const insert = (i, j, strong) => {
        if (j <= i) return;
        const tag = document.createElement('mark');
        tag.textContent = chars.slice(i, j).join('');
        if (strong) tag.className = 'strong';
        tag.tabIndex = 0;
        tag.title = strong ? '规则确认 · 点击选中' : '待复核 · 点击选中';
        tag.onclick = () => choose(i, j);
        tag.onkeydown = (e) => {
          if (e.key === 'Enter' || e.key === ' ') {
            e.preventDefault();
            choose(i, j);
          }
        };
        p.append(tag);
        cursor = j;
      };
      while (si < r.strong.length && r.strong[si][0] < b) {
        const [u, w] = r.strong[si++];
        insert(cursor, u, false);
        insert(u, w, true);
      }
      insert(cursor, b, false);
    }
    p.append(chars.slice(cursor).join(''));
  }
  $('hint').textContent =
    mode === 'mask' ? '按当前候选遮挡' : mode === 'base' ? '默认阈值 0.10' : '点选高亮可纠正';
  $('stats').textContent =
    last.tokens + ' token · ' + last.windows + ' 窗口 · ' + last.elapsed + ' ms';
  $('copy').disabled = mode === 'base' || !last.current.spans.length;
}
for (const k of ['base', 'mask', 'now']) $(k).onclick = () => show(k);
function replace(t) {
  el.value = t;
  invalidate();
}
$('clear').onclick = () => {
  replace('');
  el.focus();
};
$('open').onclick = () => $('file').click();
$('file').onchange = () =>
  work(async () => {
    const f = $('file').files[0];
    $('file').value = '';
    if (!f) return;
    if (f.size > 150000) throw Error('文件过大，请分段检测。');
    let str;
    try {
      str = new TextDecoder('utf-8', { fatal: true }).decode(await f.arrayBuffer());
    } catch {
      throw Error('请选择 UTF-8 纯文本文件。');
    }
    if (str.includes('\0') || Array.from(str).length > 32768)
      throw Error('请使用不超过 32,768 字的纯文本。');
    replace(str);
  });
async function detect(learning = null) {
  const req = { text: el.value, region: $('region').value, sensitive: $('sensitive').checked };
  if (learning !== null) {
    if (!chosen) throw Error('请先选中一个片段。');
    Object.assign(req, { start: chosen[0], end: chosen[1], positive: learning });
  }
  notify(learning === null ? '正在本机检测…' : '正在本机调整两个输出层…');
  const result = await api(learning === null ? 'detect' : 'learn', req);
  state(result);
  last = result;
  show();
  if (result.feedback) {
    const s = result.feedback,
      fmt = (x) => (x * 100).toFixed(1) + '%';
    const suffix = learning ? '　只有强规则命中才确认隐私。' : '　强规则及字段规则仍可能保留候选。';
    notify(
      (s.changed ? '已更新。' : '本次无需更新。') +
        '选区模型平均分 ' +
        fmt(s.before) +
        ' → ' +
        fmt(s.after) +
        '（' +
        s.tokens +
        ' token）。' +
        suffix,
      'ok',
    );
  } else
    notify(
      result.current.decision === 'no_evidence'
        ? '未发现证据。若有漏标，可在左侧选中隐私值并点击“是隐私”。'
        : '已完成。可点击高亮或直接选择原文中的值，纠正模型。',
    );
}
$('detect').onclick = () => work(() => detect());
$('whole').onclick = () => choose(0, Array.from(el.value).length);
$('positive').onclick = () => work(() => detect(true));
$('negative').onclick = () => work(() => detect(false));
for (const b of document.querySelectorAll('[data-sample]'))
  b.onclick = () =>
    work(async () => {
      const j = Number(b.dataset.sample);
      replace(samples[j]);
      await detect();
      if (j > 0) {
        const start = Array.from(el.value.split('SoftPebble')[0]).length;
        choose(start, start + 10);
        notify(
          j === 1
            ? '试试点击“是隐私”，再看原版与当前的差异。'
            : '选中了键帽配色。可点击“不是隐私”，再看当前候选。',
        );
      }
    });
for (const id of ['region', 'sensitive'])
  $(id).onchange = () => {
    if (last) work(() => detect());
  };
$('copy').onclick = () =>
  work(async () => {
    if (!last || !last.current.spans.length || mode === 'base') return;
    await navigator.clipboard.writeText(redacted(last.current));
    notify('已复制当前遮挡预览，请检查是否仍有漏标。', 'ok');
  });
async function afterUpdate(response, tip) {
  state(response);
  if (el.value.trim() && Array.from(el.value).length <= 32768) await detect();
  notify(tip, 'ok');
}
$('undo').onclick = () => work(async () => afterUpdate(await api('undo'), '已撤销上一次反馈。'));
$('reset').onclick = () => {
  if (confirm('清除当前进程中的全部调整并恢复原模型？已导出的文件不受影响。'))
    work(async () => afterUpdate(await api('reset'), '已恢复原始输出层。'));
};
$('manage').onclick = () => {
  $('fileMsg').textContent = '';
  $('settings').showModal();
};
$('settings').addEventListener('close', () => {
  $('pass').value = '';
  $('profile').value = '';
});
$('about').onclick = () => $('guide').showModal();
for (const b of document.querySelectorAll('[data-close]'))
  b.onclick = () => b.closest('dialog').close();
const magic = new TextEncoder().encode('PLOCAL01');
async function derive(salt) {
  if (!crypto.subtle) throw Error('请使用支持 Web Crypto 的本机浏览器。');
  const pw = $('pass').value;
  if (Array.from(pw).length < 10) throw Error('请输入至少 10 个字符的文件口令。');
  const key = await crypto.subtle.importKey('raw', new TextEncoder().encode(pw), 'PBKDF2', false, [
    'deriveKey',
  ]);
  return crypto.subtle.deriveKey(
    { name: 'PBKDF2', salt, iterations: 600000, hash: 'SHA-256' },
    key,
    { name: 'AES-GCM', length: 256 },
    false,
    ['encrypt', 'decrypt'],
  );
}
$('save').onclick = () =>
  work(async () => {
    const salt = crypto.getRandomValues(new Uint8Array(16)),
      iv = crypto.getRandomValues(new Uint8Array(12));
    const key = await derive(salt);
    const profile = await api('export');
    const sealed = await crypto.subtle.encrypt(
      { name: 'AES-GCM', iv, additionalData: magic },
      key,
      new TextEncoder().encode(JSON.stringify(profile)),
    );
    const a = document.createElement('a');
    a.href = URL.createObjectURL(
      new Blob([magic, salt, iv, sealed], { type: 'application/octet-stream' }),
    );
    a.download = 'privacy-local.plocal';
    a.click();
    setTimeout(() => URL.revokeObjectURL(a.href), 1500);
    $('settings').close();
    notify('已请求浏览器下载加密参数文件。请在本机妥善保存文件和口令。', 'ok');
  });
$('upload').onclick = () => $('profile').click();
$('profile').onchange = () =>
  work(async () => {
    const f = $('profile').files[0];
    $('profile').value = '';
    if (!f) return;
    if (f.size > 60000 || f.size < 52) throw Error('请选择本工具导出的参数文件。');
    const bytes = new Uint8Array(await f.arrayBuffer());
    if (!magic.every((v, i) => v === bytes[i])) throw Error('文件格式不匹配。');
    const key = await derive(bytes.slice(8, 24));
    let data;
    try {
      const plain = await crypto.subtle.decrypt(
        { name: 'AES-GCM', iv: bytes.slice(24, 36), additionalData: magic },
        key,
        bytes.slice(36),
      );
      data = JSON.parse(new TextDecoder().decode(plain));
    } catch {
      throw Error('口令不正确或文件已损坏。');
    }
    if (info.active && !confirm('替换当前参数并清空撤销记录？')) return;
    const response = await api('import', { profile: data });
    $('settings').close();
    await afterUpdate(response, '已导入先前保存的调整。');
  });
$('exit').onclick = () =>
  work(async () => {
    if (!confirm('停止本地服务？尚未导出的调整将丢弃。')) return;
    await api('exit');
    closed = true;
    el.value = '';
    last = null;
    chosen = null;
    sessionStorage.removeItem('local-session');
    document.querySelector('main').replaceChildren();
    $('online').textContent = '已退出';
    $('manage').hidden = $('batch').hidden = true;
    $('exit').hidden = true;
    const h = document.createElement('h1');
    h.textContent = '本地服务已停止，可以关闭这个页面。';
    document.querySelector('main').append(h);
  });
window.addEventListener('pagehide', () => {
  el.value = '';
  $('pass').value = '';
  last = null;
  chosen = null;
  $('preview').replaceChildren();
  $('selection').textContent = '';
});
work(async () => {
  state(await api('info'));
  $('online').textContent = '仅限本机';
  invalidate();
});
