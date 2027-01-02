// SPDX-License-Identifier: MPL-2.0
// Bundled Node only. No shell execution or implicit vault.
import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { lstatSync, mkdirSync, rmdirSync, readSync, realpathSync } from 'node:fs'
import { basename, extname, isAbsolute, join, resolve } from 'node:path'
import { parseArgs } from 'node:util'

const MAX = 8 * 1024 * 1024
const hash = s => createHash('sha256').update(s).digest('hex')
const norm = s => s.normalize('NFC').trim().toLowerCase().replace(/\s+/gu, ' ')
const fail = (error, more = {}) => { throw Object.assign(new Error(error), { result: { error, ...more } }) }
const check = (ok, code = 'invalid_argument', more) => { if (!ok) fail(code, more) }
const stat = path => {
  const s = lstatSync(path, { bigint: true, throwIfNoEntry: false })
  check(!s?.isSymbolicLink(), 'link')
  return s
}
function identity(path) {
  const s = stat(path)
  check(s?.isDirectory(), 'not_found')
  return [s.dev, s.ino].join(':')
}
function inspect(root, name, create = false) {
  check(typeof name === 'string' && /\.(md|markdown)$/i.test(name) && !/\.excalidraw\.md$/i.test(name),
    'invalid_path')
  const parts = name.split('/')
  for (const p of parts) {
    check(p && p.trim() === p && !p.startsWith('.') && !p.endsWith('.') && p.toLowerCase() !== 'node_modules' &&
      !/[\\:*?"<>|\x00-\x1f\x7f]/.test(p) && !/^(con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)/i.test(p), 'invalid_path')
  }
  let file = root
  for (const dir of parts.slice(0, -1)) identity(file = join(file, dir))
  const s = stat(join(root, name))
  if (create) {
    check(!s, 'already_exists')
    return identity(file)
  }
  check(s, 'not_found')
  check(s.isFile() && s.nlink === 1n, 'unsafe_note')
  check(s.size <= MAX, 'note_too_large')
  return [s.dev, s.ino, s.mtimeNs, s.size].join(':')
}

function client(exe, root) {
  check(isAbsolute(root) && root !== '/' && !root.split('/').includes('..') &&
    resolve(root) === realpathSync.native(root) && resolve(root) !== '/', 'invalid_vault')
  check(isAbsolute(exe) && stat(exe)?.isFile(), 'invalid_executable')
  const id = identity(root)
  function call(args, input = '') {
    check(identity(root) === id, 'vault_changed')
    const r = spawnSync(exe, ['--json', '--vault', root, ...args], {
      input, timeout: 30000, maxBuffer: 7 * MAX, killSignal: 'SIGKILL'
    })
    if (r.error || r.signal) fail(r.error?.code === 'ETIMEDOUT' ? 'cli_timeout' : 'cli_unavailable')
    let obj
    try { obj = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(r.status ? r.stderr : r.stdout)) }
    catch { fail('cli_protocol') }
    if (r.status) {
      const code = obj?.error?.code
      check(['io_error', 'invalid_argument', 'not_found', 'already_exists'].includes(code), 'cli_protocol')
      fail('cli_' + code)
    }
    check(obj && typeof obj === 'object' && !obj.error, 'cli_protocol')
    return obj
  }
  const { version } = call(['--version'])
  const v = typeof version === 'string' && /^(0|[1-9]\d*)\.(0|[1-9]\d*)(?:\.(0|[1-9]\d*)(?:-beta\.[1-9]\d*)?)?$/.exec(version)
  check(v && (+v[1] > 2 || (+v[1] === 2 && +v[2] >= 5)), 'unsupported_version')
  const help = call(['--help']).help
  check(typeof help === 'string' && ['search','read','create','append','--json','--vault'].every(k => help.includes(k)), 'cli_protocol')

  function read(path) {
    const stamp = inspect(root, path)
    const obj = call(['read', '--', path])
    check(obj.path === path && typeof obj.content === 'string', 'cli_protocol')
    check(stamp === inspect(root, path) && Buffer.byteLength(obj.content) === Number(stamp.split(':').at(-1)), 'note_changed')
    return { text: obj.content, stamp }
  }
  function search(term, limit) {
    check(Number.isInteger(limit) && limit >= 1 && limit <= 1000 && term.trim() &&
      term.length <= 512 && !/[\n\r\0]/.test(term), 'invalid_query')
    const { results, truncated } = call(['search', '--limit', String(limit), '--', term])
    check(Array.isArray(results) && results.length <= limit && typeof truncated === 'boolean', 'cli_protocol')
    return { truncated, results: results.map(({ path, line, preview }) => {
      inspect(root, path)
      check(typeof preview === 'string' && (line === null || (Number.isSafeInteger(line) && line > 0)), 'cli_protocol')
      return { path, line, preview: Array.from(preview).slice(0, 180).join('') }
    }) }
  }
  return { call, read, search, root, version, id, exe }
}

function request(card) {
  check(!process.stdin.isTTY, 'stdin_required')
  const buf = Buffer.alloc(48 * 1024 + 1)
  let n = 0
  while (n < buf.length) {
    const count = readSync(0, buf, n, buf.length - n)
    if (!count) break
    n += count
  }
  check(n < buf.length, 'request_too_large')
  let obj, raw
  try {
    raw = new TextDecoder('utf-8', { fatal: true }).decode(buf.subarray(0, n))
    obj = JSON.parse(raw)
  } catch { fail('invalid_input') }
  const fields = card ? ['title', 'finding', 'source', 'limits', 'next'] : ['text']
  check(obj && typeof obj === 'object' && !Array.isArray(obj) &&
    Object.keys(obj).length === fields.length && fields.every(k => Object.hasOwn(obj, k)), 'invalid_fields')
  for (const key of fields) {
    const value = obj[key]
    check(typeof value === 'string' && value.isWellFormed() && norm(value) &&
      !/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/.test(value), 'invalid_field')
    obj[key] = value.replace(/\r\n?/g, '\n').trim()
  }
  // Flat string-only schema. JSON.parse alone silently accepts duplicate keys.
  check([...raw.matchAll(/"(?:[^"\\]|\\.)*"/g)].length === 2 * fields.length, 'duplicate_field')
  if (card) check(!/[\r\n]/.test(obj.title + obj.source) && obj.title.length <= 120 && obj.source.length <= 512, 'invalid_metadata')
  return obj
}

function cardBody(cli, { title, finding, source, limits, next }) {
  const anchor = finding.split(/\s+/u).sort((a, b) => b.length - a.length)[0]
  const candidates = new Set()
  for (const term of new Set([title, source, Array.from(anchor).slice(0,100).join('')])) {
    const hits = cli.search(term, 50)
    check(!hits.truncated, 'dedup_incomplete')
    for (const hit of hits.results) candidates.add(hit.path)
    check(candidates.size <= 50, 'dedup_incomplete')
  }
  for (const match of candidates) {
    const { text } = cli.read(match)
    const headings = text.replace(/^\uFEFF/, '').split('\n').filter(line => line.startsWith('# '))
    check(norm(basename(match, extname(match))) !== norm(title) &&
      !headings.some(line => norm(line.slice(2)) === norm(title)), 'duplicate_title', { match })
    check(!norm(text).includes(norm(finding)), 'duplicate_content', { match })
    check(!norm(text).includes(norm(source)), 'duplicate_source', { match })
  }
  return ['# ' + title, '## 核心结论\n' + finding, '## 来源\n' + source,
    '## 局限与待核实项\n' + limits, '## 下一步\n' + next].join('\n\n') + '\n'
}

function write(cli, action, path, values) {
  const card = action === 'card'
  const obj = request(card)
  const apply = values.apply
  check(apply !== undefined ? values['editor-closed'] && /^[a-f0-9]{64}$/.test(apply) :
    !values['editor-closed'], apply === undefined ? 'preview_required' : 'confirmation_required')
  // Shared with the standalone skill, including older installations.
  const lock = join(cli.root, '.mozi-kb-write.lock')
  let owned
  if (apply) {
    check(identity(cli.root) === cli.id, 'vault_changed')
    try { mkdirSync(lock, { mode: 0o700 }) }
    catch (err) { fail(err.code === 'EEXIST' ? 'busy' : 'filesystem_error') }
    owned = identity(lock)
  }
  try {
    let stamp, body, old = ''
    if (card) {
      stamp = inspect(cli.root, path, true)
      body = cardBody(cli, obj)
    } else {
      const previous = cli.read(path)
      old = previous.text
      stamp = previous.stamp
      check(!norm(old).includes(norm(obj.text)), 'duplicate_content', { match: path })
      const sep = !old.replace(/^\uFEFF/, '') ? '' : old.endsWith('\n') ? '\n' : '\n\n'
      body = sep + obj.text + '\n'
      if (old.includes('\r\n') && !old.replaceAll('\r\n', '').includes('\n')) body = body.replaceAll('\n', '\r\n')
    }
    const bytes = Buffer.byteLength(body)
    check(Buffer.byteLength(old) + bytes <= MAX, 'note_too_large')
    const plan = hash(JSON.stringify([cli.exe, cli.version, cli.root, cli.id, action, path, stamp, hash(old), hash(body)]))
    if (!apply) return { status: 'preview', action, path, bytes, preview: body, plan }
    check(apply === plan, 'plan_changed')
    check(stamp === inspect(cli.root, path, card), 'note_changed')
    try {
      const receipt = cli.call([card ? 'create' : 'append', '--', path], body)
      check(receipt.path === path && receipt.bytes === bytes, 'bad_receipt')
      const { text } = cli.read(path)
      check(text === old + body, 'readback_mismatch')
      return { status: 'verified', path, bytes, note_sha256: hash(text) }
    } catch (err) {
      fail('write_unverified', { reason: err.result?.error ?? 'readback_error', verify_before_retry: true })
    }
  } finally {
    if (owned) {
      try { check(identity(lock) === owned); rmdirSync(lock) }
      catch { fail('lock_cleanup_failed', { verify_before_retry: true }) }
    }
  }
}

function main() {
  const string = { type: 'string' }
  const { values: v, positionals, tokens } = parseArgs({ allowPositionals: true, tokens: true,
    options: { exe: string, vault: string, start: string, end: string, limit: string,
      apply: string, 'editor-closed': { type: 'boolean' } } })
  const [action, path] = positionals
  const extra = new Map([['doctor', []], ['search', ['limit']], ['cite', ['start','end']],
    ['card', ['apply','editor-closed']], ['append', ['apply','editor-closed']]])
  check(v.exe && v.vault && extra.has(action) && positionals.length === (action === 'doctor' ? 1 : 2))
  check(tokens.filter(t => t.kind === 'option').length === Object.keys(v).length &&
    Object.keys(v).every(k => ['exe','vault', ...extra.get(action)].includes(k)))
  const cli = client(v.exe, v.vault)
  if (action === 'doctor') return { status: 'cli_detected', version: cli.version, default: 'read_only' }
  if (action === 'search') return cli.search(path, Number(v.limit ?? 10))
  if (action === 'cite') {
    const { text } = cli.read(path)
    const lines = text.replace(/^\uFEFF/, '').split('\n')
    if (lines.at(-1) === '') lines.pop()
    const a = Number(v.start), b = Number(v.end ?? v.start)
    check(Number.isInteger(a) && Number.isInteger(b) && a >= 1 && b >= a && b <= lines.length && b - a < 12,
      'invalid_range', { line_count: lines.length })
    const quote = lines.slice(a - 1, b).map(line => line.replace(/\r$/, '')).join('\n')
    check(Array.from(quote).length <= 1600, 'quote_too_long')
    return { quote, citation: path + ':L' + a + (b === a ? '' : '-L' + b), note_sha256: hash(text) }
  }
  return write(cli, action, path, v)
}

try { console.log(JSON.stringify(main())) }
catch (err) {
  console.log(JSON.stringify(err.result ?? { error: err.code?.startsWith('ERR_PARSE_ARGS') ? 'invalid_argument' : 'filesystem_error' }))
  process.exitCode = 1
}
