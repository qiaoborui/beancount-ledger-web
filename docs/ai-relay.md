# Built-in model service (ledger-ai-relay)

The App's 内置 model provider: DeepSeek's official models, reached without the
user bringing an API key. The agent loop still runs on the phone
(`server/mobileagent`); only the model calls go through this relay, which holds
the DeepSeek key and meters each user's monthly allowance.

```
App (PiG loop, provider "builtin")
  ├─ POST /v1/session          StoreKit 2 signed transaction, or a device id
  │    ← token (≤ 1 h, never past the subscription's expiry) + allowance
  └─ POST /v1/chat/completions  Bearer <token>, OpenAI wire format
       → api.deepseek.com/chat/completions with the relay's key
       ← streamed as received; the reported usage is charged
GET /v1/usage                   the caller's tier, limit, spend, reset date
GET /healthz
```

## Behaviour

- **Subscription check.** A StoreKit 2 transaction JWS is verified offline:
  ES256, a three-certificate `x5c` chain to Apple Root CA - G3 (embedded,
  SHA-256 `63:34:3A:BF:…:3E:91:79`), Apple's marker extensions on the leaf and
  intermediate, the App's bundle id, and the Production environment unless
  `RELAY_SANDBOX=true`. A current, unrevoked transaction for a product in
  `RELAY_PRO_PRODUCTS` gets the pro tier, keyed by `originalTransactionId`, so
  it follows the subscriber across devices. Anything else gets the free tier,
  keyed by the device id the App sends. A JWS that does not verify is refused.
- **Allowance.** Each tier has a monthly upstream budget in USD
  (`RELAY_FREE_MONTHLY_USD`, `RELAY_PRO_MONTHLY_USD`), reset on the first of
  each month (UTC). Cost is computed from DeepSeek's reported usage at the
  prices in PiG's catalog (uncached input, cache hits and output priced
  separately). A spent allowance answers HTTP 402 with code `quota_exceeded`.
  A stream that ends without a usage report is charged an estimate (about three
  bytes per token of request and reply), so breaking a stream off is not free.
  The upstream call is not cancelled when the client hangs up, so its usage is
  still known.
- **What passes through.** Only the models in PiG's `deepseek` catalog are
  served. The request body is forwarded as the App sent it, with
  `stream_options.include_usage` forced on for streams. No client header is
  forwarded. Upstream errors pass through unchanged and cost nothing.
- **Privacy.** Request and response bodies are never logged or stored. The only
  data kept is subject → micro-USD spent that month: the `relay_spend` table
  (month, subject, micros) when `RELAY_DATABASE_URL` is set, otherwise
  `spend-YYYY-MM.json` under `RELAY_DATA_DIR`. Subjects are `sub:<originalTransactionId>` or
  `dev:<device id>`.
- **Limits.** At most 3 requests in flight per subject; a request body of at
  most 16 MB.

## Configuration

| Variable | Default | |
| --- | --- | --- |
| `DEEPSEEK_API_KEY` | — | required |
| `RELAY_TOKEN_SECRET` | — | required, ≥ 32 bytes; rotating it signs everyone out for at most an hour |
| `RELAY_PRO_PRODUCTS` | none | comma-separated subscription product ids |
| `RELAY_BUNDLE_ID` | `com.qiaoborui.ledger` | |
| `RELAY_FREE_MONTHLY_USD` | `0.20` | placeholder until costs are measured |
| `RELAY_PRO_MONTHLY_USD` | `3.00` | placeholder until costs are measured |
| `RELAY_SANDBOX` | off | `true` for TestFlight and App Review builds |
| `RELAY_DATABASE_URL` | none | Postgres for spend; required for more than one instance or an ephemeral disk (Cloud Run). The table is created on start |
| `RELAY_DATA_DIR` | `relay-data` (`/data` in the image) | without a database; must be persistent |
| `RELAY_FREE_SESSIONS_PER_IP` | `5` | new free-tier devices one address may open per hour; `0` turns it off |
| `RELAY_TRUST_PROXY` | off | `true` behind a proxy that sets `X-Forwarded-For` (Cloud Run) |
| `PORT` | `8080` | |
| `DEEPSEEK_BASE_URL` | `https://api.deepseek.com` | tests point it elsewhere |

App Review tests with sandbox purchases, so the relay that review reaches must
run with `RELAY_SANDBOX=true`.

```bash
docker build -f docker/ai-relay.Dockerfile -t ledger-ai-relay .
docker run -p 8080:8080 -v relay-data:/data \
  -e DEEPSEEK_API_KEY=… -e RELAY_TOKEN_SECRET=… -e RELAY_PRO_PRODUCTS=… ledger-ai-relay
```

## Known limits (first version)

- **Spend without a database** lives in a local file: one instance on a
  persistent disk only. Set `RELAY_DATABASE_URL` otherwise; each charge is one
  atomic upsert, so instances never lose one.
- **Free tier abuse.** The free tier trusts the device id the App sends. Each
  address may open free sessions for at most `RELAY_FREE_SESSIONS_PER_IP` new
  devices an hour (a device refreshing its token does not count; subscribers
  are never limited), kept per instance in memory. That slows a script but
  does not stop one spread over many addresses: App Attest (or DeviceCheck's
  two bits) should gate `/v1/session` before the free tier is generous.
- **Overspend.** Up to three requests per subject can run past the remaining
  allowance; each is charged in full.

Tests: `go test ./cmd/ledger-ai-relay` (CI does not plan `server/cmd/`, so run
them by hand). `RELAY_TEST_DATABASE_URL` points `TestPostgresSpend` at a
throwaway Postgres; without it that test is skipped.
