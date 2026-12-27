// Receives anonymous usage and crash reports from kiosks. Every field has to
// match its rule below, and nothing about the sender is stored or logged.
// docs/REPORTS.md explains the fields and how to read them.
const LIMIT = 12_000;
const APPS = ['linux', 'windows', 'mac', 'appletv', 'androidtv'];
const count = (value, most) => Number.isInteger(value) && value >= 0 && value <= most;
const reply = status => new Response(null, { status, headers: { 'Cache-Control': 'no-store' } });

function about({ app, version, system }) {
  if (!APPS.includes(app) || typeof version !== 'string' || !/^[\w.+-]{1,32}$/.test(version) ||
      typeof system !== 'string' || !/^[\w .-]{1,40}$/.test(system)) return null;
  return [app, version, system];
}

function store(report, env) {
  const who = about(report);
  if (!who) return false;
  if (report.kind === 'usage') {
    const flags = [report.planningCenter, report.cues, report.singleController];
    if (!['en', 'es'].includes(report.language) || !count(report.runs, 1000) || !count(report.displays, 20) ||
        flags.some(flag => typeof flag !== 'boolean')) return false;
    env.USAGE.writeDataPoint({ indexes: [report.app], blobs: [...who, report.language], doubles: [1, report.runs, report.displays, ...flags.map(Number)] });
    return true;
  }
  if (report.kind === 'crash') {
    if (!['app', 'host'].includes(report.source) || typeof report.trace !== 'string' || !report.trace.trim() || report.trace.length > 8000) return false;
    env.CRASHES.writeDataPoint({ indexes: [report.app], blobs: [...who, report.source, report.trace], doubles: [1] });
    return true;
  }
  return false;
}

export default {
  async fetch(request, env) {
    if (new URL(request.url).pathname !== '/v1') return reply(404);
    if (request.method !== 'POST') return reply(405);
    if (!/^application\/json(?:\s*;|$)/i.test(request.headers.get('content-type') || '')) return reply(415);
    // The body is only read once its size is known to be small.
    const size = Number(request.headers.get('content-length') || NaN);
    if (!(size > 0)) return reply(411);
    if (size > LIMIT) return reply(413);
    // The address is a key in Cloudflare's memory for a minute, and no more.
    const { success } = await env.LIMITER.limit({ key: request.headers.get('cf-connecting-ip') || 'unknown' });
    if (!success) return reply(429);
    let report;
    try { report = JSON.parse(await request.text()); } catch { return reply(400); }
    if (!report || typeof report !== 'object' || !store(report, env)) return reply(400);
    return reply(204);
  },
};
