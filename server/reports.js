'use strict';

// Anonymous usage and crash reports. docs/REPORTS.md lists every field and
// must change with this file. A report never holds a name, a service, an
// account, a network address or anything that recognizes a kiosk again.
const HOUR = 60 * 60 * 1000;
const PER_DAY = 5;
// The receiver takes no higher count of services.
const MOST_RUNS = 1000;

// Where in the program an error happened. Its message stays here, because it
// can quote data. V8 puts it at the start of the stack. JavaScriptCore writes
// name@file:1:2, the others "at name (file:1:2)".
function trace(error) {
  const frames = [];
  for (const line of String(error.stack || '').replace(String(error.message), '').split('\n')) {
    const frame = /^\s*at (?:async )?(?:([\w$.<>]+) \()?[^()]*?:(\d+)(?::(\d+))?\)?$/.exec(line) || /^([\w$.<>]*)@.*?:(\d+)(?::(\d+))?$/.exec(line);
    if (frame) frames.push(`${frame[1] || '?'}:${frame[2]}:${frame[3] || 0}`);
  }
  return [error.name, ...frames.slice(0, 20)].join('\n');
}

// send(report) resolves to the HTTP status of the answer. native.info()
// describes the app and holds what an earlier crash left behind. The counts are
// part of the settings, because many kiosks are switched off after each service.
function createReports({ api, config, save, native, send, facts, ready = () => true, now = Date.now, elapsedMs = now }) {
  const { app, version, system, crash } = native.info();
  const about = { app, version, system };
  const settings = () => ({ usage: config().reports?.usage !== false, crashes: config().reports?.crashes === true });
  const update = changes => save({ reports: { ...config().reports, ...changes } });
  const runs = () => config().reports?.runs || 0;
  let waiting = [], retryAt = 0, busy = false;

  function forget() {
    waiting = [];
    try { native.clear(); } catch { /* The next start tries again. */ }
  }
  // A report that the receiver refuses would be refused again. It counts as
  // done, so that it does not hold up the next ones.
  async function deliver(report) {
    const status = await send({ ...report, ...about });
    if (![204, 400, 413].includes(status)) throw new Error('Not sent');
  }
  // Nothing from before someone allowed crash reports is ever sent.
  if (!settings().crashes) forget();
  else if (crash) waiting.push({ source: 'app', trace: String(crash).slice(0, 8000), stored: true });

  api.post('/api/reports', (req, res) => {
    const { usage, crashes } = req.body || {};
    if ([usage, crashes].some(value => value !== undefined && typeof value !== 'boolean')) {
      return res.status(400).json({ error: 'Choose on or off.' });
    }
    const allowed = settings().crashes;
    update({ ...(usage !== undefined && { usage }), ...(crashes !== undefined && { crashes }), ...(usage === false && { runs: 0 }) });
    if (!allowed || !settings().crashes) forget();
    res.json(settings());
  });

  return {
    settings,
    loaded() {
      if (!settings().usage || runs() >= MOST_RUNS) return;
      try { update({ runs: runs() + 1 }); } catch { /* A count is never worth a failed timer. */ }
    },
    // Only mistakes in the program. A lost connection is not a crash.
    failed(error) {
      if (!settings().crashes || !['TypeError', 'ReferenceError', 'RangeError'].includes(error?.name)) return;
      const text = trace(error);
      if (waiting.length < PER_DAY && !waiting.some(report => report.trace === text)) waiting.push({ source: 'host', trace: text });
    },
    async run() {
      if (busy || !config().admin || !ready() || elapsedMs() < retryAt) return;
      busy = true;
      try {
        const day = new Date(now()).toISOString().slice(0, 10);
        const sent = () => config().reports?.crashDay === day ? config().reports.sent || 0 : 0;
        while (waiting.length && sent() < PER_DAY && settings().crashes) {
          const report = waiting[0];
          await deliver({ kind: 'crash', source: report.source, trace: report.trace });
          update({ crashDay: day, sent: sent() + 1 });
          if (report.stored) native.clear();
          waiting = waiting.filter(other => other !== report);
        }
        if (settings().usage && config().reports?.day !== day) {
          const counted = runs();
          await deliver({ kind: 'usage', runs: counted, ...facts() });
          update({ day, runs: Math.max(0, runs() - counted) });
        }
      } catch { retryAt = elapsedMs() + HOUR; }
      finally { busy = false; }
    },
  };
}

module.exports = { createReports, trace };
