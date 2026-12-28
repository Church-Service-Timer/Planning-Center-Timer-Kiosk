'use strict';

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { createKiosk, setupToken } = require('./helpers/kiosk');
const { normalize } = require('../tv-host/linux/config');
const { trace } = require('../server/reports');
const url = require('../tv-host/reports-url');

const DAY = 24 * 60 * 60 * 1000;
const admin = { admin: { username: 'owner', passwordHash: 'x', role: 'admin' } };
const names = /owner|Example|192\.0\.2|[0-9a-f]{32}/i;

function reporting(options = {}) {
  const sent = [];
  let time = Date.parse('2026-12-27T10:00:00Z'), status = 204;
  const kiosk = createKiosk({ config: admin, now: () => time, reports: report => { sent.push(report); return status; }, ...options });
  if (options.crash) kiosk.storage.set('crash', options.crash);
  return { kiosk, sent, later: ms => { time += ms; }, answer: value => { status = value; } };
}

test('usage goes out once a day, without anything that tells kiosks apart', async () => {
  const { kiosk, sent, later } = reporting({ config: { ...admin, organization: 'Example Church',
    services: [{ id: 'a', name: 'Example', serviceId: '1', serviceTypeId: '2' }],
    nativeDisplays: [{ id: '1', name: 'Example lobby', tokenHash: 'a'.repeat(64) }] } });
  let host = kiosk.boot();
  await host.refresh();
  await host.refresh();
  assert.deepEqual(sent, [{ kind: 'usage', app: 'linux', version: '2026.8.5', system: 'test 1', runs: 0, language: 'en',
    displays: 1, planningCenter: false, cues: false, singleController: false }]);
  assert.doesNotMatch(JSON.stringify(sent), names);
  // A restart does not count the same day twice.
  host = kiosk.boot();
  await host.refresh();
  assert.equal(sent.length, 1);
  later(DAY);
  await host.refresh();
  assert.equal(sent.length, 2);
});

test('usage can be turned off, and nothing is sent before a kiosk is set up', async () => {
  const fresh = reporting({ config: undefined });
  const unset = fresh.kiosk.boot();
  await unset.refresh();
  assert.ok(setupToken(unset));
  assert.equal(fresh.sent.length, 0);

  const { kiosk, sent } = reporting();
  const host = kiosk.boot();
  assert.deepEqual((await host.local('state')).data.reports, { usage: true, crashes: false });
  assert.deepEqual((await host.local('reports', { usage: false })).data, { usage: false, crashes: false });
  await host.refresh();
  assert.equal(sent.length, 0);
  assert.equal((await host.local('reports', { usage: 'no' })).status, 400);
  assert.deepEqual((await kiosk.boot().local('state')).data.reports, { usage: false, crashes: false });
});

test('a failed report waits an hour and never disturbs the kiosk', async () => {
  const { kiosk, sent, later, answer } = reporting();
  answer(503);
  const host = kiosk.boot();
  await host.refresh();
  await host.refresh();
  assert.equal(sent.length, 1);
  answer(204);
  later(61 * 60 * 1000);
  await host.refresh();
  await host.refresh();
  assert.equal(sent.length, 2);
});

test('a crash is sent only when it happened after someone allowed it', async () => {
  const { kiosk, sent } = reporting({ crash: 'before' });
  let host = kiosk.boot();
  assert.equal(kiosk.storage.has('crash'), false, 'A crash nobody asked for is deleted at the start');
  await host.local('reports', { crashes: true, usage: false });
  await host.refresh();
  assert.equal(sent.length, 0);

  kiosk.storage.set('crash', 'after');
  host = kiosk.boot();
  await host.refresh();
  assert.deepEqual(sent, [{ kind: 'crash', app: 'linux', version: '2026.8.5', system: 'test 1', source: 'app', trace: 'after' }]);
  assert.equal(kiosk.storage.has('crash'), false);
  await host.refresh();
  assert.equal(sent.length, 1);

  kiosk.storage.set('crash', 'again');
  host = kiosk.boot();
  await host.local('reports', { crashes: false });
  await host.refresh();
  assert.equal(sent.length, 1);
  assert.equal(kiosk.storage.has('crash'), false);
});

test('a crash from the same run as the permission is not sent', async () => {
  const { kiosk, sent } = reporting();
  let host = kiosk.boot();
  // On Linux, the app goes on after a panic in the background.
  kiosk.storage.set('crash', 'before');
  await host.local('reports', { crashes: true, usage: false });
  assert.equal(kiosk.storage.has('crash'), false);
  kiosk.storage.set('crash', 'after');
  await host.local('reports', { crashes: true });
  assert.equal(kiosk.storage.has('crash'), true, 'Allowing it twice keeps a later crash');
  host = kiosk.boot();
  await host.refresh();
  assert.deepEqual(sent.map(report => report.trace), ['after']);
});

test('restarts do not lift the limit of five crash reports a day', async () => {
  const { kiosk, sent, later } = reporting({ config: { ...admin, reports: { usage: false, crashes: true } } });
  for (let i = 0; i < 7; i++) {
    kiosk.storage.set('crash', 'crash ' + i);
    await kiosk.boot().refresh();
  }
  assert.equal(sent.length, 5);
  later(DAY);
  await kiosk.boot().refresh();
  assert.equal(sent.length, 6);
});

test('a refused report does not hold up the next one', async () => {
  const { kiosk, sent, answer } = reporting({ crash: 'odd', config: { ...admin, reports: { crashes: true } } });
  answer(400);
  const host = kiosk.boot();
  await host.refresh();
  await host.refresh();
  assert.deepEqual(sent.map(report => report.kind), ['crash', 'usage']);
  assert.equal(kiosk.storage.has('crash'), false);
});

test('services count across restarts, up to what the receiver takes', () => {
  let config = { admin: {}, reports: { runs: 998 } }, broken = false;
  const { createReports } = require('../server/reports');
  const start = () => createReports({ api: { post() {} }, config: () => config, native: { info: () => ({}), clear() {} },
    save: changes => { if (broken) throw new Error('Disk full'); config = { ...config, ...changes }; } });
  start().loaded();
  assert.equal(config.reports.runs, 999);
  broken = true;
  start().loaded();
  broken = false;
  start().loaded();
  start().loaded();
  assert.equal(config.reports.runs, 1000);
});

test('only an administrator sees and changes the choice', async () => {
  const { kiosk } = reporting();
  const phone = kiosk.boot().phone();
  assert.equal((await phone('reports', { crashes: true })).status, 401);
  assert.equal(kiosk.config().reports, undefined);
  const { requireRole } = require('../server/auth');
  for (const role of ['operator', 'viewer']) {
    let status = 0;
    requireRole({ method: 'POST', path: '/reports', actor: { role } }, { status(code) { status = code; return this; }, json() {} }, () => { status = 200; });
    assert.equal(status, 403, role);
  }
});

test('the address for reports is the one that the receiver has', () => {
  const worker = fs.readFileSync(path.join(__dirname, '../cloudflare/reports/wrangler.jsonc'), 'utf8');
  assert.equal(url, `https://${/"pattern": "([^"]+)"/.exec(worker)[1]}/v1`);
});

test('a kiosk without an address for reports offers and asks nothing', async () => {
  const kiosk = createKiosk({ config: admin });
  const host = kiosk.boot();
  assert.equal((await host.local('state')).data.reports, undefined);
  assert.equal((await host.local('reports', { usage: false })).status, 404);
  assert.equal(kiosk.storage.has('reports.url'), false);
  kiosk.storage.set('crash', 'left');
  kiosk.boot();
  assert.equal(kiosk.storage.has('crash'), false);
});

test('an error keeps its place in the program and loses its message', () => {
  const error = new TypeError('Pastor Example at 10:30');
  error.stack = 'TypeError: Pastor Example at 10:30\n    at load (host.js:12:345)\n    at async host.js:1:2\n    at Object.run (/Users/example/host.js:7:8)';
  assert.equal(trace(error), 'TypeError\nload:12:345\n?:1:2\nObject.run:7:8');
  error.stack = 'load@host.js:12:345\n@host.js:1:2\nglobal code@host.js:3:4';
  assert.equal(trace(error), 'TypeError\nload:12:345\n?:1:2');
  const quoted = new TypeError('x\njane.doe@example.org:12\n    at Pastor (a:1:2)');
  assert.match(quoted.stack, /jane\.doe/);
  assert.doesNotMatch(trace(quoted), /jane|Pastor/);
  delete error.stack;
  error.stack = undefined;
  assert.equal(trace(error), 'TypeError');
});

test('Linux settings keep only known choices', () => {
  assert.equal(normalize({}).reports, undefined);
  assert.equal(normalize({ reports: { usage: 'false', crashes: 1, day: 'x', runs: 1001, crashDay: '2026-12-27', sent: 6, id: 'kiosk' } }).reports, undefined);
  const kept = { usage: false, crashes: true, day: '2026-12-27', runs: 3, crashDay: '2026-12-26', sent: 2 };
  assert.deepEqual(normalize({ reports: { ...kept, id: 'kiosk' } }).reports, kept);
});

test('the receiver stores only fields that match their rules', async () => {
  const worker = (await import('../cloudflare/reports/worker.mjs')).default;
  const usage = [], crashes = [], keys = [];
  let allowed = true;
  const env = { USAGE: { writeDataPoint: point => usage.push(point) }, CRASHES: { writeDataPoint: point => crashes.push(point) },
    LIMITER: { limit: async ({ key }) => { keys.push(key); return { success: allowed }; } } };
  async function send(body, { method = 'POST', route = '/v1', type = 'application/json', size } = {}) {
    const text = typeof body === 'string' ? body : JSON.stringify(body);
    const headers = { 'content-type': type, 'cf-connecting-ip': '192.0.2.9', 'content-length': size ?? String(Buffer.byteLength(text)) };
    return (await worker.fetch(new Request('https://reports.example.com' + route, { method, headers, ...(method === 'POST' && { body: text }) }), env)).status;
  }
  // What a kiosk really sends is what the receiver takes.
  const { kiosk, sent } = reporting({ crash: 'boom', config: { ...admin, reports: { crashes: true } } });
  await kiosk.boot().refresh();
  assert.deepEqual(sent.map(report => report.kind), ['crash', 'usage']);
  for (const report of sent) assert.equal(await send(report), 204);
  assert.deepEqual(usage, [{ indexes: ['linux'], blobs: ['linux', '2026.8.5', 'test 1', 'en'], doubles: [1, 0, 0, 0, 0, 0] }]);
  assert.deepEqual(crashes, [{ indexes: ['linux'], blobs: ['linux', '2026.8.5', 'test 1', 'app', 'boom'], doubles: [1] }]);
  assert.doesNotMatch(JSON.stringify([usage, crashes]), /192\.0\.2/);

  const [crash, good] = sent;
  for (const bad of [{}, null, [], 'text', '{', { ...good, app: 'other' }, { ...good, version: 'a b' }, { ...good, system: '<b>' }, { ...good, runs: -1 },
    { ...good, displays: 1.5 }, { ...good, cues: 1 }, { ...good, language: 'xx' }, { ...good, kind: 'other' }, { ...crash, trace: '' },
    { ...crash, trace: 'x'.repeat(8001) }, { ...crash, source: 'x' }]) assert.equal(await send(bad), 400, JSON.stringify(bad)?.slice(0, 80));
  assert.equal(await send(good, { route: '/' }), 404);
  assert.equal(await send(good, { method: 'GET' }), 405);
  assert.equal(await send(good, { type: 'text/plain' }), 415);
  assert.equal(await send(good, { size: '' }), 411);
  assert.equal(await send(good, { size: '12001' }), 413);
  allowed = false;
  assert.equal(await send(good), 429);
  assert.equal(usage.length + crashes.length, 2);
});

test('the receiver keeps no request logs', () => {
  const config = fs.readFileSync(path.join(__dirname, '../cloudflare/reports/wrangler.jsonc'), 'utf8');
  assert.match(config, /"observability": \{ "enabled": false \}/);
});
