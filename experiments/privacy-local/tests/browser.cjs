// Optional end-to-end check. Use a fresh, headless Chromium context and invented inputs.
const assert = require('node:assert/strict');
const { spawn } = require('node:child_process');
const { createInterface } = require('node:readline');
const { chromium } = require('playwright-core');

async function checkMemory(page) {
  const run = async () => {
    await page.locator('#benchFile').setInputFiles({
      name: 'synthetic.txt',
      mimeType: 'text/plain',
      buffer: Buffer.from('102039485\nQQ号：102039485\n我们 102039485'),
    });
    await page.locator('#caseList button').nth(2).waitFor();
  };
  const choose = (n) => page.getByText('第 ' + n + ' 行', { exact: true }).click();
  const hint = (text) => page.locator('#clipHint').filter({ hasText: text }).waitFor();
  await page.locator('#memoryNotice').waitFor();
  await run();
  await choose(1);
  await hint('共 2 行');
  await page.click('#clipPrivate');
  await hint('本批 · 是隐私');
  await choose(3);
  await hint('本批 · 是隐私');
  await choose(2);
  assert.equal(await page.locator('#clipPanel').isVisible(), false);
  await page.click('#bench [data-close]');
  await page.click('#batch');
  await run();
  await choose(3);
  await hint('尚未标注');
  await page.check('#clipSave');
  page.once('dialog', (dialog) => dialog.dismiss());
  await page.click('#clipOrdinary');
  await hint('尚未标注');
  page.once('dialog', (dialog) => dialog.accept());
  await page.click('#clipOrdinary');
  await hint('长期 · 不是隐私');
  await page.click('#bench [data-close]');
  await page.click('#batch');
  await run();
  await choose(1);
  await hint('长期 · 不是隐私');
  assert.match(await page.textContent('#reviewStats'), /待复核 2/);
  if (process.env.MEMORY_PREVIEW)
    await page.locator('#reviewDetail').screenshot({ path: process.env.MEMORY_PREVIEW });
  page.once('dialog', (dialog) => dialog.accept());
  await page.click('#clipForget');
  await hint('尚未标注');
  await choose(3);
  await hint('尚未标注');
}

async function check() {
  const memory = process.argv.includes('--memory');
  const browser = await chromium.launch();
  const args = memory
    ? ['-B', '-m', 'tests.memory_fixture', '--no-browser', '--review-memory']
    : ['-B', '-m', 'privacy_local', '--no-browser'];
  const server = spawn(process.env.PYTHON || 'python', args, {
    stdio: ['ignore', 'pipe', 'inherit'],
  });
  try {
    const lines = createInterface({ input: server.stdout });
    let url;
    for await (const line of lines) {
      if (line.startsWith('http://127.0.0.1:')) {
        url = new URL(line);
        break;
      }
    }
    assert.ok(url, 'Local server did not start');
    const page = await browser.newPage();
    const actions = [];
    const errors = [];
    page.setDefaultTimeout(8000);
    page.on('pageerror', (err) => errors.push(err.name));
    await page.route('**/*', (route) => {
      const req = route.request();
      if (new URL(req.url()).origin !== url.origin) {
        errors.push('External request');
        return route.abort();
      }
      if (req.method() === 'POST') actions.push(req.postDataJSON().action);
      return route.continue();
    });
    await page.goto(url.href);
    await page.click('#batch');
    await page.click('#benchExample');
    await page.waitForSelector('#benchResult');
    assert.equal(await page.locator('#caseList button').count(), 6);
    await page.selectOption('#reviewFilter', 'pending');
    await page.getByText('第 4 行', { exact: true }).click();
    assert.equal(await page.textContent('#reviewText'), '102039485');
    await page.selectOption('#radius', '5');
    assert.equal(await page.locator('#reviewText p').count(), 2);
    assert.match(await page.textContent('#reviewText'), /QQ号/);
    await page.click('[data-mark=defer]');
    await page.getByText('第 4 行', { exact: true }).click();
    assert.equal(await page.inputValue('#radius'), '0');
    await page.click('[data-mark=private]');
    assert.equal(await page.getByText('第 4 行', { exact: true }).count(), 0);
    await page.click('#undoMark');
    assert.match(await page.textContent('#reviewStats'), /暂缓 1/);
    if (memory) {
      await checkMemory(page);
      assert.equal(actions.includes('learn'), false);
    } else {
      assert.deepEqual(actions, ['info', ...Array(6).fill('detect')]);
      assert.equal(await page.locator('#memoryNotice').isVisible(), false);
    }
    await page.click('#bench [data-close]');
    await page.locator('#caseList:empty').waitFor({ state: 'attached' });
    await page.click('[data-sample="1"]');
    await page.click('#positive');
    await page.locator('#steps').filter({ hasText: '已学习 1 次' }).waitFor();
    assert.equal(actions.at(-1), 'learn');
    await page.click('#undo');
    await page.locator('#steps').filter({ hasText: '已学习 0 次' }).waitFor();
    assert.deepEqual(errors, []);
    if (memory) {
      await page.evaluate(() => api('exit'));
      if (server.exitCode === null) await new Promise((resolve) => server.once('exit', resolve));
      assert.equal(server.exitCode, 0);
    }
    console.log('Browser checks passed');
  } finally {
    server.kill();
    await browser.close();
  }
}
check().catch((err) => {
  // Redact the session fragment if navigation fails.
  console.error(String(err).replace(/#[\w-]{43}/g, '#[redacted]'));
  process.exitCode = 1;
});
