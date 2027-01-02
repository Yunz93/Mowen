// SPDX-License-Identifier: MPL-2.0
// Run against the shipped resource tree when invoked by macOS CI.
import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, realpathSync, rmSync, writeFileSync, readFileSync, readdirSync, mkdirSync, symlinkSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { spawnSync } from 'node:child_process'

const root = process.env.MOWEN_PI_RUNTIME ? resolve(process.env.MOWEN_PI_RUNTIME, '../Skills/mozi')
  : resolve(import.meta.dirname, '../../Resources/Skills/mozi')
const script = join(root, 'mozi.mjs')
const real = process.env.MOWEN_TEST_MOZI

test('packaged skill includes the command template, no global installation path', () => {
  const text = readFileSync(join(root, 'SKILL.md'), 'utf8')
  assert.match(text, /^---\nname: mozi\n/)
  assert.match(text, /\{\{MOZI_COMMAND\}\} --vault/)
  assert.doesNotMatch(text, /\.agents\/skills|python3/)
})

function fixture(t, version = '2.5.0-beta.1', executable) {
  const temp = realpathSync(mkdtempSync(join(tmpdir(), 'mowen-mozi-')))
  t.after(() => rmSync(temp, { recursive: true, force: true }))
  const vault = join(temp, '合成测试库')
  mkdirSync(vault)
  const exe = executable ?? join(temp, 'mock.cjs')
  if (!executable) {
    writeFileSync(exe, '#!' + process.execPath + '\n' + `
      const fs = require('node:fs'), path = require('node:path')
      const [json, flag, base, cmd, ...args] = process.argv.slice(2)
      if (json !== '--json' || flag !== '--vault' || base !== ${JSON.stringify(vault)}) process.exit(2)
      const name = args.at(-1) ?? ''
      const file = path.join(base, name)
      function emit(object) { console.log(JSON.stringify(object)); process.exit(0) }
      if (cmd === '--version') emit({version: ${JSON.stringify(version)}})
      if (cmd === '--help') emit({help:'search read create append --json --vault'})
      if (cmd === 'search') {
        const results = fs.readdirSync(base).filter(f => f.endsWith('.md')).flatMap(f =>
          fs.readFileSync(path.join(base,f),'utf8').split('\\n')
            .flatMap((preview,i) => preview.includes(name) ? [{path:f, line:i+1, preview}] : []).slice(0,1))
        emit({results, truncated:false})
      }
      if (args.length !== 2 || args[0] !== '--') process.exit(2)
      if (cmd === 'read') emit({path:name, content:fs.readFileSync(file,'utf8')})
      if (!['create','append'].includes(cmd)) process.exit(2)
      const body = fs.readFileSync(0)
      fs.writeFileSync(file, body, {flag:cmd === 'create' ? 'wx' : 'a'})
      emit({path:name,bytes:body.length})
    `, {mode:0o700})
  }
  const run = (args, obj) => {
    const result = spawnSync(process.execPath,[script, '--exe', exe, '--vault',vault,...args],
      {input: JSON.stringify(obj ?? {}), encoding:'utf8', timeout:60000})
    assert.equal(result.stderr, '')
    const output = JSON.parse(result.stdout)
    assert.equal(result.status, output.error ? 1 : 0)
    return output
  }
  return { run, vault }
}

test('version floor includes Beta and later releases', t => {
  for (const version of ['2.5.0-beta.1', '2.5.0', '2.10.1', '3.0.0']) {
    assert.equal(fixture(t,version).run(['doctor']).version, version)
  }
  for (const version of ['2.4.99', '2.5.x']) {
    assert.equal(fixture(t,version).run(['doctor']).error, 'unsupported_version')
  }
})

test('synthetic vault: citation, create, append, conflicts and path boundaries', t => {
  const { run, vault } = fixture(t, undefined, real)
  const path = '中文 测试.md'
  const note = join(vault, path)
  const seed = '\uFEFF# 合成数据\r\nKV Cache 示例\r\n'
  writeFileSync(note, seed)
  assert.equal(run(['search', '--', 'KV Cache']).results[0].line, 2)
  assert.equal(run(['cite','--start','2','--',path]).quote, 'KV Cache 示例')
  const card = {title:'实验',finding:'暂缺实测',source:path+':L2',limits:'仅合成',next:'复验'}
  const p = run(['card','卡片.md'], card)
  assert.equal(p.status, 'preview')
  assert.deepEqual(readdirSync(vault), [path])
  assert.equal(run(['card','--apply',p.plan,'--editor-closed','卡片.md'],card).status,'verified')
  assert.equal(run(['card','副本.md'],card).error,'duplicate_title')
  const body = {text:'追加一次'}
  const apply = plan => run(['append','--apply',plan,'--editor-closed',path],body)
  const pending = run(['append',path],body)
  assert.equal(readFileSync(note,'utf8'), seed)
  writeFileSync(note,seed + 'edit')
  assert.equal(apply(pending.plan).error,'plan_changed')
  const q = run(['append',path],body)
  assert.equal(apply(q.plan).status,'verified')
  assert.equal(readFileSync(note,'utf8'), seed+'edit\r\n\r\n追加一次\r\n')
  assert.equal(apply(q.plan).error,'duplicate_content')
  assert.equal(run(['append','../越界.md'],body).error,'invalid_path')
  symlinkSync(note, join(vault,'链接.md'))
  assert.equal(run(['append','链接.md'],body).error,'link')
  mkdirSync(join(vault,'.mozi-kb-write.lock'))
  assert.equal(apply(q.plan).error,'busy')
})
