import assert from 'node:assert/strict'
import { test } from 'node:test'
import { spawnSync } from 'node:child_process'
import { chmodSync, copyFileSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = fileURLToPath(new URL('..', import.meta.url))

test('SSH package limits files and credentials, checks arguments and never places the token in argv', t => {
  const work = mkdtempSync(join(root, '.ssh-test-'))
  t.after(() => rmSync(work, { recursive: true, force: true }))
  const server = join(root, 'server')
  for (const file of readdirSync(server)) {
    if (file.endsWith('.mjs') || file.endsWith('.sh') || file.endsWith('.service') ||
      ['.dockerignore', 'Dockerfile', 'Caddyfile', 'docker-compose.yml'].includes(file)) {
      copyFileSync(join(server, file), join(work, file))
    }
  }
  const secrets = join(work, 'secrets')
  mkdirSync(secrets)
  writeFileSync(join(secrets, 'AuthKey.p8'), 'KEY-CANARY')
  writeFileSync(join(work, '.env'), 'APNS_MODE=queue\nUNRELATED=EXCLUDED\n')
  writeFileSync(join(work, 'unrelated.pem'), 'DO-NOT-SEND')
  // This executable consumes the SSH pipeline locally. It cannot connect to a VPS.
  writeFileSync(join(work, 'ssh'), [
    '#!/bin/sh', 'set -eu', 'printf "%s\\n" "$@" > "$TESTDIR/arguments"',
    'mkdir -p "$TESTDIR/captured"', 'tar -xzf - -C "$TESTDIR/captured"',
  ].join('\n'))
  chmodSync(join(work, 'ssh'), 0o700)
  const run = (...args) => spawnSync('/bin/bash', ['./deploy-ssh.sh', ...args], {
    cwd: work, env: { PATH: work + ':/usr/bin:/bin', TMPDIR: work, TESTDIR: work,
      RELAY_ACCESS_TOKEN: 'ACCESS-TOKEN-CANARY', SSH_PORT: '2222' }, encoding: 'utf8',
  })
  for (const invalid of ['-oProxyCommand=whoami', 'user@host;echo', 'name with spaces', 'bad\nhost']) {
    assert.equal(run(invalid).status, 64)
  }
  assert.equal(run('user@host', 'invalid/domain').status, 64)
  const result = run('user@host', 'relay.example.com')
  assert.equal(result.status, 0, result.stderr)
  const args = readFileSync(join(work, 'arguments'), 'utf8')
  assert.ok(args.includes('2222') && args.includes('user@host'))
  assert.ok(![args, result.stdout, result.stderr].some(value => value.includes('ACCESS-TOKEN-CANARY')))
  const staged = join(work, 'captured')
  const entries = readdirSync(staged)
  assert.ok(entries.includes('server.mjs') && entries.includes('install-linux.sh'))
  assert.ok(!entries.includes('AuthKey.p8') && !entries.includes('unrelated.pem') && !entries.includes('.env'))
  assert.equal(readFileSync(join(staged, 'settings'), 'utf8'), 'APNS_MODE=queue\n')
  assert.equal(readFileSync(join(staged, 'domain'), 'utf8').trim(), 'relay.example.com')
  assert.equal(readFileSync(join(staged, 'access-token'), 'utf8').trim(), 'ACCESS-TOKEN-CANARY')
  assert.equal(run('user@host', '--with-key').status, 0)
  assert.equal(readFileSync(join(staged, 'AuthKey.p8'), 'utf8'), 'KEY-CANARY')
})
