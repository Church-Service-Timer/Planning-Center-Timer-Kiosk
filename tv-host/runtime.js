'use strict';

const { createHost } = require('./host');
const bridge = require('./native-bridge');

const read = name => bridge.call('read', { name });
const save = (name, value) => bridge.call('save', { name, value });
function formRequest(path, values) {
  return bridge.fetchJson('POST', `https://api.planningcenteronline.com/oauth/${path}`, {
    'Content-Type': 'application/x-www-form-urlencoded',
    'Accept': 'application/json',
    'User-Agent': 'planningcenter-timer-kiosk (https://github.com/Paperboypaddy/Planning-Center-Timer-Kiosk)',
  }, Object.entries(values).map(([key, value]) => `${encodeURIComponent(key)}=${encodeURIComponent(value)}`).join('&'));
}

// Test builds never reach the internet. Only they and the tests can change the
// address: the release apps never set either value.
function reporting() {
  const synthetic = !process.env.TV_HOST_RELEASE && bridge.call('qaPco', {}) === true;
  const changed = process.env.TV_HOST_RELEASE ? undefined : globalThis.TVNativeReportsUrl ?? (synthetic ? 'https://reports.invalid/v1' : undefined);
  const url = changed ?? require('./reports-url');
  if (!url) {
    // Nobody could allow a report, so what a crash left behind goes away.
    try { bridge.call('reportsClear', {}); } catch { /* The next start tries again. */ }
    return null;
  }
  let about;
  // The app allows this one address from now on. An app that cannot do that
  // sends no reports.
  try { about = bridge.call('reports', { url }); } catch { return null; }
  return { info: () => about, clear: () => bridge.call('reportsClear', {}), blocks: bridge.blocks(),
    // Without a fixed name, Android would add the model of the TV.
    send: async report => synthetic ? 204 : (await bridge.http({ method: 'POST', url,
      headers: { 'Content-Type': 'application/json', 'User-Agent': 'planningcenter-timer-kiosk' }, body: JSON.stringify(report) })).status };
}

function start() {
  const demo = globalThis.TVNativeDemo === true;
  const desktop = globalThis.TVNativeDesktop === true;
  // tv-host/build.js leaves this out of every other platform's bundle.
  const linux = process.env.TV_HOST_LINUX ? require('./linux').createLinux(bridge) : null;
  let demoConfig;
  const host = createHost({ demo, desktop, linux, reporting: demo ? null : reporting(), elapsedMs: bridge.elapsedMs,
    cueHttp: bridge.cueOutput(globalThis.TVNative), configPath: demo ? null : 'host',
    store: demo ? { load: () => demoConfig, save: config => { demoConfig = config; } } :
      { load: () => linux ? linux.normalize(read('host.config')) : read('host.config'), save: config => save('host.config', config) },
    credentials: demo ? { load: async () => null, save: async () => { throw new Error('Demo has no credentials'); }, clear: async () => {} } :
      { load: async () => read('host.oauth'), save: async value => save('host.oauth', value), clear: async () => bridge.call('remove', { name: 'host.oauth' }) },
    tokens: { exchange: values => formRequest('token', values), refresh: values => formRequest('token', values), revoke: values => formRequest('revoke', values) },
    randomToken: () => bridge.call('randomToken', {}),
    challenge: text => bridge.call('challenge', { text }),
    equal: (a, b) => bridge.call('equal', { a, b }),
    fingerprint: bridge.call('fingerprint', {}),
    fingerprintHex: () => bridge.call('fingerprintHex', {}),
    symbols: nonce => bridge.call('symbols', { nonce }),
  });
  // Every native platform adapter calls these from their dedicated host queue.
  globalThis.serviceTimerDispatch = async raw => JSON.stringify(await host.dispatch(JSON.parse(raw)));
  if (desktop) globalThis.serviceTimerDispatchLocal = async raw => JSON.stringify(await host.dispatchLocal(JSON.parse(raw)));
  globalThis.serviceTimerDisplay = raw => JSON.stringify(host.display(JSON.parse(raw)));
  globalThis.serviceTimerRefresh = async () => { await host.refresh(); return true; };
  if (host.cueTick || linux) globalThis.serviceTimerCueTick = () => { host.cueTick?.(); return true; };
  if (linux) {
    globalThis.serviceTimerTick = async () => { await host.tick(); return true; };
    globalThis.serviceTimerNetwork = async () => { await host.watch(); return true; };
  }
  if (demo) globalThis.serviceTimerDemoAction = async action => JSON.stringify(await host.demoAction(action));
}

start();
