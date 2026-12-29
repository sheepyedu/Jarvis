'use strict';
(() => {
  const box = $('bench');
  let stop = false;
  const demo = [
    { text: samples[1], private: 1, spans: [[0, 10]] },
    { text: samples[2], private: 0, spans: [] },
    { text: 'QQ号：102039485', group: 'example', private: 1, spans: [[4, 13]] },
    { text: '102039485', group: 'example', private: 1, spans: [[0, 9]] },
    { text: 'My report is ready.', private: 0, spans: [] },
    { text: '🎨 april.k+paper@example.org', private: 1, spans: [[2, 27]] },
  ];
  function parse(source, jsonl) {
    const cases = [];
    let count = 0;
    if (source.includes('\0')) throw Error('请选择纯文本文件。');
    for (const [i, line] of source.split(/\r\n?|\n/).entries()) {
      if (!line.trim()) continue;
      const problem = () => {
        throw Error('第 ' + (i + 1) + ' 行的文本或标注格式有误，请检查内容、长度和位置。');
      };
      let row;
      try {
        row = jsonl ? JSON.parse(line) : { text: line };
      } catch {
        problem();
      }
      if (!row || typeof row.text !== 'string' || !row.text.trim()) problem();
      const size = Array.from(row.text).length;
      if (size > 32768 || row.text.includes('\r') || row.text.includes('\0')) problem();
      if (
        row.group !== undefined &&
        (typeof row.group !== 'string' || !row.group.trim() || row.group.length > 128)
      )
        problem();
      if (row.private !== undefined && ![0, 1, false, true].includes(row.private)) problem();
      if (
        row.spans !== undefined &&
        (!Array.isArray(row.spans) ||
          row.spans.some(
            (p) =>
              !Array.isArray(p) ||
              p.length !== 2 ||
              !p.every(Number.isInteger) ||
              p[0] < 0 ||
              p[0] >= p[1] ||
              p[1] > size,
          ))
      )
        problem();
      count += size;
      if (count > 500000 || cases.length >= 1000)
        throw Error('请分批评测。每次最多 1,000 条、50 万字。');
      cases.push({
        line: i + 1,
        text: row.text,
        group: row.group,
        size,
        spans: row.spans,
        label: row.private,
      });
    }
    if (!cases.length) throw Error('文件中没有可评测的行。');
    return cases;
  }
  function blank() {
    return {
      private: 0,
      review: 0,
      no_evidence: 0,
      good: 0,
      confirmed: 0,
      gold: 0,
      found: 0,
      extra: 0,
      missedLines: 0,
    };
  }
  function measure(agg, row, r) {
    agg[r.decision]++;
    let falseAlarm = false,
      lost = 0;
    if (row.label !== undefined && r.decision === 'private') {
      agg.confirmed++;
      if (row.label) agg.good++;
      else falseAlarm = true;
    }
    if (row.spans !== undefined) {
      const mask = new Uint8Array(row.size);
      for (const [a, b] of row.spans) mask.fill(1, a, b);
      const total = mask.reduce((a, b) => a + b, 0);
      let found = 0;
      for (const [a, b] of r.spans)
        for (let i = a; i < b; i++) {
          found += mask[i];
          agg.extra += 1 - mask[i];
        }
      lost = total - found;
      agg.gold += total;
      agg.found += found;
      if (lost) agg.missedLines++;
    }
    return { lost, falseAlarm };
  }
  function matrix(target, head, body) {
    const table = document.createElement('table');
    const add = (items, header) => {
      const tr = table.insertRow();
      for (const val of items) {
        const td = document.createElement(header ? 'th' : 'td');
        if (val instanceof Node) td.append(val);
        else td.textContent = val;
        tr.append(td);
      }
    };
    add(head, true);
    for (const row of body) add(row, false);
    $(target).replaceChildren(table);
  }
  function status(msg, warn = false) {
    $('benchStatus').textContent = msg;
    $('benchStatus').className = warn ? 'warn' : '';
  }
  function clear() {
    stop = true;
    resetReview();
    $('benchFile').value = '';
    $('caseList').replaceChildren();
    $('metrics').replaceChildren();
    $('benchResult').hidden = true;
    status('');
  }
  // Row marks are local to this dialog. Exact clip hints are a separate opt-in.
  let reviewRows = [],
    selected = null;
  const markHistory = [];
  const marks = { private: '是隐私', ordinary: '不是隐私', defer: '暂缓' };
  const pendingReview = (row) => row.mark === 'defer' || (!row.mark && row.decision === 'review');

  let batch = null,
    expiry = null,
    saving = false;
  const memoryEnabled = () => !$('memoryNotice').hidden;
  const clipChoice = $('clipChoice');
  const clipButtons = ['clipPrivate', 'clipOrdinary', 'clipForget', 'clipSave', 'clipChoice'];
  function describe(hint) {
    if (!hint.label) return '尚未标注片段';
    return (hint.scope === 'saved' ? '长期' : '本批') + ' · ' + marks[hint.label];
  }
  function showHint() {
    const hint = selected?.hints[clipChoice.selectedIndex];
    $('clipPanel').hidden = !hint;
    $('clipSave').checked = false;
    $('clipHint').className = '';
    $('clipHint').textContent = '';
    if (!hint) return;
    const n = reviewRows.filter((r) => r.hints.some((x) => x.token === hint.token)).length;
    $('clipHint').textContent = describe(hint) + ' · 本批共 ' + n + ' 行包含这个片段';
    for (const id of clipButtons) $(id).disabled = saving;
    $('clipForget').hidden = !hint.label;
    if (hint.scope === 'saved') {
      $('clipSave').checked = true;
      $('clipSave').disabled = true;
    }
  }
  clipChoice.onchange = showHint;
  function retireHints(message) {
    for (const row of reviewRows) row.hints = [];
    endMemory();
    selectRow(selected);
    renderRows();
    status(message, true);
  }
  function scheduleExpiry() {
    clearTimeout(expiry);
    expiry = setTimeout(
      () => {
        if (batch) retireHints('片段记忆已超时。重新评测可加载长期标注。');
      },
      15 * 60 * 1000,
    );
  }
  async function markClip(label) {
    const hint = selected?.hints[clipChoice.selectedIndex];
    if (!hint || !batch || saving) return;
    const scope = label === 'forget' ? hint.scope : $('clipSave').checked ? 'saved' : 'session';
    if (scope === 'saved') {
      const prompt =
        label === 'forget'
          ? '从本机加密名单中移除这个片段的标注？'
          : '长期记住该片段为「' + marks[label] + '」？本机将加密保存匹配标识和标注。';
      if (!confirm(prompt)) return;
    }
    const clip = Array.from(selected.text)
      .slice(...hint.span)
      .join('');
    const owner = batch;
    saving = true;
    showHint();
    let failure;
    try {
      const change = await api('review-mark', { batch, token: hint.token, clip, label, scope });
      if (owner !== batch) return;
      for (const row of reviewRows)
        for (const item of row.hints) if (item.token === change.token) Object.assign(item, change);
      scheduleExpiry();
      renderRows();
    } catch (err) {
      failure = err instanceof TypeError ? '无法确认保存状态，请重新评测。' : err.message;
    } finally {
      saving = false;
      showHint();
      if (failure && owner === batch) retireHints(failure);
    }
  }
  $('clipPrivate').onclick = () => markClip('private');
  $('clipOrdinary').onclick = () => markClip('ordinary');
  $('clipForget').onclick = () => markClip('forget');
  function endMemory() {
    clearTimeout(expiry);
    if (batch) api('review-close', { batch }).catch(() => {});
    batch = null;
  }
  function selectRow(row) {
    selected = row;
    $('reviewDetail').hidden = !row;
    $('reviewText').replaceChildren();
    $('radius').value = '0';
    clipChoice.replaceChildren();
    if (row?.hints.length) {
      const chars = Array.from(row.text);
      for (const hint of row.hints) clipChoice.add(new Option(chars.slice(...hint.span).join('')));
    }
    showHint();
    if (!row) return;
    $('radius').disabled = !row.group;
    $('reviewTitle').textContent = '第 ' + row.line + ' 行 · ' + (marks[row.mark] || row.after);
    renderContext();
    if (row.hints.length) $('reviewDetail').scrollIntoView({ block: 'nearest' });
  }
  function renderContext() {
    const row = selected;
    if (!row) return;
    // Explicit group boundaries prevent showing unrelated lines from a TXT file.
    const group = row.group ? reviewRows.filter((x) => x.group === row.group) : [row];
    const pos = group.indexOf(row),
      radius = Number($('radius').value);
    const box = $('reviewText');
    box.replaceChildren();
    for (const x of group.slice(Math.max(0, pos - radius), pos + radius + 1)) {
      const p = document.createElement('p');
      if (x === row) p.className = 'selected';
      const text =
        x === row
          ? x.text
          : Array.from(x.text).slice(0, 1000).join('') +
            (Array.from(x.text).length > 1000 ? '…' : '');
      p.textContent = text.replace(
        /[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]/g,
        '�',
      );
      box.append(p);
    }
  }
  function resetReview() {
    endMemory();
    reviewRows = [];
    markHistory.length = 0;
    $('reviewFilter').value = 'all';
    $('reviewStats').textContent = $('reviewTitle').textContent = '';
    selectRow(null);
  }
  function renderRows() {
    const filter = $('reviewFilter').value;
    const visible = reviewRows.filter(
      (x) => filter === 'all' || (filter === 'pending' ? pendingReview(x) : !!x.mark),
    );
    const count = (mark) => reviewRows.filter((x) => x.mark === mark).length;
    $('reviewStats').textContent =
      '待复核 ' +
      reviewRows.filter(pendingReview).length +
      '（含暂缓 ' +
      count('defer') +
      '） · 隐私 ' +
      count('private') +
      ' · 非隐私 ' +
      count('ordinary');
    $('undoMark').disabled = !markHistory.length;
    const body = visible
      .sort((a, b) => b.rank - a.rank || a.line - b.line)
      .map((x) => {
        const a = document.createElement('button');
        a.className = 'link';
        a.textContent = '第 ' + x.line + ' 行';
        a.onclick = () => selectRow(x);
        const hints = x.hints.filter((h) => h.label).map(describe);
        const note = hints.length ? [...new Set(hints)].join('、') : '';
        const detail = [x.note === '—' ? '' : x.note, note].filter(Boolean).join(' · ');
        return [a, x.before, x.after, detail || '—', marks[x.mark] || '—'];
      });
    matrix('caseList', ['查看', '原版', '当前', '当前表现', '人工标注'], body);
  }
  $('reviewFilter').onchange = () => {
    selectRow(null);
    renderRows();
  };
  $('radius').onchange = renderContext;
  for (const button of document.querySelectorAll('[data-mark]'))
    button.onclick = () => {
      if (!selected || selected.mark === button.dataset.mark) return;
      markHistory.push([selected, selected.mark]);
      selected.mark = button.dataset.mark;
      selectRow(null);
      renderRows();
    };
  $('undoMark').onclick = () => {
    if (!markHistory.length) return;
    const [row, previous] = markHistory.pop();
    row.mark = previous;
    selectRow(null);
    renderRows();
  };
  $('loadLine').onclick = () => {
    if (!selected || pending || !confirm('载入当前行将替换单条输入并清空本批结果与标注。继续？'))
      return;
    const text = selected.text;
    box.close();
    replace(text);
    work(() => detect());
  };
  function report(totals, results) {
    const ratio = (n, d) => (d ? ((100 * n) / d).toFixed(1) + '% (' + n + '/' + d + ')' : '—');
    const items = [
      ['确认 / 复核 / 未发现', (a) => [a.private, a.review, a.no_evidence].join(' / ')],
      ['定位召回', (a) => ratio(a.found, a.gold)],
      ['确认精确率', (a) => ratio(a.good, a.confirmed)],
      ['漏标行数', (a) => (results.some((x) => x.marked) ? a.missedLines : '—')],
      ['多标字符', (a) => (results.some((x) => x.marked) ? a.extra : '—')],
    ];
    matrix(
      'metrics',
      ['指标', '原版', '当前' + ($('sensitive').checked ? ' · 高召回' : '')],
      items.map(([n, fn]) => [n, ...totals.map(fn)]),
    );
    reviewRows = results;
    renderRows();
    $('benchResult').hidden = false;
    status(
      '已评测 ' +
        results.length +
        ' 条，' +
        results.filter((x) => x.changed).length +
        ' 条的判定或范围有变化。',
    );
  }
  function run(file) {
    work(async () => {
      clear();
      stop = false;
      $('benchExample').disabled = $('benchOpen').disabled = true;
      $('stopBatch').hidden = false;
      try {
        let rows;
        if (file) {
          if (file.size > 4000000) throw Error('请拆成小于 4 MB 的文件后再试。');
          let src;
          try {
            src = new TextDecoder('utf-8', { fatal: true }).decode(await file.arrayBuffer());
          } catch {
            throw Error('请使用 UTF-8 文件。');
          }
          rows = parse(src, /\.jsonl$/i.test(file.name));
        } else rows = parse(demo.map((x) => JSON.stringify(x)).join('\n'), true);
        const totals = [blank(), blank()],
          results = [];
        const region = $('region').value,
          sensitive = $('sensitive').checked;
        let memoryError = '';
        if (memoryEnabled()) {
          batch = (await api('review-open')).batch;
          if (!box.open || stop) return;
        }
        for (const row of rows) {
          if (stop) break;
          status('已评测 ' + results.length + ' / ' + rows.length + ' 条…');
          const response = await api('detect', {
            text: row.text,
            region,
            sensitive,
            ...(batch && !memoryError ? { batch } : {}),
          });
          const { original: b, current: c, revision } = response;
          if (response.memoryError) memoryError = response.memoryError;
          if (revision !== info.revision) throw Error('模型参数发生变化，请刷新后重新评测。');
          measure(totals[0], row, b);
          const { lost, falseAlarm } = measure(totals[1], row, c);
          const changed =
            b.decision !== c.decision || JSON.stringify(b.spans) !== JSON.stringify(c.spans);
          const note =
            [lost ? '漏 ' + lost + ' 字' : '', falseAlarm ? '误确认' : '', changed ? '有变化' : '']
              .filter(Boolean)
              .join(' · ') || '—';
          results.push({
            line: row.line,
            text: row.text,
            group: row.group,
            decision: c.decision,
            hints: response.hints || [],
            before: labels[b.decision],
            after: labels[c.decision],
            marked: row.spans !== undefined,
            changed,
            note,
            rank: 4 * Number(lost > 0) + 2 * Number(falseAlarm) + Number(changed),
          });
        }
        if (stop) {
          if (box.open) status('已停止，本次结果已清除。');
          return;
        }
        if (memoryError) {
          for (const row of results) row.hints = [];
          endMemory();
        }
        report(totals, results);
        if (batch) scheduleExpiry();
        if (memoryError) status(memoryError, true);
      } catch (e) {
        if (box.open) status(e instanceof TypeError ? '无法连接本机检测服务。' : e.message, true);
      } finally {
        if ($('benchResult').hidden) endMemory();
        $('benchExample').disabled = $('benchOpen').disabled = false;
        $('stopBatch').hidden = true;
      }
    });
  }
  $('batch').onclick = () => box.showModal();
  $('benchOpen').onclick = () => $('benchFile').click();
  $('benchFile').onchange = () => {
    const f = $('benchFile').files[0];
    if (f) run(f);
  };
  $('benchExample').onclick = () => run(null);
  $('stopBatch').onclick = () => {
    stop = true;
  };
  box.addEventListener('close', clear);
  window.addEventListener('pagehide', clear);
})();
