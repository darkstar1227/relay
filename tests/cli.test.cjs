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
