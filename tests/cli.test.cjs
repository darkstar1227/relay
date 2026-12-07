'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { sandbox, version } = require('./support/sandbox.cjs');

function ok(result) { assert.equal(result.status, 0, result.stderr + result.stdout); return result; }

test('help, aliases and invalid commands preserve the public entrypoint', t => {
  const s = sandbox(t);
  assert.equal(ok(s.run(['version'])).stdout, `relay ${version}\n`);
  assert.equal(ok(s.run(['--version'])).stdout, `relay ${version}\n`);
  assert.match(ok(s.run(['help'])).text, /relay proxy/);
  assert.equal(s.run(['not-a-command']).status, 1);
  assert.match(ok(s.run(['list', '--no-usage'])).text, /No accounts yet/);
});

test('listing heals order and numeric switch backs up the outgoing credential', t => {
  const s = sandbox(t);
  s.account('alpha', { accessToken: 'old-alpha' });
  const beta = s.account('beta', { accessToken: 'beta-token' });
  s.account('gamma');
  fs.writeFileSync(path.join(s.state, 'order'), 'beta\nmissing\nbeta\nalpha\n');
  fs.writeFileSync(path.join(s.state, 'current'), 'alpha');
  const live = { claudeAiOauth: { accessToken: 'refreshed-alpha' } };
  fs.writeFileSync(path.join(s.home, '.claude/.credentials.json'), JSON.stringify(live));
  const listed = ok(s.run(['list', '--no-usage']));
  assert.ok(listed.text.indexOf('beta@example.test') < listed.text.indexOf('alpha@example.test'));
  assert.equal(fs.readFileSync(path.join(s.state, 'order'), 'utf8'), 'beta\nalpha\ngamma\n');
  ok(s.run(['1']));
  assert.equal(fs.readFileSync(path.join(s.state, 'current'), 'utf8').trim(), 'beta');
  assert.deepEqual(s.json('credentials/alpha.json'), live);
  assert.deepEqual(JSON.parse(fs.readFileSync(path.join(s.home, '.claude/.credentials.json'))), beta);
  assert.equal(s.json('manual_switch').account, 'beta');
});

function codexJwt(email, user, account) {
  const payload = { email, 'https://api.openai.com/auth': { chatgpt_user_id: user, chatgpt_account_id: account, chatgpt_plan_type: 'plus' } };
  return `h.${Buffer.from(JSON.stringify(payload)).toString('base64url')}.s`;
}
function codexAuth(email, generation = 1) {
  const user = email.split('@')[0];
  return { auth_mode: 'chatgpt', OPENAI_API_KEY: null, tokens: { id_token: codexJwt(email, user, `acct-${user}`), access_token: `secret-access-${user}-${generation}`, refresh_token: `secret-refresh-${user}-${generation}`, account_id: `acct-${user}` } };
}
function codexFixture(t) {
  const s = sandbox(t);
  const auth = path.join(s.home, '.codex/auth.json');
  fs.mkdirSync(path.dirname(auth), { recursive: true });
  return {
    s, auth,
    live: () => JSON.parse(fs.readFileSync(auth, 'utf8')),
    setLive: data => fs.writeFileSync(auth, JSON.stringify(data)),
    stored: name => s.json(`codex/credentials/${name}.json`),
    // `codex login` writes the login named by a fixture file, as a real browser login would.
    loginWrites: data => {
      fs.writeFileSync(path.join(s.bin, 'codex'), `#!${process.execPath}\nconst fs=require('fs');fs.appendFileSync(process.env.HOME+'/codex-calls',JSON.stringify(process.argv.slice(2))+'\\n');${data ? `fs.writeFileSync(process.env.HOME+'/.codex/auth.json',${JSON.stringify(JSON.stringify(data))});` : ''}\n`, { mode: 0o755 });
    },
  };
}

test('codex switch restores the target and backs up the rotated outgoing tokens', t => {
  const c = codexFixture(t);
  c.setLive(codexAuth('one@example.test'));
  ok(c.s.run(['codex', 'save', 'one']));
  assert.equal(fs.statSync(path.join(c.s.state, 'codex/credentials/one.json')).mode & 0o777, 0o600);
  c.setLive(codexAuth('two@example.test'));
  ok(c.s.run(['codex', 'save', 'two']));

  c.setLive(codexAuth('two@example.test', 2));
  const switched = ok(c.s.run(['codex', 'one']));
  assert.match(switched.text, /codex switched → one/);
  assert.deepEqual(c.live(), codexAuth('one@example.test'));
  assert.equal(fs.statSync(c.auth).mode & 0o777, 0o600);
  assert.deepEqual(c.stored('two'), codexAuth('two@example.test', 2));

  ok(c.s.run(['codex', '2']));
  assert.deepEqual(c.live(), codexAuth('two@example.test', 2));
  assert.match(ok(c.s.run(['codex', 'switch', '2'])).text, /Already on Codex account/);

  const listed = ok(c.s.run(['cx']));
  assert.match(listed.text, /▶ 2  two/);
  assert.match(listed.text, /one@example\.test  plus/);
  assert.doesNotMatch(listed.text + listed.stderr + switched.text, /secret-/);
  assert.equal(fs.existsSync(path.join(c.s.home, '.claude/.credentials.json')), false);
  assert.equal(fs.existsSync(path.join(c.s.state, 'current')), false);
});

test('codex switch refuses to overwrite a login relay has no copy of', t => {
  const c = codexFixture(t);
  c.setLive(codexAuth('one@example.test'));
  ok(c.s.run(['codex', 'save', 'one']));
  const unsaved = codexAuth('stranger@example.test');
  c.setLive(unsaved);
  assert.match(ok(c.s.run(['codex'])).text, /stranger@example\.test.*is not saved/);
  const refused = c.s.run(['codex', 'one']);
  assert.equal(refused.status, 1);
  assert.match(refused.stderr, /would be lost/);
  assert.deepEqual(c.live(), unsaved);
  fs.unlinkSync(c.auth);
  ok(c.s.run(['codex', 'one']));
  assert.deepEqual(c.live(), codexAuth('one@example.test'));
});

test('a direct codex login is attributed to the account it belongs to on the next switch', t => {
  const c = codexFixture(t);
  for (const who of ['one', 'two']) { c.setLive(codexAuth(`${who}@example.test`)); ok(c.s.run(['codex', 'save', who])); }
  c.setLive(codexAuth('one@example.test', 7));
  assert.match(ok(c.s.run(['codex'])).text, /▶ 1  one/);
  ok(c.s.run(['codex', 'two']));
  assert.deepEqual(c.stored('one'), codexAuth('one@example.test', 7));
  assert.deepEqual(c.stored('two'), codexAuth('two@example.test'));
});

test('codex add logs in, keeps the previous login and detects a login that added nothing', t => {
  const c = codexFixture(t);
  c.setLive(codexAuth('one@example.test'));
  c.loginWrites(codexAuth('two@example.test'));
  assert.equal(c.s.run(['codex', 'add', 'two']).status, 1);
  assert.equal(fs.existsSync(path.join(c.s.state, 'codex/credentials/two.json')), false);
  ok(c.s.run(['codex', 'save', 'one']));
  ok(c.s.run(['codex', 'add', 'two', '--device-auth']));
  assert.deepEqual(c.stored('two'), codexAuth('two@example.test'));
  assert.deepEqual(JSON.parse(fs.readFileSync(path.join(c.s.home, 'codex-calls'), 'utf8').trim()), ['login', '--device-auth']);
  assert.equal(fs.readFileSync(path.join(c.s.state, 'codex/order'), 'utf8'), 'one\ntwo\n');

  c.loginWrites(codexAuth('two@example.test', 2));
  const same = c.s.run(['codex', 'add', 'three']);
  assert.equal(same.status, 1);
  assert.match(same.stderr, /already saved as 'two'/);
  assert.deepEqual(c.stored('two'), codexAuth('two@example.test', 2));

  c.loginWrites(null);
  const cancelled = c.s.run(['codex', 'add', 'four']);
  assert.equal(cancelled.status, 1);
  assert.match(cancelled.stderr, /did not complete/);
});

test('codex refresh replaces only the same account', t => {
  const c = codexFixture(t);
  for (const who of ['one', 'two']) { c.setLive(codexAuth(`${who}@example.test`)); ok(c.s.run(['codex', 'save', who])); }
  c.loginWrites(codexAuth('one@example.test', 9));
  ok(c.s.run(['codex', 'refresh', 'one']));
  assert.deepEqual(c.stored('one'), codexAuth('one@example.test', 9));
  c.loginWrites(codexAuth('stranger@example.test'));
  const wrong = c.s.run(['codex', 'refresh', 'two']);
  assert.equal(wrong.status, 1);
  assert.match(wrong.stderr, /holds a different login/);
  assert.deepEqual(c.stored('two'), codexAuth('two@example.test'));
});

test('codex remove moves off the active account; rename and name rules hold', t => {
  const c = codexFixture(t);
  for (const who of ['one', 'two']) { c.setLive(codexAuth(`${who}@example.test`)); ok(c.s.run(['codex', 'save', who])); }
  ok(c.s.run(['codex', 'rename', 'two', 'renamed']));
  assert.equal(fs.readFileSync(path.join(c.s.state, 'codex/order'), 'utf8'), 'one\nrenamed\n');
  ok(c.s.run(['codex', 'remove', 'renamed'], 'n\n'));
  assert.ok(c.stored('renamed'));
  ok(c.s.run(['codex', 'rm', 'renamed'], 'y\n'));
  assert.deepEqual(c.live(), codexAuth('one@example.test'));
  assert.equal(fs.readFileSync(path.join(c.s.state, 'codex/order'), 'utf8'), 'one\n');
  assert.match(ok(c.s.run(['codex', 'rm', 'one'], 'y\n')).text, /stays logged in/);
  assert.deepEqual(c.live(), codexAuth('one@example.test'));
  for (const bad of ['123', 'list', '../evil']) assert.equal(c.s.run(['codex', 'save', bad]).status, 1);
  assert.equal(fs.readdirSync(path.join(c.s.state, 'codex/credentials')).length, 0);
  assert.equal(c.s.run(['codex', 'missing']).status, 1);
});

test('codex honors CODEX_HOME, supports API keys and refuses non-file credential stores', t => {
  const c = codexFixture(t);
  const home = path.join(c.s.home, 'alt-codex');
  fs.mkdirSync(home);
  const extra = { CODEX_HOME: home };
  const auth = path.join(home, 'auth.json');
  fs.writeFileSync(auth, JSON.stringify({ auth_mode: 'apikey', OPENAI_API_KEY: 'sk-secret-aaaaaaaa' }));
  ok(c.s.run(['codex', 'save', 'keyA'], '', extra));
  fs.writeFileSync(auth, JSON.stringify({ auth_mode: 'apikey', OPENAI_API_KEY: 'sk-secret-bbbbbbbb' }));
  ok(c.s.run(['codex', 'save', 'keyB'], '', extra));
  const listed = ok(c.s.run(['codex'], '', extra)).text;
  assert.match(listed, /▶ 2  keyB\s+API key/);
  assert.doesNotMatch(listed, /sk-secret/);
  ok(c.s.run(['codex', 'keyA'], '', extra));
  assert.equal(JSON.parse(fs.readFileSync(auth)).OPENAI_API_KEY, 'sk-secret-aaaaaaaa');
  assert.equal(fs.existsSync(c.auth), false);

  fs.writeFileSync(path.join(home, 'config.toml'), 'model = "x"\ncli_auth_credentials_store = "keyring"\n');
  const refused = c.s.run(['codex', 'keyB'], '', extra);
  assert.equal(refused.status, 1);
  assert.match(refused.stderr, /cannot switch/);
  assert.equal(JSON.parse(fs.readFileSync(auth)).OPENAI_API_KEY, 'sk-secret-aaaaaaaa');
});

// agy keeps its Google login in the macOS Keychain as go-keyring's base64 encoding.
function agyLogin(email, generation = 1) {
  const user = email.split('@')[0];
  const data = { token: { access_token: `secret-access-${user}-${generation}`, token_type: 'Bearer', refresh_token: `secret-refresh-${user}-${generation}`, expiry: '2026-12-08T00:00:00Z', expires_in: 3599 }, auth_method: 'consumer', id_token_email: email };
  return 'go-keyring-base64:' + Buffer.from(JSON.stringify(data)).toString('base64');
}
function agyFixture(t) {
  const s = sandbox(t);
  // Never the real item: a test-only service name, held in a file-backed Keychain.
  const svc = 'relay-test-gemini', acct = 'antigravity', key = `${svc}|${acct}`;
  const extra = { RELAY_AGY_KEYCHAIN_SERVICE: svc, RELAY_AGY_PROCESS_NAME: 'agy' };
  const store = path.join(s.home, 'keychain.json');
  fs.writeFileSync(path.join(s.bin, 'security'), `#!${process.execPath}
const fs = require('fs'), home = process.env.HOME, store = home + '/keychain.json';
const args = process.argv.slice(2), arg = f => args[args.indexOf(f) + 1];
fs.appendFileSync(home + '/security-calls', JSON.stringify(args) + '\\n');
if (fs.existsSync(home + '/keychain-locked')) process.exit(51);
let items = {}; try { items = JSON.parse(fs.readFileSync(store, 'utf8')); } catch {}
const save = () => fs.writeFileSync(store, JSON.stringify(items));
if (args[0] === '-i') {
  for (const line of fs.readFileSync(0, 'utf8').split('\\n').filter(Boolean)) {
    const m = line.match(/^add-generic-password -U -s "([^"]*)" -a "([^"]*)" -w "([^"]*)"$/);
    if (!m) process.exit(2);
    items[m[1] + '|' + m[2]] = m[3];
  }
  save();
} else if (args[0] === 'find-generic-password') {
  const k = arg('-s') + '|' + arg('-a');
  if (!(k in items)) process.exit(44);
  process.stdout.write(items[k] + '\\n');
} else if (args[0] === 'delete-generic-password') {
  const k = arg('-s') + '|' + arg('-a');
  if (!(k in items)) process.exit(44);
  delete items[k]; save();
} else process.exit(1);
`, { mode: 0o755 });
  fs.writeFileSync(path.join(s.bin, 'pgrep'), `#!${process.execPath}\nprocess.exit(require('fs').existsSync(process.env.HOME + '/agy-running') ? 0 : 1);\n`, { mode: 0o755 });
  const items = () => { try { return JSON.parse(fs.readFileSync(store, 'utf8')); } catch { return {}; } };
  return {
    s, extra,
    run: (args, input = '') => s.run(args, input, extra),
    live: () => items()[key],
    setLive: value => fs.writeFileSync(store, JSON.stringify({ ...items(), [key]: value })),
    stored: name => fs.readFileSync(path.join(s.state, `agy/credentials/${name}.json`), 'utf8').trim(),
    // Launching agy with no login signs in through the browser; the fixture decides which account.
    signInAs: value => fs.writeFileSync(path.join(s.bin, 'agy'), `#!${process.execPath}
const fs = require('fs'), store = process.env.HOME + '/keychain.json';
fs.appendFileSync(process.env.HOME + '/agy-calls', JSON.stringify(process.argv.slice(2)) + '\\n');
${value ? `let items = {}; try { items = JSON.parse(fs.readFileSync(store, 'utf8')); } catch {}
items[${JSON.stringify(key)}] = ${JSON.stringify(value)}; fs.writeFileSync(store, JSON.stringify(items));` : ''}
`, { mode: 0o755 }),
  };
}

test('agy switch restores the target, backs up the outgoing login and keeps secrets out of output', t => {
  const a = agyFixture(t);
  a.setLive(agyLogin('one@example.test'));
  assert.match(ok(a.run(['agy', 'save', 'one'])).text, /one@example\.test {2}consumer/);
  assert.equal(fs.statSync(path.join(a.s.state, 'agy/credentials/one.json')).mode & 0o777, 0o600);
  a.setLive(agyLogin('two@example.test'));
  ok(a.run(['agy', 'save', 'two']));
  assert.match(ok(a.run(['agy'])).text, /▶ 2  two/);

  a.setLive(agyLogin('two@example.test', 2));
  const switched = ok(a.run(['agy', 'one']));
  assert.match(switched.text, /agy switched → one/);
  assert.equal(a.live(), agyLogin('one@example.test'));
  assert.equal(a.stored('two'), agyLogin('two@example.test', 2));
  ok(a.run(['agy', '2']));
  assert.equal(a.live(), agyLogin('two@example.test', 2));
  assert.match(ok(a.run(['agy', 'switch', 'two'])).text, /Already on agy account 'two'/);
  // The value reaches security only through stdin, never argv.
  const calls = fs.readFileSync(path.join(a.s.home, 'security-calls'), 'utf8');
  assert.ok(!calls.includes('secret-') && !calls.includes('go-keyring-base64:'));
  assert.ok(!fs.existsSync(path.join(a.s.state, 'agy/.live')));
  for (const out of [switched.stdout, switched.stderr]) assert.ok(!out.includes('secret-'));
});

test('agy switch refuses unsaved logins, a running agy and an unreadable Keychain', t => {
  const a = agyFixture(t);
  a.setLive(agyLogin('one@example.test'));
  ok(a.run(['agy', 'save', 'one']));
  a.setLive(agyLogin('stranger@example.test'));
  assert.match(ok(a.run(['agy'])).text, /stranger@example\.test.*not saved/);
  const unsaved = a.run(['agy', 'one']);
  assert.equal(unsaved.status, 1);
  assert.match(unsaved.stderr, /would be lost/);
  assert.equal(a.live(), agyLogin('stranger@example.test'));

  ok(a.run(['agy', 'save', 'stranger']));
  fs.writeFileSync(path.join(a.s.home, 'agy-running'), '');
  const running = a.run(['agy', 'one']);
  assert.equal(running.status, 1);
  assert.match(running.stderr, /agy is running/);
  fs.rmSync(path.join(a.s.home, 'agy-running'));

  // A locked Keychain is not "no login": nothing may be overwritten or deleted.
  fs.writeFileSync(path.join(a.s.home, 'keychain-locked'), '');
  const locked = a.run(['agy', 'one']);
  assert.equal(locked.status, 1);
  assert.match(locked.stderr, /Cannot read the agy login/);
  const removeLocked = a.run(['agy', 'rm', 'stranger'], 'y\n');
  assert.notEqual(removeLocked.status, 0);
  assert.ok(fs.existsSync(path.join(a.s.state, 'agy/credentials/stranger.json')));
  fs.rmSync(path.join(a.s.home, 'keychain-locked'));
  assert.equal(a.live(), agyLogin('stranger@example.test'));

  // Signed out entirely: switching simply restores the target.
  a.setLive(undefined);
  ok(a.run(['agy', 'one']));
  assert.equal(a.live(), agyLogin('one@example.test'));
});

test('agy add signs in through agy, restores the previous login when nothing was added', t => {
  const a = agyFixture(t);
  a.setLive(agyLogin('one@example.test'));
  ok(a.run(['agy', 'save', 'one']));
  a.signInAs(agyLogin('two@example.test'));
  assert.match(ok(a.run(['agy', 'add', 'two'])).text, /agy account 'two' added {2}two@example\.test/);
  assert.equal(a.live(), agyLogin('two@example.test'));
  assert.equal(a.stored('one'), agyLogin('one@example.test'));

  a.signInAs(null);
  const cancelled = a.run(['agy', 'add', 'three']);
  assert.equal(cancelled.status, 1);
  assert.match(cancelled.stderr, /No agy login found/);
  assert.equal(a.live(), agyLogin('two@example.test'));
  assert.ok(!fs.existsSync(path.join(a.s.state, 'agy/credentials/three.json')));

  a.signInAs(agyLogin('one@example.test', 2));
  const duplicate = a.run(['agy', 'add', 'again']);
  assert.equal(duplicate.status, 1);
  assert.match(duplicate.stderr, /already saved as 'one'/);
  assert.equal(a.stored('one'), agyLogin('one@example.test', 2));

  a.signInAs(agyLogin('two@example.test', 3));
  ok(a.run(['agy', 'refresh', 'two']));
  assert.equal(a.stored('two'), agyLogin('two@example.test', 3));
});

test('agy remove moves off the active account; rename and name rules hold', t => {
  const a = agyFixture(t);
  a.setLive(agyLogin('one@example.test'));
  ok(a.run(['agy', 'save', 'one']));
  a.setLive(agyLogin('two@example.test'));
  ok(a.run(['agy', 'save', 'two']));
  ok(a.run(['agy', 'rename', 'one', 'first']));
  ok(a.run(['agy', 'rm', 'two'], 'n\n'));
  assert.equal(a.live(), agyLogin('two@example.test'));
  ok(a.run(['agy', 'rm', 'two'], 'y\n'));
  assert.equal(a.live(), agyLogin('one@example.test'));
  assert.equal(fs.readFileSync(path.join(a.s.state, 'agy/order'), 'utf8'), 'first\n');
  for (const bad of ['123', 'list', '../x']) assert.equal(a.run(['agy', 'save', bad]).status, 1);
  assert.equal(a.run(['agy', 'missing']).status, 1);
});

test('provider fast model maps Claude Code aliases to models the gateway serves', t => {
  const s = sandbox(t);
  ok(s.run(['provider', 'add', 'gw', '--base-url', 'http://127.0.0.1:4141', '--token', 'sk-local', '--model', 'big-model', '--fast-model', 'small-model', '--no-discover-models']));
  assert.equal(s.json('providers/gw.json').fast_model, 'small-model');
  assert.match(ok(s.run(['provider', 'list'])).text, /fast_model=small-model/);
  ok(s.run(['run', 'gw']));
  const env = JSON.parse(fs.readFileSync(path.join(s.home, 'agent-call.json'))).settings.env;
  assert.equal(env.ANTHROPIC_MODEL, 'big-model');
  assert.equal(env.ANTHROPIC_DEFAULT_OPUS_MODEL, 'big-model');
  assert.equal(env.ANTHROPIC_DEFAULT_SONNET_MODEL, 'big-model');
  assert.equal(env.ANTHROPIC_DEFAULT_HAIKU_MODEL, 'small-model');
  assert.equal(env.ANTHROPIC_SMALL_FAST_MODEL, 'small-model');
});

test('proxy init --gemini and --chatgpt write a config and register a provider', t => {
  const s = sandbox(t);
  ok(s.run(['proxy', 'init', '--gemini']));
  const cfg = fs.readFileSync(path.join(s.state, 'proxy/litellm-config.yaml'), 'utf8');
  assert.match(cfg, /model: gemini\/gemini-2\.5-pro/);
  assert.match(cfg, /os\.environ\/GEMINI_API_KEY/);
  assert.equal(s.json('providers/gemini.json').fast_model, 'gemini-2.5-flash');
  ok(s.run(['proxy', 'init', '--chatgpt', '--model', 'gpt-x']));
  const both = fs.readFileSync(path.join(s.state, 'proxy/litellm-config.yaml'), 'utf8');
  assert.match(both, /model: gemini\/gemini-2\.5-pro/);
  assert.match(both, /chatgpt\/gpt-x[\s\S]*mode: responses/);
  assert.equal(s.json('providers/chatgpt.json').model, 'gpt-x');
  assert.notEqual(s.run(['proxy', 'init', '--chatgpt', '--model', 'gpt-y']).status, 0);
  ok(s.run(['proxy', 'init', '--chatgpt', '--model', 'gpt-y', '--force']));
  const re = fs.readFileSync(path.join(s.state, 'proxy/litellm-config.yaml'), 'utf8');
  assert.match(re, /chatgpt\/gpt-y/); assert.doesNotMatch(re, /gpt-x/); assert.match(re, /gemini-2\.5-flash/);
  assert.notEqual(s.run(['proxy', 'init', '--chatgpt']).status, 0);
  assert.notEqual(s.run(['proxy', 'init', '--gemini', '--model', 'a b', '--force']).status, 0);
});

test('run --model and --pick choose which proxy model Claude Code starts with', t => {
  const s = sandbox(t);
  ok(s.run(['proxy', 'init', '--gemini']));
  ok(s.run(['proxy', 'init', '--chatgpt', '--model', 'gpt-x']));
  const env = () => JSON.parse(fs.readFileSync(path.join(s.home, 'agent-call.json'))).settings.env;
  ok(s.run(['run', 'chatgpt', '--model', 'gemini-2.5-flash']));
  assert.equal(env().ANTHROPIC_MODEL, 'gemini-2.5-flash');
  ok(s.run(['run', 'gemini', '--pick'], '3\n'));
  assert.equal(env().ANTHROPIC_MODEL, 'gpt-x');
  ok(s.run(['run', 'gemini', '--model', 'gemini-2.5-pro', '--fast-model', 'gpt-x']));
  assert.equal(env().ANTHROPIC_MODEL, 'gemini-2.5-pro');
  assert.equal(env().ANTHROPIC_DEFAULT_HAIKU_MODEL, 'gpt-x');
  assert.notEqual(s.run(['run', 'gemini', '--pick'], '9\n').status, 0);
});

test('proxy accounts: guided add, ordered failover config, and key hygiene', t => {
  const s = sandbox(t);
  ok(s.run(['proxy', 'account', 'add', 'gemini', 'main'], 'AIza-fake-key-1\n'));
  ok(s.run(['proxy', 'account', 'add', 'gemini', 'backup'], 'AIza-fake-key-2\n'));
  assert.equal(fs.statSync(path.join(s.state, 'proxy/accounts/gemini/main.key')).mode & 0o777, 0o600);
  assert.notEqual(s.run(['proxy', 'account', 'add', 'gemini', 'main'], 'x\n').status, 0);
  assert.notEqual(s.run(['proxy', 'account', 'add', 'gemini', 'bad'], 'has space\n').status, 0);
  const fakePy = path.join(s.bin, 'fake-litellm-python');
  fs.writeFileSync(fakePy, '#!/bin/sh\nshift 2\nprintf \'{"access_token":"tok"}\' > "$1"\n', { mode: 0o755 });
  const env = { RELAY_LITELLM_PYTHON: fakePy };
  ok(s.run(['proxy', 'account', 'add', 'chatgpt', 'plus'], '', env));
  ok(s.run(['proxy', 'init', '--gemini']));
  ok(s.run(['proxy', 'init', '--chatgpt', '--model', 'gpt-x']));
  const cfg = fs.readFileSync(path.join(s.state, 'proxy/litellm-config.yaml'), 'utf8');
  assert.match(cfg, /RELAY_PROXY_GEMINI_MAIN[\s\S]*order: 1[\s\S]*RELAY_PROXY_GEMINI_BACKUP[\s\S]*order: 2/);
  assert.match(cfg, /chatgpt_auth_file: .*accounts\/chatgpt\/plus\.json/);
  assert.match(cfg, /enable_pre_call_checks: true/);
  assert.ok(!cfg.includes('AIza-fake'));
  assert.match(ok(s.run(['proxy', 'account', 'list'])).text, /main backup/);
  ok(s.run(['proxy', 'account', 'remove', 'gemini', 'main'], 'y\n'));
  assert.doesNotMatch(fs.readFileSync(path.join(s.state, 'proxy/litellm-config.yaml'), 'utf8'), /GEMINI_MAIN/);
});

test('proxy setup walks through sign-in, models and failover accounts', t => {
  const s = sandbox(t);
  const fake = path.join(s.bin, 'litellm');
  fs.writeFileSync(fake, '#!/bin/sh\nexit 0\n', { mode: 0o755 });
  // port, backend 1, name, key, add another? y, name, key, add another? n, models, done, no start
  const input = ['4100', '1', 'one', 'AIza-a', 'y', 'two', 'AIza-b', 'n', '', '', '3', 'n', ''].join('\n');
  ok(s.run(['proxy', 'setup'], input));
  const cfg = fs.readFileSync(path.join(s.state, 'proxy/litellm-config.yaml'), 'utf8');
  assert.match(cfg, /RELAY_PROXY_GEMINI_ONE[\s\S]*RELAY_PROXY_GEMINI_TWO/);
  assert.match(cfg, /gemini\/gemini-2\.5-flash/);
  assert.equal(s.json('providers/gemini.json').base_url, 'http://127.0.0.1:4100');
});

test('bare relay run launches Claude Code on the local proxy provider; --menu lists everything', t => {
  const s = sandbox(t);
  s.account('alpha');
  ok(s.run(['provider', 'add', 'other', '--base-url', 'https://example.test', '--token', 't', '--model', 'm2', '--no-discover-models']));
  assert.notEqual(s.run(['run'], '').status, 0);   // no local proxy provider -> falls back to the list, nothing chosen
  ok(s.run(['provider', 'add', 'gw', '--base-url', 'http://127.0.0.1:4141', '--token', 'sk-local', '--model', 'm1', '--no-discover-models']));
  const env = () => JSON.parse(fs.readFileSync(path.join(s.home, 'agent-call.json'))).settings.env;
  ok(s.run(['run'], ''));
  assert.equal(env().ANTHROPIC_MODEL, 'm1');
  assert.equal(env().ANTHROPIC_BASE_URL, 'http://127.0.0.1:4141');
  ok(s.run(['run', '--model', 'zzz'], ''));
  assert.equal(env().ANTHROPIC_MODEL, 'zzz');
  const strip = r => r.stderr.replace(/\x1b\[[0-9;]*m/g, '');
  const menu = s.run(['run', '--menu'], '9\n');
  assert.notEqual(menu.status, 0);
  assert.match(strip(menu), /1\) alpha[\s\S]*2\) gw[\s\S]*3\) other/);
  ok(s.run(['run', '--menu'], '3\n'));
  assert.equal(env().ANTHROPIC_MODEL, 'm2');
});

test('run starts the local LiteLLM proxy when a provider points at it', t => {
  const s = sandbox(t);
  const calls = path.join(s.home, 'litellm-calls');
  fs.writeFileSync(path.join(s.bin, 'litellm'), `#!/bin/sh\necho "$@" >> "${calls}"\nexit 0\n`, { mode: 0o755 });
  ok(s.run(['proxy', 'init', '--gemini', '--port', '4777']));
  ok(s.run(['run', 'gemini'], '', { RELAY_PROXY_WAIT_SECONDS: '0' }));
  for (let i = 0; i < 50 && !fs.existsSync(calls); i++) require('child_process').spawnSync('sleep', ['0.1']);
  assert.match(fs.readFileSync(calls, 'utf8'), /--port 4777/);
});

test('proxy install builds a relay-owned venv with uv and later commands find it', t => {
  const s = sandbox(t);
  const venv = path.join(s.home, 'venv');
  fs.writeFileSync(path.join(s.bin, 'uv'), `#!/bin/sh
if [ "$1" = venv ]; then mkdir -p "$2/bin"; printf '#!/bin/sh\\n' > "$2/bin/python"; chmod +x "$2/bin/python"; exit 0; fi
if [ "$1" = pip ]; then d=$(dirname "$4"); printf '#!/bin/sh\\nexit 0\\n' > "$d/litellm"; chmod +x "$d/litellm"; exit 0; fi
exit 1
`, { mode: 0o755 });
  const env = { RELAY_LITELLM_VENV: venv, PATH: s.bin + path.delimiter + '/usr/bin:/bin' };
  assert.ok(!fs.existsSync(path.join(venv, 'bin/litellm')));
  const inst = ok(s.run(['proxy', 'install'], '', env));
  assert.ok(fs.existsSync(path.join(venv, 'bin/litellm')));
  assert.match(inst.text, /Detected uv[\s\S]*relay-owned virtualenv at .*venv/);
  assert.match(ok(s.run(['proxy', 'install'], '', env)).text, /already available/);
  const rm = s.run(['proxy', 'start', 'litellm'], '', { ...env, RELAY_LITELLM_VENV: path.join(s.home, 'none') });
  assert.notEqual(rm.status, 0);
});

test('interactive reorder preserves unspecified accounts and updates automation', t => {
  const s = sandbox(t);
  s.account('alpha'); s.account('beta'); s.account('gamma');
  fs.writeFileSync(path.join(s.state, 'order'), 'alpha\nbeta\ngamma\n');
  fs.writeFileSync(path.join(s.state, 'autoswitch.json'), JSON.stringify({ order: ['alpha','beta','gamma'], thresholds: { alpha: 80 } }));
  ok(s.run(['reorder'], '21\n'));
  assert.equal(fs.readFileSync(path.join(s.state, 'order'), 'utf8'), 'beta\nalpha\ngamma\n');
  assert.deepEqual(s.json('autoswitch.json').order, ['beta','alpha','gamma']);
  ok(s.run(['rename', 'beta', 'work']));
  assert.equal(fs.readFileSync(path.join(s.state, 'order'), 'utf8'), 'work\nalpha\ngamma\n');
  ok(s.run(['remove', 'work'], 'n\n'));
  assert.ok(fs.existsSync(path.join(s.state, 'credentials/work.json')));
  ok(s.run(['remove', 'work'], 'y\n'));
  assert.equal(fs.readFileSync(path.join(s.state, 'order'), 'utf8'), 'alpha\ngamma\n');
});

test('provider run preserves settings and keeps tokens out of child argv', t => {
  const s = sandbox(t);
  const token = 'fixture "token" $literal';
  ok(s.run(['provider', 'add', 'gateway', '--base-url', 'http://127.0.0.1:4000', '--token', token, '--model', 'model-a', '--discover-models']));
  assert.equal(s.json('providers/gateway.json').auth_token, token);
  assert.equal(fs.statSync(path.join(s.state, 'providers/gateway.json')).mode & 0o777, 0o600);
  ok(s.run(['run', 'gateway', '--', 'a prompt with spaces']));
  const claude = JSON.parse(fs.readFileSync(path.join(s.home, 'agent-call.json')));
  assert.equal(claude.settings.env.ANTHROPIC_AUTH_TOKEN, token);
  assert.equal(claude.settings.env.CLAUDE_CODE_ENABLE_GATEWAY_MODEL_DISCOVERY, '1');
  assert.equal(claude.args.at(-1), 'a prompt with spaces');
  assert.ok(!claude.args.join(' ').includes(token));
  ok(s.run(['provider', 'add', 'coding', '--base-url', 'http://127.0.0.1:4000', '--token', token, '--model', 'code-model', '--codex']));
  ok(s.run(['run', 'coding', '--', 'hello world']));
  const codex = JSON.parse(fs.readFileSync(path.join(s.home, 'agent-call.json')));
  assert.equal(codex.token, token);
  assert.ok(!codex.args.join(' ').includes(token));
  assert.equal(codex.args.at(-1), 'hello world');
});

test('warmup and locks keep their configuration schema and idempotency', t => {
  const s = sandbox(t);
  s.account('alpha'); s.account('beta');
  fs.writeFileSync(path.join(s.state, 'order'), 'beta\nalpha\n');
  ok(s.run(['warmup', 'add', 'alpha', '06:30']));
  ok(s.run(['warmup', 'add', 'alpha', '06:30']));
  assert.deepEqual(s.json('autoswitch.json').warmup, [{ account: 'alpha', time: '06:30' }]);
  assert.deepEqual(s.json('autoswitch.json').order, ['beta', 'alpha']);
  ok(s.run(['lock', 'beta'])); ok(s.run(['lock', 'beta']));
  assert.deepEqual(s.json('autoswitch.json').locks, ['beta']);
  ok(s.run(['warmup', 'pause']));
  assert.equal(s.json('autoswitch.json').warmup_enabled, false);
  ok(s.run(['warmup', 'resume']));
  assert.equal(s.json('autoswitch.json').warmup_enabled, true);
  ok(s.run(['warmup', 'remove', 'alpha', '06:30']));
  assert.deepEqual(s.json('autoswitch.json').warmup, []);
  ok(s.run(['unlock', 'beta']));
  assert.deepEqual(s.json('autoswitch.json').locks, []);
  assert.equal(s.run(['warmup', 'add', 'alpha', '25:00']).status, 1);
});

test('usage and refresh execute embedded Python against controlled HTTP responses', t => {
  const s = sandbox(t);
  s.account('alpha', { accessToken: 'expired', refreshToken: 'old-refresh', expiresAt: 1 });
  s.http({
    'https://api.anthropic.com/v1/oauth/token': { access_token: 'new-token', refresh_token: 'new-refresh', expires_in: 3600 },
    'https://api.anthropic.com/api/oauth/usage': { five_hour: { utilization: 85 }, seven_day: { utilization: 30 } },
  });
  const result = ok(s.run(['list']));
  assert.match(result.text, /85%/);
  assert.match(result.text, /above 80%/);
  assert.equal(s.json('credentials/alpha.json').claudeAiOauth.accessToken, 'new-token');
  assert.equal(s.json('credentials/alpha.json').preserved, 'fixture');
  assert.equal(s.json('usage_cache.json').alpha.data.seven_day.utilization, 30);
  // A fresh cache must still display usage when the network is unavailable.
  s.http({});
  assert.match(ok(s.run(['list'])).text, /85%/);
});

test('daemon deployment emits the selected runtime and a sandboxed service definition', t => {
  const s = sandbox(t);
  s.account('alpha');
  ok(s.run(['warmup', 'add', 'alpha', '06:30']));
  ok(s.run(['autoswitch', 'start']));
  const rust = Boolean(process.env.RELAY_CORE_BIN);
  const daemon = path.join(s.state, rust ? 'autoswitch-daemon.sh' : 'autoswitch-daemon.py');
  const validation = rust
    ? spawnSync('/bin/bash', ['-n', daemon], { env: s.env, encoding: 'utf8' })
    : spawnSync('python3', ['-c', 'import ast,sys; ast.parse(open(sys.argv[1]).read())', daemon], { env: s.env, encoding: 'utf8' });
  assert.equal(validation.status, 0, validation.stderr);
  assert.equal(fs.statSync(daemon).mode & 0o777, 0o755);
  assert.equal(fs.readFileSync(path.join(s.state, 'daemon_version'), 'utf8').trim(), version);
  const service = fs.readFileSync(path.join(s.home, '.config/systemd/user/relay-autoswitch.service'), 'utf8');
  assert.ok(service.includes(daemon));
  assert.ok(fs.readFileSync(path.join(s.home, 'service-calls'), 'utf8').includes('enable'));
});

test('single-file install remains usable without the source tree or Node launcher', t => {
  const s = sandbox(t);
  ok(s.run(['install']));
  const installed = path.join(s.home, 'bin/relay');
  assert.equal(fs.readFileSync(installed, 'utf8'), fs.readFileSync(s.script, 'utf8'));
  const result = spawnSync('/bin/bash', [installed, 'help'], { cwd: s.home, env: s.env, encoding: 'utf8', timeout: 15000 });
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /relay proxy/);
});

test('usage HTTP failures degrade gracefully and malformed cache can be rebuilt', t => {
  const s = sandbox(t);
  s.account('alpha', { accessToken: 'valid', expiresAt: Date.now() + 3600000 });
  fs.writeFileSync(path.join(s.state, 'usage_cache.json'), 'broken JSON');
  s.http({ 'https://api.anthropic.com/api/oauth/usage': { error: 429 } });
  assert.match(ok(s.run(['list'])).text, /alpha@example.test/);
  s.http({ 'https://api.anthropic.com/api/oauth/usage': { five_hour: { utilization: 12 } } });
  assert.match(ok(s.run(['list'])).text, /12%/);
  assert.equal(s.json('usage_cache.json').alpha.data.five_hour.utilization, 12);
});

test('401 without a refresh token displays the existing re-login guidance', t => {
  const s = sandbox(t);
  s.account('alpha', { accessToken: 'rejected' });
  s.http({ 'https://api.anthropic.com/api/oauth/usage': { error: 401 } });
  const result = ok(s.run(['list']));
  assert.match(result.text, /token expired/);
  assert.match(result.text, /relay refresh alpha/);
});

test('session listing uses the isolated projects directory', t => {
  const s = sandbox(t);
  const project = path.join(s.home, '.claude/projects/test-project');
  fs.mkdirSync(project, { recursive: true });
  fs.writeFileSync(path.join(project, 'session-one.jsonl'), '{}\n');
  const result = ok(s.run(['sessions']));
  assert.match(result.text, /session-one/);
  assert.match(result.text, /1 session\(s\)/);
});
