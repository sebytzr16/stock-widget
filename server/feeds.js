// Live price feeds. Crypto pairs that Coinbase lists come from its trade feed; everything else
// from Yahoo Finance's streaming feed. Each feed reconnects on its own.

const YAHOO_URL = 'wss://streamer.finance.yahoo.com/?version=2';
const COINBASE_URL = 'wss://ws-feed.exchange.coinbase.com';
const COINBASE_PRODUCTS = 'https://api.exchange.coinbase.com/products';

/** Reads field 1 (symbol) and field 2 (price, float32) of Yahoo's PricingData protobuf. */
export function decodeYahoo(bytes) {
  let i = 0;
  let symbol = null;
  let price = null;
  const varint = () => {
    let value = 0n;
    let shift = 0n;
    while (i < bytes.length && shift < 64n) {
      const b = bytes[i++];
      value |= BigInt(b & 0x7f) << shift;
      if ((b & 0x80) === 0) return value;
      shift += 7n;
    }
    return null;
  };
  while (i < bytes.length) {
    const tag = varint();
    if (tag === null) return null;
    const field = Number(tag >> 3n);
    switch (Number(tag & 7n)) {
      case 0:
        if (varint() === null) return null;
        break;
      case 1:
        i += 8;
        break;
      case 2: {
        const length = varint();
        if (length === null || Number(length) > bytes.length - i) return null;
        if (field === 1) symbol = Buffer.from(bytes.subarray(i, i + Number(length))).toString('utf8');
        i += Number(length);
        break;
      }
      case 5:
        if (i + 4 > bytes.length) return null;
        if (field === 2) price = Buffer.from(bytes.subarray(i, i + 4)).readFloatLE(0);
        i += 4;
        break;
      default:
        return null;
    }
  }
  if (!symbol || price === null || !Number.isFinite(price) || price <= 0) return null;
  // Shortest float32 text, so 59831.97 doesn't become 59831.96875.
  return { symbol, price: Number(Math.fround(price).toPrecision(7)) };
}

export function parseYahoo(text) {
  let payload = text;
  if (text.startsWith('{')) {
    try {
      payload = JSON.parse(text).message;
    } catch {
      return null;
    }
    if (typeof payload !== 'string') return null;
  }
  return decodeYahoo(Buffer.from(payload, 'base64'));
}

export function parseCoinbase(text) {
  try {
    const json = JSON.parse(text);
    const price = Number(json.price);
    if (json.type !== 'ticker' || typeof json.product_id !== 'string' || !(price > 0)) return null;
    return { symbol: json.product_id, price };
  } catch {
    return null;
  }
}

let coinbaseProducts = null;
let coinbaseFetched = 0;

/** The subset of `symbols` that Coinbase trades. Cached for an hour; empty if Coinbase is unreachable. */
export async function coinbaseSupported(symbols) {
  const candidates = symbols.filter((s) => /^[A-Z0-9]+-(USD|EUR|GBP)$/.test(s));
  if (candidates.length === 0) return [];
  if (!coinbaseProducts || Date.now() - coinbaseFetched > 3600_000) {
    try {
      const response = await fetch(COINBASE_PRODUCTS, { headers: { 'User-Agent': 'stock-widget-alerts' } });
      if (!response.ok) throw new Error(`HTTP ${response.status}`);
      coinbaseProducts = new Set((await response.json()).map((p) => p.id));
      coinbaseFetched = Date.now();
    } catch (error) {
      console.error('coinbase products:', error.message);
      return coinbaseProducts ? candidates.filter((s) => coinbaseProducts.has(s)) : [];
    }
  }
  return candidates.filter((s) => coinbaseProducts.has(s));
}

/**
 * One reconnecting WebSocket. `subscribe(symbols)` returns the message to send;
 * `setSymbols` changes what is watched (reconnecting if it changed).
 */
class Feed {
  constructor(name, url, subscribe, parse, onTick) {
    Object.assign(this, { name, url, subscribe, parse, onTick });
    this.symbols = [];
    this.socket = null;
    this.timer = null;
    this.lastMessage = 0;
  }

  setSymbols(symbols) {
    const next = [...new Set(symbols)].sort();
    if (next.join() === this.symbols.join()) return;
    this.symbols = next;
    this.reconnect();
  }

  reconnect() {
    clearTimeout(this.timer);
    if (this.socket) {
      this.socket.onclose = null;
      this.socket.close();
      this.socket = null;
    }
    if (this.symbols.length === 0) return;
    const socket = new WebSocket(this.url);
    this.socket = socket;
    socket.onopen = () => {
      this.lastMessage = Date.now();
      socket.send(JSON.stringify(this.subscribe(this.symbols)));
      console.log(`${this.name}: watching ${this.symbols.length} symbols`);
    };
    socket.onmessage = (event) => {
      this.lastMessage = Date.now();
      const tick = this.parse(typeof event.data === 'string' ? event.data : Buffer.from(event.data).toString('utf8'));
      if (tick) this.onTick(tick.symbol, tick.price);
    };
    socket.onerror = () => {};
    socket.onclose = () => {
      if (this.socket !== socket) return;
      this.socket = null;
      this.timer = setTimeout(() => this.reconnect(), 2000);
    };
  }

  /** Reconnects a socket that has gone quiet without closing. */
  checkStale(maxQuietMs) {
    if (this.socket && this.socket.readyState === WebSocket.OPEN && Date.now() - this.lastMessage > maxQuietMs) {
      console.log(`${this.name}: no data for ${Math.round(maxQuietMs / 1000)}s, reconnecting`);
      this.reconnect();
    }
  }
}

export function createFeeds(onTick) {
  const yahoo = new Feed('yahoo', YAHOO_URL, (symbols) => ({ subscribe: symbols }), parseYahoo,
    (symbol, price) => onTick(symbol, price, 'yahoo'));
  const coinbase = new Feed('coinbase', COINBASE_URL,
    (symbols) => ({ type: 'subscribe', product_ids: symbols, channels: ['ticker', 'heartbeat'] }), parseCoinbase,
    (symbol, price) => onTick(symbol, price, 'coinbase'));
  // Coinbase sends heartbeats every second; Yahoo is silent when markets are closed.
  setInterval(() => coinbase.checkStale(30_000), 10_000).unref();
  setInterval(() => yahoo.checkStale(15 * 60_000), 60_000).unref();

  return {
    /** Routes each symbol to one feed, so a rule only ever compares prices from the same source. */
    async watch(symbols) {
      const crypto = new Set(await coinbaseSupported(symbols));
      coinbase.setSymbols(symbols.filter((s) => crypto.has(s)));
      yahoo.setSymbols(symbols.filter((s) => !crypto.has(s)));
    },
  };
}
