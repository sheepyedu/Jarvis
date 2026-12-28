'use strict'
// Interact through visible controls and real loopback websocket frames. Pairing
// secrets stay in memory, never in the test log or the system clipboard.
const assert = require('node:assert/strict')
const path = require('node:path')
const { once } = require('node:events')
const { randomUUID, createHash } = require('node:crypto')
const jsQR = require('jsqr')
const { WebSocket } = require('ws')
const { client } = require('./phone-probe.cjs')
async function until(fn, ms = 8000) {
  const start = Date.now()
  while (!(await fn())) {
    if (Date.now() - start > ms) throw Error('Expected phone state did not arrive')
    await new Promise((r) => setTimeout(r, 30))
  }
}
async function link(lan, device, connections, resume = false, rejected = false) {
  assert.ok(/^ws:\/\/127\.0\.0\.1:\d+$/.test(lan), 'QA phone gateway must remain on loopback')
  const ws = new WebSocket(lan)
  connections.add(ws)
  const inbox = []
  ws.on('message', (buf) => inbox.push(JSON.parse(buf.toString())))
  ws.once('close', () => connections.delete(ws))
  await once(ws, 'open')
  const pair = device.next(resume)
  ws.send(JSON.stringify(pair.hello))
  if (rejected) {
    await until(() => ws.readyState === WebSocket.CLOSED)
    assert.equal(inbox.length, 0)
    return
  }
  await until(() => inbox.length)
  const channel = pair.agreed(inbox.shift()),
    events = []
  const post = (data) => ws.send(JSON.stringify(channel.seal(data)))
  async function ask(op, body = {}, extra = {}) {
    const id = randomUUID()
    post({ id, op, body, kind: 'req', op_id: randomUUID(), ts: Date.now(), ...extra })
    for (;;) {
      await until(() => inbox.length)
      const v = channel.open(inbox.shift())
      if (v.kind === 'res' && v.id === id) return v.body
      if (v.kind === 'ping') post({ ...v, kind: 'pong' })
      else events.push(v)
    }
  }
  return { ws, ask, events }
}

module.exports = async function phoneSuite(page, check, { root, tag, app }) {
  const section = page.getByTestId('phone-settings')
  const toggle = section.getByRole('switch')
  const qr = section.getByTestId('phone-qr')
  const endpoint = section.getByTestId('phone-endpoint')
  const btn = (scope, pattern) => scope.getByRole('button', { name: pattern })
  const pairButton = btn(section, /^(配对新设备|Pair a new device)$/)
  const dialog = page.locator('dialog[open]').last()
  const rows = section.locator('[data-phone-device]')
  const configs = section.locator('details')
  const byDevice = (d) => section.locator('[data-phone-device="' + d.id + '"]')
  const shot = (name) => page.screenshot({ path: path.join(root, 'screens', tag + '-' + name + '.png') })
  const connections = new Set()
  const fit = async () =>
    assert.ok(
      await section.evaluate(
        (e) => e.scrollWidth <= e.clientWidth + 2 && e.getBoundingClientRect().width >= 340,
      ),
      'phone settings clipped',
    )
  async function change(enable) {
    assert.notEqual(await toggle.isChecked(), enable)
    await toggle.click()
    await until(async () => (await toggle.isChecked()) === enable && (await toggle.isEnabled()))
    if (enable) await pairButton.waitFor()
  }
  async function scan() {
    await qr.waitFor()
    await qr.scrollIntoViewIfNeeded()
    const { pixels, width, height } = await qr.evaluate(async (el) => {
      await el.decode()
      const canvas = document.createElement('canvas')
      canvas.width = el.naturalWidth
      canvas.height = el.naturalHeight
      const ctx = canvas.getContext('2d')
      ctx.drawImage(el, 0, 0)
      const bytes = ctx.getImageData(0, 0, canvas.width, canvas.height).data
      let s = ''
      for (let i = 0; i < bytes.length; i += 32768) s += String.fromCharCode(...bytes.subarray(i, i + 32768))
      return { pixels: btoa(s), width: canvas.width, height: canvas.height }
    })
    const result = jsQR(new Uint8ClampedArray(Buffer.from(pixels, 'base64')), width, height)
    assert.ok(result?.data.startsWith('jarvis://pair?'), 'QR image could not be decoded')
    const uri = result.data,
      url = new URL(uri)
    assert.ok(url.searchParams.get('lan') === (await endpoint.innerText()))
    assert.equal(url.searchParams.has('relay'), false)
    const fingerprint = createHash('sha256')
      .update(Buffer.from(url.searchParams.get('ik'), 'base64url'))
      .digest('hex')
      .slice(0, 24)
      .toUpperCase()
      .match(/../g)
      .join(' ')
    assert.ok(
      (await section.getByTestId('phone-fingerprint').textContent()) === fingerprint,
      'Displayed identity does not match the QR',
    )
    return uri
  }
  async function invite(name) {
    await pairButton.click()
    const uri = await scan()
    const device = client(uri, randomUUID(), name)
    const connection = await link(await endpoint.innerText(), device, connections)
    await qr.waitFor({ state: 'hidden' })
    const row = byDevice(device)
    await row.waitFor()
    await row.scrollIntoViewIfNeeded()
    assert.equal(await row.locator('select').inputValue(), 'read')
    return { device, connection, row }
  }
  async function setLevel(row, value, confirm = true) {
    const select = row.locator('select')
    const before = await select.inputValue()
    await select.selectOption(value)
    if (value !== 'read') {
      await page.locator('dialog[open]').nth(1).waitFor()
      await verifyTarget(row)
      if (confirm) await dialog.locator('button.danger').click()
      else await page.keyboard.press('Escape')
      await page.locator('dialog[open]').nth(1).waitFor({ state: 'hidden' })
    }
    await until(
      async () => (await select.inputValue()) === (confirm ? value : before) && (await select.isEnabled()),
    )
  }
  async function verifyTarget(row) {
    const id = await row.getAttribute('data-phone-device')
    const text = await dialog.getByTestId('phone-confirm-device').innerText()
    assert.ok(text.includes(id.slice(0, 8)))
    assert.match(text, /配对时间|Paired/)
    assert.doesNotMatch(text, /Invalid Date/)
  }
  async function remove(row, confirm = true) {
    await row.locator('button.danger').click()
    await page.locator('dialog[open]').nth(1).waitFor()
    await verifyTarget(row)
    if (confirm) {
      await dialog.locator('button.danger').click()
      await row.waitFor({ state: 'hidden' })
    } else {
      await page.keyboard.press('Escape')
      await page.locator('dialog[open]').nth(1).waitFor({ state: 'hidden' })
      assert.ok(await row.isVisible())
    }
  }
  let lan, old, primary, secondary, connection
  try {
    await check('手机 · 初始关闭，独立 QA 资料', async () => {
      assert.match(await page.locator('.j-profile').innerText(), /QA/)
      await page.locator('[data-page=settings]').click()
      await page.locator('[data-settings=phone]').click()
      await section.waitFor()
      await fit()
      assert.ok(!(await toggle.isChecked()))
      assert.equal(await rows.count(), 0)
      assert.equal(await pairButton.count(), 0)
      await shot('default')
    })
    await check('手机 · 启用后仅监听本机回环', async () => {
      await change(true)
      lan = await endpoint.innerText()
      assert.match(lan, /^ws:\/\/127\.0\.0\.1:\d+$/)
      await fit()
    })
    await check('手机 · 从实际配对图像解码一次性二维码', async () => {
      await pairButton.click()
      old = await scan()
      assert.ok(Number(new URL(old).searchParams.get('exp')) > Date.now() / 1000)
      const bounds = await qr.boundingBox()
      assert.ok(bounds.width >= 170 && Math.abs(bounds.height - bounds.width) < 1)
      await fit()
    })
    await check('手机 · 刷新使旧二维码立即失效', async () => {
      const src = await qr.getAttribute('src')
      await btn(section, /^(刷新|Refresh)$/).click()
      await until(async () => (await qr.getAttribute('src')) !== src)
      await link(lan, client(old), connections, false, true)
      old = await scan()
      assert.equal(await rows.count(), 0)
    })
    await check('手机 · 取消配对并拒绝旧邀请', async () => {
      await btn(section, /^(取消配对|Cancel)$/).click()
      await qr.waitFor({ state: 'hidden' })
      await link(lan, client(old), connections, false, true)
      assert.equal(await rows.count(), 0)
    })
    await check('手机 · 关闭服务终止未完成邀请', async () => {
      await pairButton.click()
      old = await scan()
      await change(false)
      await qr.waitFor({ state: 'hidden' })
      await change(true)
      lan = await endpoint.innerText()
      await link(lan, client(old), connections, false, true)
    })
    await check('手机 · 完成加密握手并显示设备名', async () => {
      primary = await invite('iPhone · QA 1')
      connection = primary.connection
      assert.match(await primary.row.innerText(), /iPhone · QA 1/)
      await shot('first')
    })
    await check('手机 · 配对后只读上限且无私密授权', async () => {
      const snapshot = await connection.ask('sync.snapshot')
      assert.equal(snapshot.max_mobile_access, 'readOnly')
      assert.ok(!snapshot.capabilities.includes('private_memory'))
      assert.equal((await connection.ask('memory.list', { include_private: true })).error, 'private_locked')
    })
    await check('手机 · 检查网络保留在线身份、工作权限和原有通道', async () => {
      const help = section.getByTestId('phone-handoff-toggle')
      await help.click()
      await section.getByTestId('phone-handoff').waitFor()
      assert.equal(await section.getByTestId('phone-copy-relay').count(), 0)
      await fit()
      const retry = section.getByTestId('phone-recheck')
      await retry.click()
      await until(() => retry.isEnabled())
      assert.equal(await endpoint.innerText(), lan)
      const snapshot = await connection.ask('sync.snapshot')
      assert.equal(snapshot.devices.length, 1)
      assert.equal(snapshot.max_mobile_access, 'readOnly')
      await help.click()
      await section.getByTestId('phone-handoff').waitFor({ state: 'hidden' })
    })
    await check('手机 · 超权限操作被拒绝', async () => {
      const r = await connection.ask('work.launch', {
        agent: 'codex',
        prompt: 'synthetic',
        access: 'fullAccess',
      })
      assert.equal(r.error, 'invalid_access')
    })
    await check('手机 · 权限提升可取消', async () => {
      await setLevel(primary.row, 'full', false)
      assert.equal((await connection.ask('sync.snapshot')).max_mobile_access, 'readOnly')
    })
    await check('手机 · 确认工作区权限并验证回执', async () => {
      await setLevel(primary.row, 'workspace')
      assert.equal((await connection.ask('sync.snapshot')).max_mobile_access, 'workspaceWrite')
    })
    await check('手机 · 允许工作区实际启动一次，弱网重发去重', async () => {
      const args = {
        agent: 'codex',
        access: 'workspaceWrite',
        memory_scope: 'off',
        prompt: 'Windows mobile QA',
      }
      const key = { op_id: randomUUID() }
      const a = await connection.ask('work.launch', args, key),
        b = await connection.ask('work.launch', args, key)
      assert.ok(a.session_id)
      assert.equal(a.session_id, b.session_id)
      assert.equal(b.deduped, true)
      await until(async () => {
        const data = await connection.ask('work.stream', { session_id: a.session_id })
        return data.lines?.at(-1)?.text.includes('已收到')
      })
    })
    await check('手机 · 临时提升权限后立即降回只读', async () => {
      await setLevel(primary.row, 'full')
      assert.equal((await connection.ask('sync.snapshot')).max_mobile_access, 'fullAccess')
      await setLevel(primary.row, 'read')
      assert.equal((await connection.ask('sync.snapshot')).max_mobile_access, 'readOnly')
    })
    await check('手机 · 离线状态和签名重连', async () => {
      connection.ws.close()
      await primary.row.getByText(/离线|Offline/).waitFor()
      connection = await link(lan, primary.device, connections, true)
      await primary.row.getByText(/局域网|LAN/).waitFor()
      assert.ok((await connection.ask('sync.snapshot')).devices.length === 1)
    })
    await check('手机 · 两台同名设备提升权限和撤销时核对身份', async () => {
      secondary = await invite('iPhone · QA 1')
      assert.notEqual(secondary.device.id, primary.device.id)
      assert.equal(await rows.count(), 2)
      await setLevel(secondary.row, 'workspace')
      assert.equal((await connection.ask('sync.snapshot')).max_mobile_access, 'readOnly')
      assert.equal((await secondary.connection.ask('sync.snapshot')).max_mobile_access, 'workspaceWrite')
      await shot('devices')
    })
    await check('手机 · 设备间待办同步与冲突回执', async () => {
      const r = await connection.ask('todo.create', { text: 'shared demo', priority: false })
      assert.ok(r.todo_id)
      const second = await secondary.connection.ask('sync.snapshot')
      assert.ok(second.todos.some((x) => x.id === r.todo_id))
      await connection.ask('todo.update', { todo_id: r.id, patch: { text: 'revised' } }, { base_rev: r.rev })
      const conflict = await secondary.connection.ask(
        'todo.update',
        { todo_id: r.id, patch: { text: 'outdated' } },
        { base_rev: r.rev },
      )
      assert.equal(conflict.conflict, true)
      assert.deepEqual(conflict.conflicting_fields, ['text'])
    })
    await check('手机 · 取消撤销不影响连接', async () => {
      await remove(secondary.row, false)
      assert.equal((await secondary.connection.ask('sync.snapshot')).devices.length, 1)
    })
    await check('手机 · 撤销一台设备并拒绝旧身份', async () => {
      await remove(secondary.row)
      await until(() => secondary.connection.ws.readyState === WebSocket.CLOSED)
      await link(lan, secondary.device, connections, true, true)
      assert.ok((await connection.ask('sync.snapshot')).devices.length === 1)
    })
    await check('手机 · 停止服务断开剩余连接并保留设备', async () => {
      await change(false)
      await until(() => connection.ws.readyState === WebSocket.CLOSED)
      await primary.row.getByText(/离线|Offline/).waitFor()
      assert.equal(await rows.count(), 1)
    })
    await check('手机 · 再次开启后沿用设备身份', async () => {
      await change(true)
      lan = await endpoint.innerText()
      connection = await link(lan, primary.device, connections, true)
      assert.equal((await connection.ask('sync.snapshot')).max_mobile_access, 'readOnly')
    })
    await check('手机 · 离线语音接口收发与打断回执', async () => {
      const session = await connection.ask('voice.start', {
        engine: 'local',
        sample_rate: 16000,
        codec: 'pcm16',
      })
      assert.equal(session.turn_id, 1)
      const sample = {
        voice_session_id: session.voice_session_id,
        turn_id: 1,
        seq: 1,
        pcm_b64: Buffer.alloc(640).toString('base64'),
      }
      assert.ok((await connection.ask('voice.audio_up', sample)).ok)
      assert.equal((await connection.ask('voice.barge_in', { ...sample, new_turn_id: 2 })).turn_id, 2)
      assert.ok((await connection.ask('voice.audio_up', sample)).dropped)
      assert.ok((await connection.ask('voice.hangup', { voice_session_id: session.voice_session_id })).ok)
    })
    await check('手机 · 无中继时不发送推送', async () => {
      assert.ok(await btn(primary.row, /测试通知|Test notification/).isDisabled())
    })
    await check('手机 · 英文设置和受限尺寸检查', async () => {
      await page.locator('[data-settings=general]').click()
      await page.locator('select[aria-label=Language]').selectOption('en')
      await page.locator('[data-settings=phone]').filter({ hasText: 'Phone' }).click()
      await section.getByText('Connect iPhone', { exact: true }).waitFor()
      await app.evaluate(({ BrowserWindow }) =>
        BrowserWindow.getAllWindows()[0].setBounds({ width: 960, height: 680 }),
      )
      await fit()
      await primary.row.scrollIntoViewIfNeeded()
      await shot('en')
    })
    await check('手机 · 彻底撤销后重新配对新身份', async () => {
      await remove(primary.row)
      await until(() => connection.ws.readyState === WebSocket.CLOSED)
      await link(lan, primary.device, connections, true, true)
      const third = await invite('Repaired QA phone')
      await remove(third.row)
      assert.equal(await rows.count(), 0)
    })
    await check('手机 · 保存设备名和重新连接', async () => {
      await configs.locator('summary').click()
      await configs.locator('form input').first().fill('Windows QA')
      await configs.locator('form button[type=submit]').click()
      await until(
        async () =>
          (await configs.locator('form button[type=submit]').isDisabled()) && (await toggle.isEnabled()),
      )
      await configs.locator('summary').click()
      await pairButton.click()
      const uri = await scan()
      assert.ok(new URL(uri).searchParams.get('name') === 'Windows QA')
      await btn(section, /^Cancel$/).click()
      await qr.waitFor({ state: 'hidden' })
    })
    await check('手机 · 推送中继未返回时停止等待，仍能撤销，未重复投递', async () => {
      const hold = await invite('QA offline relay')
      const server = require('node:http').createServer()
      let wss
      let posts = 0
      server.on('request', (req, res) => {
        if (req.method !== 'POST') {
          res.writeHead(404).end()
          return
        }
        req.resume()
        req.once('end', () => {
          posts++
        })
      })
      try {
        await require('./phone-loopback.cjs').listenPhoneHTTP(server)
        wss = new (require('ws').WebSocketServer)({ server })
        await configs.locator('summary').click()
        await configs.locator('input[type=url]').fill('http://127.0.0.1:' + server.address().port)
        await configs.locator('form button[type=submit]').click()
        const test = btn(hold.row, /^Test notification$/)
        const stopped = btn(hold.row, /^Stop waiting$/)
        await test.click()
        await until(() => posts === 1)
        await stopped.waitFor()
        await fit()
        assert.ok(await hold.row.locator('button.danger').isEnabled())
        await stopped.click()
        await test.waitFor()
        const notice = dialog.locator('.j-notice').filter({ hasText: 'Stopped waiting' })
        await notice.waitFor()
        const box = await notice.boundingBox()
        const heading = await dialog.locator('.j-heading').boundingBox()
        assert.ok(
          box && heading && box.y >= heading.y && box.y + box.height <= heading.y + heading.height + 1,
        )
        assert.ok(await notice.evaluate((el) => el.scrollHeight <= el.clientHeight + 1))
        await shot('notice')
        await section
          .getByText(/QA offline relay/)
          .first()
          .waitFor()
        await test.click()
        await until(() => posts === 2)
        await stopped.waitFor()
        await remove(hold.row)
        assert.equal(posts, 2)
        assert.equal(await rows.count(), 0)
        await configs.locator('input[type=url]').fill('')
        await configs.locator('form button[type=submit]').click()
        await until(
          async () =>
            (await configs.locator('form button[type=submit]').isDisabled()) && (await toggle.isEnabled()),
        )
        await configs.locator('summary').click()
      } finally {
        for (const socket of wss?.clients || []) socket.terminate()
        wss?.close()
        server.closeAllConnections()
        server.close()
      }
    })
    await check('手机 · 完成测试后关闭连接', async () => {
      await change(false)
      await page.keyboard.press('Escape')
      await section.waitFor({ state: 'hidden' })
    })
  } finally {
    for (const ws of connections) ws.terminate()
  }
}
