// Price alert rules: the same crossing logic as ios/StockWidget/AlertRule.swift.
// A rule is one target price (step 0) or a ladder of levels every `step` from `low` to `high`.

export const QUIET_MS = 5 * 60 * 1000;
export const MAX_LEVELS = 2000;

export function isLadder(rule) {
  return rule.step > 0 && rule.high > rule.low;
}

/** Checks the fields a client sent; returns a clean rule or null. */
export function sanitize(input) {
  if (!input || typeof input !== 'object') return null;
  const { id, symbol, low, high, step, repeats, enabled } = input;
  if (typeof id !== 'string' || !/^[0-9A-Fa-f-]{8,64}$/.test(id)) return null;
  if (typeof symbol !== 'string' || !/^[A-Z0-9.^=-]{1,20}$/.test(symbol)) return null;
  if (![low, high, step].every((n) => typeof n === 'number' && Number.isFinite(n) && n >= 0)) return null;
  if (!(low > 0) || high < low) return null;
  if (step > 0 && high > low && Math.floor((high - low) / step + 1e-9) + 1 > MAX_LEVELS) return null;
  return { id, symbol, low, high, step, repeats: repeats === true, enabled: enabled !== false };
}

/**
 * Records `price` in `state` ({lastPrice, lastLevel, lastFired}) and returns
 * {level, rising} when the price crossed a level since the last check, else null.
 * When one move crosses several ladder levels the furthest one is reported.
 */
export function check(rule, state, price, now = Date.now()) {
  if (!rule.enabled) {
    state.lastPrice = undefined;
    return null;
  }
  const last = state.lastPrice;
  state.lastPrice = price;
  if (last === undefined || price === last) return null;
  const rising = price > last;
  let level = null;
  if (isLadder(rule)) {
    const { low, high, step } = rule;
    if (rising) {
      const k = Math.floor((Math.min(price, high) - low) / step + 1e-9);
      const candidate = low + k * step;
      if (k >= 0 && candidate > last && candidate <= price) level = candidate;
    } else {
      const k = Math.ceil((Math.max(price, low) - low) / step - 1e-9);
      const candidate = low + k * step;
      if (candidate <= high + step * 1e-9 && candidate < last && candidate >= price) level = candidate;
    }
  } else if (rising ? last < rule.low && rule.low <= price : price <= rule.low && rule.low < last) {
    level = rule.low;
  }
  if (level === null) return null;
  if (state.lastLevel === level && state.lastFired !== undefined && now - state.lastFired < QUIET_MS) return null;
  state.lastLevel = level;
  state.lastFired = now;
  return { level, rising };
}
