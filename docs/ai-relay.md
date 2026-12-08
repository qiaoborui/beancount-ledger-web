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
GET /v1/attest/challenge        a one-time challenge for App Attest (5 minutes)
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
- **App Attest.** Once per install the App attests a new key with
  `DCAppAttestService` over a relay challenge and sends it to `/v1/session`.
  The relay checks it as Apple describes (chain to Apple App Attestation Root
  CA, nonce = SHA-256(authData ‖ SHA-256(challenge)), key id = SHA-256 of the
  public key, app id hash for `RELAY_APP_ID`, counter 0, the production
  environment unless `RELAY_ATTEST_DEVELOPMENT=true`, credential id) and
  answers with a **grant**: a 180-day token for `att:<key id>`, signed with
  its own derived secret so it never works as a chat token. The App keeps it
  in the keychain and sends it with every session; the free tier is then keyed
  by the attested key. Where App Attest is unavailable (simulator, some
  devices) the App falls back to its device id, which
  `RELAY_ATTEST_REQUIRED=true` refuses (on in production since 2026-12-08;
  every release from v0.2.10 attests). A first attestation that failed is
  tried again whenever the App comes to the front.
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
| `RELAY_APP_ID` | `6YJVKL5GXV.com.qiaoborui.ledger` | team id and bundle id App Attest keys must belong to |
| `RELAY_ATTEST` | on | `off` turns App Attest off |
| `RELAY_ATTEST_DEVELOPMENT` | off | `true` also accepts keys from builds installed by Xcode |
| `RELAY_ATTEST_REQUIRED` | off | `true` refuses free-tier sessions without an attested key; turn on after checking real devices attest |
| `RELAY_FREE_SESSIONS_PER_IP` | `5` | new free-tier devices one address may open per hour; `0` turns it off |
| `RELAY_TRUST_PROXY` | off | `true` behind a proxy that sets `X-Forwarded-For` (Cloud Run) |
| `PORT` | `8080` | |
| `DEEPSEEK_BASE_URL` | `https://api.deepseek.com` | tests point it elsewhere |

The App also sells a one-time 买断 (`com.qiaoborui.ledger.assistant.lifetime`)
that unlocks the assistant with the user's own API key. It is not a pro
product: leave it out of `RELAY_PRO_PRODUCTS`, and the App never sends its
transaction here, so a 买断 gets the free allowance only; the monthly pro
allowance belongs to the subscriptions. The free allowance doubles as the
trial for users who bought nothing.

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
  does not stop one spread over many addresses. App Attest closes that with
  `RELAY_ATTEST_REQUIRED=true`. Reinstalling keeps the grant (the keychain
  outlives the App); erasing the device attests a new key, and DeviceCheck's
  two bits would be the next step against that.
- **Overspend.** Up to three requests per subject can run past the remaining
  allowance; each is charged in full.

Tests: `go test ./cmd/ledger-ai-relay` (CI does not plan `server/cmd/`, so run
them by hand). `RELAY_TEST_DATABASE_URL` points `TestPostgresSpend` at a
throwaway Postgres; without it that test is skipped.
