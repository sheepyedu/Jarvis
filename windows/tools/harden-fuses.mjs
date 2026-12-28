// Zero-dependency Electron Fuse v1 inspection and production hardening tool.
// Official Electron Fuse v1 wire layout:
//   [32-byte ASCII sentinel] [uint8 version=0x01] [uint8 fuseCount] [fuseCount ASCII state bytes]
//   State bytes: '0' (0x30) = disabled, '1' (0x31) = enabled, 'r' (0x72) = removed.
//
// Policy for Jarvis Windows:
//   - Index 0 (RunAsNode): MUST STAY ENABLED ('1') because internal MCP servers and helper scripts
//     (agents-mcp.cjs, agents-isolated.cjs, agents-platform.cjs, agents.cjs, terminal.cjs)
//     spawn Jarvis.exe with ELECTRON_RUN_AS_NODE=1.
//   - Index 2 (EnableNodeOptionsEnvironmentVariable): DISABLED ('0') to block NODE_OPTIONS injection.
//   - Index 3 (EnableNodeCliInspectArguments): DISABLED ('0') to block --inspect / --inspect-brk injection.
//   - Other fuses: preserved unless explicitly opted in (--asar, --only-asar).

import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

export const FUSE_SENTINEL = Buffer.from('dL7pKGdnNz796PbbjQWNKmHXBZaB9tsX', 'ascii')
export const FUSE_WIRE_VERSION = 0x01
export const FUSE_STATE = Object.freeze({
  DISABLED: 0x30, // '0'
  ENABLED: 0x31, // '1'
  REMOVED: 0x72, // 'r'
})
export const FUSE_NAMES = Object.freeze([
  'RunAsNode',
  'EnableCookieEncryption',
  'EnableNodeOptionsEnvironmentVariable',
  'EnableNodeCliInspectArguments',
  'EnableEmbeddedAsarIntegrityValidation',
  'OnlyLoadAppFromAsar',
  'LoadBrowserProcessSpecificV8Snapshot',
  'GrantFileProtocolExtraPrivileges',
])

const VALID_STATE_BYTES = new Set([FUSE_STATE.DISABLED, FUSE_STATE.ENABLED, FUSE_STATE.REMOVED])

function toBuffer(input) {
  if (Buffer.isBuffer(input)) return { buffer: input, filePath: null }
  if (input instanceof Uint8Array) return { buffer: Buffer.from(input.buffer, input.byteOffset, input.byteLength), filePath: null }
  if (typeof input === 'string' && input.length > 0) {
    const filePath = path.resolve(input)
    return { buffer: fs.readFileSync(filePath), filePath }
  }
  throw new TypeError('Expected a Buffer, Uint8Array, or executable file path')
}

export function verifyPeHeader(buffer) {
  if (!Buffer.isBuffer(buffer) || buffer.length < 0x40) {
    throw new Error('Invalid PE binary: file too small for DOS header')
  }
  if (buffer[0] !== 0x4d || buffer[1] !== 0x5a) {
    throw new Error('Invalid PE binary: missing MZ signature')
  }
  const eLfanew = buffer.readUInt32LE(0x3c)
  if (eLfanew < 0x40 || eLfanew + 6 > buffer.length) {
    throw new Error(`Invalid PE binary: e_lfanew out of bounds (${eLfanew})`)
  }
  if (
    buffer[eLfanew] !== 0x50 ||
    buffer[eLfanew + 1] !== 0x45 ||
    buffer[eLfanew + 2] !== 0x00 ||
    buffer[eLfanew + 3] !== 0x00
  ) {
    throw new Error('Invalid PE binary: missing PE\\0\\0 signature')
  }
  const machine = buffer.readUInt16LE(eLfanew + 4)
  return {
    valid: true,
    e_lfanew: eLfanew,
    machine,
    machineHex: '0x' + machine.toString(16).toUpperCase().padStart(4, '0'),
  }
}

function locateFuseBlock(buffer) {
  const first = buffer.indexOf(FUSE_SENTINEL)
  if (first === -1) {
    throw new Error('Electron fuse sentinel not found in binary')
  }
  const second = buffer.indexOf(FUSE_SENTINEL, first + 1)
  if (second !== -1) {
    throw new Error(`Multiple Electron fuse sentinels found (${first}, ${second}); refusing to patch`)
  }
  const versionOffset = first + FUSE_SENTINEL.length
  const countOffset = versionOffset + 1
  const wireOffset = versionOffset + 2
  if (wireOffset > buffer.length) {
    throw new Error('Truncated Electron fuse wire header')
  }
  const wireVersion = buffer[versionOffset]
  if (wireVersion !== FUSE_WIRE_VERSION) {
    throw new Error(`Unsupported Electron fuse wire version: 0x${wireVersion.toString(16).padStart(2, '0')} (expected 0x01)`)
  }
  const fuseCount = buffer[countOffset]
  if (fuseCount < 4) {
    throw new Error(`Unexpected Electron fuse count: ${fuseCount} (minimum 4 required)`)
  }
  if (wireOffset + fuseCount > buffer.length) {
    throw new Error(`Truncated Electron fuse wire block (count=${fuseCount})`)
  }
  for (let i = 0; i < fuseCount; i++) {
    const byte = buffer[wireOffset + i]
    if (!VALID_STATE_BYTES.has(byte)) {
      throw new Error(`Invalid Electron fuse state byte at index ${i}: 0x${byte.toString(16).padStart(2, '0')}`)
    }
  }
  return { sentinelOffset: first, wireVersion, fuseCount, wireOffset }
}

function decodeState(byte) {
  if (byte === FUSE_STATE.ENABLED) return 'enabled'
  if (byte === FUSE_STATE.DISABLED) return 'disabled'
  if (byte === FUSE_STATE.REMOVED) return 'removed'
  throw new Error(`Unknown fuse state byte: 0x${byte.toString(16)}`)
}

function readFusesMap(buffer, block) {
  const fuses = {}
  for (let i = 0; i < block.fuseCount; i++) {
    const name = FUSE_NAMES[i] || `UnknownFuse_${i}`
    const byte = buffer[block.wireOffset + i]
    fuses[name] = {
      index: i,
      raw: String.fromCharCode(byte),
      state: decodeState(byte),
      enabled: byte === FUSE_STATE.ENABLED,
    }
  }
  return fuses
}

export function inspectFuses(target) {
  const { buffer, filePath } = toBuffer(target)
  const pe = verifyPeHeader(buffer)
  const block = locateFuseBlock(buffer)
  const fuses = readFusesMap(buffer, block)
  return {
    ...(filePath ? { filePath } : {}),
    byteLength: buffer.length,
    pe,
    sentinelOffset: block.sentinelOffset,
    wireVersion: block.wireVersion,
    fuseCount: block.fuseCount,
    fuses,
  }
}

export function applyFuses(target, options = {}) {
  const { asar = false, onlyAsar = false } = options
  const { buffer: original, filePath } = toBuffer(target)
  const peBefore = verifyPeHeader(original)
  const block = locateFuseBlock(original)
  const beforeFuses = readFusesMap(original, block)

  if (original[block.wireOffset + 0] !== FUSE_STATE.ENABLED) {
    throw new Error(
      `Refusing to patch: RunAsNode fuse is '${String.fromCharCode(original[block.wireOffset + 0])}' (must remain enabled '1' for Jarvis internal MCP/node workers)`,
    )
  }

  const desired = [
    [2, FUSE_STATE.DISABLED], // EnableNodeOptionsEnvironmentVariable = '0'
    [3, FUSE_STATE.DISABLED], // EnableNodeCliInspectArguments = '0'
  ]
  if (asar) desired.push([4, FUSE_STATE.ENABLED]) // EnableEmbeddedAsarIntegrityValidation = '1'
  if (onlyAsar) desired.push([5, FUSE_STATE.ENABLED]) // OnlyLoadAppFromAsar = '1'

  const patched = Buffer.from(original)
  const changed = []
  for (const [index, nextByte] of desired) {
    if (index >= block.fuseCount) {
      throw new Error(`Fuse index ${index} (${FUSE_NAMES[index] || index}) exceeds binary fuse count (${block.fuseCount})`)
    }
    const offset = block.wireOffset + index
    const prevByte = patched[offset]
    if (prevByte === FUSE_STATE.REMOVED) {
      throw new Error(`Cannot modify removed fuse ${FUSE_NAMES[index] || index} (index ${index})`)
    }
    if (prevByte !== nextByte) {
      patched[offset] = nextByte
      changed.push({
        name: FUSE_NAMES[index] || `UnknownFuse_${index}`,
        index,
        from: String.fromCharCode(prevByte),
        to: String.fromCharCode(nextByte),
      })
    }
  }

  // Post-patch integrity verification before committing any bytes to disk.
  if (patched.length !== original.length) {
    throw new Error(`Patched binary byte-size mismatch (${patched.length} !== ${original.length})`)
  }
  const peAfter = verifyPeHeader(patched)
  if (!patched.subarray(0, peBefore.e_lfanew + 6).equals(original.subarray(0, peBefore.e_lfanew + 6))) {
    throw new Error('PE header integrity check failed after patching')
  }
  const afterBlock = locateFuseBlock(patched)
  const afterFuses = readFusesMap(patched, afterBlock)
  if (afterFuses.RunAsNode?.raw !== '1') {
    throw new Error('Post-patch invariant failed: RunAsNode must remain enabled (1)')
  }
  if (afterFuses.EnableNodeOptionsEnvironmentVariable?.raw !== '0') {
    throw new Error('Post-patch invariant failed: EnableNodeOptionsEnvironmentVariable must be disabled (0)')
  }
  if (afterFuses.EnableNodeCliInspectArguments?.raw !== '0') {
    throw new Error('Post-patch invariant failed: EnableNodeCliInspectArguments must be disabled (0)')
  }
  if (asar && afterFuses.EnableEmbeddedAsarIntegrityValidation?.raw !== '1') {
    throw new Error('Post-patch invariant failed: EnableEmbeddedAsarIntegrityValidation must be enabled (1)')
  }
  if (onlyAsar && afterFuses.OnlyLoadAppFromAsar?.raw !== '1') {
    throw new Error('Post-patch invariant failed: OnlyLoadAppFromAsar must be enabled (1)')
  }

  if (filePath) {
    const mode = fs.statSync(filePath).mode
    const tmpPath = `${filePath}.fuses.tmp.${process.pid}.${Date.now()}`
    let fd = null
    try {
      fd = fs.openSync(tmpPath, 'wx', mode)
      fs.writeSync(fd, patched, 0, patched.length, 0)
      fs.fsyncSync(fd)
      fs.closeSync(fd)
      fd = null
      fs.renameSync(tmpPath, filePath)
    } catch (err) {
      if (fd !== null) {
        try {
          fs.closeSync(fd)
        } catch {}
      }
      try {
        fs.rmSync(tmpPath, { force: true })
      } catch {}
      throw err
    }
    const finalSize = fs.statSync(filePath).size
    if (finalSize !== original.length) {
      throw new Error(`Committed file size mismatch (${finalSize} !== ${original.length})`)
    }
    return {
      filePath,
      byteLength: patched.length,
      pe: peAfter,
      sentinelOffset: afterBlock.sentinelOffset,
      wireVersion: afterBlock.wireVersion,
      fuseCount: afterBlock.fuseCount,
      changed,
      before: beforeFuses,
      after: afterFuses,
    }
  }

  return {
    buffer: patched,
    byteLength: patched.length,
    pe: peAfter,
    sentinelOffset: afterBlock.sentinelOffset,
    wireVersion: afterBlock.wireVersion,
    fuseCount: afterBlock.fuseCount,
    changed,
    before: beforeFuses,
    after: afterFuses,
  }
}

function parseCliArgs(argv) {
  let mode = null
  let targetPath = null
  let asar = false
  let onlyAsar = false
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i]
    if (arg === '--inspect' || arg === '--apply') {
      if (mode) throw new Error('Specify exactly one of --inspect or --apply')
      mode = arg.slice(2)
      const next = argv[i + 1]
      if (next && !next.startsWith('--')) {
        targetPath = next
        i++
      }
    } else if (arg === '--asar') {
      asar = true
    } else if (arg === '--only-asar') {
      onlyAsar = true
    } else if (!arg.startsWith('--') && !targetPath) {
      targetPath = arg
    } else {
      throw new Error(`Unknown argument: ${arg}`)
    }
  }
  if (!mode || !targetPath) {
    throw new Error('Usage: node tools/harden-fuses.mjs (--inspect | --apply) <exePath> [--asar] [--only-asar]')
  }
  return { mode, targetPath, asar, onlyAsar }
}

const isMain = process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)
if (isMain) {
  try {
    const { mode, targetPath, asar, onlyAsar } = parseCliArgs(process.argv.slice(2))
    const result = mode === 'inspect' ? inspectFuses(targetPath) : applyFuses(targetPath, { asar, onlyAsar })
    process.stdout.write(JSON.stringify(result, null, 2) + '\n')
  } catch (err) {
    process.stderr.write(`harden-fuses error: ${err instanceof Error ? err.message : String(err)}\n`)
    process.exit(1)
  }
}
