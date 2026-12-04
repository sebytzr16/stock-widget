# Stock Widget alert server

Watches live prices for the alerts each phone has registered and sends a push through Apple the moment
a price crosses a level. It exists because iOS will not let the app watch prices while it is closed.

No dependencies. Needs Node 22 or newer.

## Run

```sh
ALERT_SECRET=<at least 16 random characters> \
APNS_KEY_PATH=/path/to/AuthKey_XXXXXXXXXX.p8 \
APNS_KEY_ID=XXXXXXXXXX \
APNS_TEAM_ID=<your Apple team id> \
APNS_TOPIC=<the app's bundle identifier> \
node server.js
```

- `PORT` defaults to 8787 and `DATA_FILE` to `./data/devices.json`.
- Without the four `APNS_` values the server logs each notification instead of sending it, which is
  enough to try it out.
- The `.p8` key comes from the Apple developer portal (Keys → Apple Push Notifications service). Keep
  it and `ALERT_SECRET` out of the repository.

In the app, open Alerts → Alert server and enter the server's address and the secret. Use HTTPS for
anything not on your own network; put the server behind a reverse proxy that terminates TLS.

## What it stores

For each device: its push token, whether it is a development build, its price alerts, and the last
price seen for each alert. Nothing else, and nothing about who the user is. A device whose token Apple
reports as gone is deleted.

## API

Every `/v1` request needs `Authorization: Bearer <ALERT_SECRET>`.

- `PUT /v1/devices/<token>` with `{ "sandbox": bool, "alerts": [rule] }` replaces that device's alerts
  and returns `{ "disabled": [rule ids] }`, the one-shot alerts that already fired.
- `DELETE /v1/devices/<token>` removes the device.
- `GET /health` returns `{ "ok": true, "push": bool }`.

A rule is `{ id, symbol, low, high, step, repeats, enabled }`: one target price when `step` is 0, or a
ladder of levels every `step` from `low` to `high`. The crossing logic in `rules.js` mirrors
`ios/StockWidget/AlertRule.swift`; `npm test` checks both against the same cases.

## Price sources

Crypto pairs that Coinbase lists use its public trade feed; everything else uses Yahoo Finance's
streaming feed. Both are unofficial for this purpose and can change without notice. A symbol is only
ever compared against prices from one source.
