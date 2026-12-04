// Stock Widget alert server: watches live prices for every registered device's alerts and sends
// a push notification the moment a price crosses a level. No dependencies; needs Node 22 or newer.
//
//   PUT    /v1/devices/<apns token>   { sandbox: bool, alerts: [rule...] }  -> { disabled: [rule ids] }
//   DELETE /v1/devices/<apns token>
//   GET    /health
//
// Every /v1 request needs "Authorization: Bearer <ALERT_SECRET>".
import { timingSafeEqual } from 'node:crypto';
import { mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import http from 'node:http';
import { dirname } from 'node:path';
import { createApns } from './apns.js';
import { createFeeds } from './feeds.js';
import { check, isLadder, sanitize } from './rules.js';

const PORT = Number(process.env.PORT || 8787);
const SECRET = process.env.ALERT_SECRET || '';
const DATA_FILE = process.env.DATA_FILE || new URL('./data/devices.json', import.meta.url).pathname;
const MAX_ALERTS = 200;
const MAX_DEVICES = 1000;

if (SECRET.length < 16) {
  console.error('Set ALERT_SECRET to a random string of at least 16 characters.');
  process.exit(1);
}

const apns = createApns({
  keyPath: process.env.APNS_KEY_PATH,
  keyId: process.env.APNS_KEY_ID,
  teamId: process.env.APNS_TEAM_ID,
  topic: process.env.APNS_TOPIC,
});

// token -> { sandbox, rules: [rule], state: { ruleId: {lastPrice, lastLevel, lastFired} }, spent: [ruleId] }
// `spent` holds one-shot rules that already fired, so a later sync can't switch them back on.
let devices = {};
try {
  devices = JSON.parse(readFileSync(DATA_FILE, 'utf8'));
} catch (error) {
  if (error.code !== 'ENOENT') console.error('could not read saved devices:', error.message);
}

let saveTimer = null;
function save() {
  if (saveTimer) return;
  saveTimer = setTimeout(() => {
    saveTimer = null;
    try {
      mkdirSync(dirname(DATA_FILE), { recursive: true });
      writeFileSync(`${DATA_FILE}.tmp`, JSON.stringify(devices));
      renameSync(`${DATA_FILE}.tmp`, DATA_FILE);
    } catch (error) {
      console.error('could not save devices:', error.message);
    }
  }, 1000);
}

const format = (n) => n.toLocaleString('en-US', { maximumFractionDigits: 4 });
const formatPrice = (n) => n.toLocaleString('en-US', { minimumFractionDigits: Math.abs(n) < 1 ? 4 : 2, maximumFractionDigits: Math.abs(n) < 1 ? 4 : 2 });

async function notify(token, device, rule, hit, price) {
  const spent = !isLadder(rule) && !rule.repeats;
  const result = await apns.send({ token, sandbox: device.sandbox }, {
    aps: {
      alert: {
        title: `${rule.symbol} ${hit.rising ? 'rose above' : 'fell below'} ${format(hit.level)}`,
        body: `Now ${formatPrice(price)}`,
      },
      sound: 'default',
      'thread-id': rule.symbol,
    },
    symbol: rule.symbol,
    ruleId: rule.id,
    spent,
  });
  if (result === 'gone' && devices[token] === device) {
    delete devices[token];
    save();
    refreshFeeds();
  }
}

function onTick(symbol, price) {
  const now = Date.now();
  for (const [token, device] of Object.entries(devices)) {
    for (const rule of device.rules) {
      if (rule.symbol !== symbol || !rule.enabled) continue;
      const state = (device.state[rule.id] ??= {});
      const hit = check(rule, state, price, now);
      if (!hit) continue;
      if (!isLadder(rule) && !rule.repeats) {
        rule.enabled = false;
        device.spent.push(rule.id);
      }
      save();
      notify(token, device, rule, hit, price);
    }
  }
}

const feeds = createFeeds(onTick);
function refreshFeeds() {
  const symbols = new Set();
  for (const device of Object.values(devices)) {
    for (const rule of device.rules) if (rule.enabled) symbols.add(rule.symbol);
  }
  feeds.watch([...symbols]).catch((error) => console.error('feeds:', error.message));
}

function authorized(request) {
  const given = Buffer.from(request.headers.authorization || '');
  const wanted = Buffer.from(`Bearer ${SECRET}`);
  return given.length === wanted.length && timingSafeEqual(given, wanted);
}

function readBody(request) {
  return new Promise((resolve, reject) => {
    let size = 0;
    const chunks = [];
    request.on('data', (chunk) => {
      size += chunk.length;
      if (size > 256 * 1024) {
        reject(new Error('too large'));
        request.destroy();
      } else {
        chunks.push(chunk);
      }
    });
    request.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
    request.on('error', reject);
  });
}

function reply(response, status, body) {
  response.writeHead(status, { 'content-type': 'application/json' });
  response.end(JSON.stringify(body));
}

const server = http.createServer(async (request, response) => {
  try {
    const url = new URL(request.url, 'http://localhost');
    if (request.method === 'GET' && url.pathname === '/health') {
      return reply(response, 200, { ok: true, push: apns.configured });
    }
    const match = url.pathname.match(/^\/v1\/devices\/([0-9a-f]{32,200})$/);
    if (!match) return reply(response, 404, { error: 'not found' });
    if (!authorized(request)) return reply(response, 401, { error: 'unauthorized' });
    const token = match[1];

    if (request.method === 'DELETE') {
      delete devices[token];
      save();
      refreshFeeds();
      return reply(response, 200, { ok: true });
    }
    if (request.method !== 'PUT') return reply(response, 405, { error: 'method not allowed' });

    let body;
    try {
      body = JSON.parse(await readBody(request));
    } catch {
      return reply(response, 400, { error: 'invalid JSON' });
    }
    if (!Array.isArray(body.alerts) || body.alerts.length > MAX_ALERTS) return reply(response, 400, { error: 'invalid alerts' });
    const rules = body.alerts.map(sanitize);
    if (rules.includes(null)) return reply(response, 400, { error: 'invalid alert' });
    if (!devices[token] && Object.keys(devices).length >= MAX_DEVICES) return reply(response, 507, { error: 'too many devices' });

    const previous = devices[token] ?? { rules: [], state: {}, spent: [] };
    const known = new Set(rules.map((rule) => rule.id));
    const spent = previous.spent.filter((id) => known.has(id));
    const state = {};
    for (const rule of rules) {
      if (spent.includes(rule.id)) rule.enabled = false;
      const old = previous.rules.find((r) => r.id === rule.id);
      // Keep the last seen price only if the rule itself didn't change.
      const same = old && ['symbol', 'low', 'high', 'step'].every((k) => old[k] === rule[k]);
      if (same && previous.state[rule.id]) state[rule.id] = previous.state[rule.id];
    }
    devices[token] = { sandbox: body.sandbox === true, rules, state, spent };
    save();
    refreshFeeds();
    return reply(response, 200, { disabled: spent });
  } catch (error) {
    console.error('request failed:', error.message);
    if (!response.headersSent) reply(response, 500, { error: 'server error' });
  }
});

server.listen(PORT, () => {
  console.log(`alert server listening on :${PORT}, ${Object.keys(devices).length} devices`);
  refreshFeeds();
});
