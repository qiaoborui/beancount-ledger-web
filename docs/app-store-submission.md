# App Store submission checklist

What is left between `main` and a first App Store release, in order. The code
side is done (see `docs/plans/20261203-app-store-launch.md`); everything here
needs the maintainer's accounts, money or decisions. Overseas storefronts first;
mainland China waits for ICP and generative-AI filing.

## 1. Accounts and agreements (App Store Connect)

- [ ] Paid Applications agreement accepted, tax forms and bank account filled
      in (Business → Agreements). Subscriptions cannot be sold before this.
- [ ] App record for bundle id `com.qiaoborui.ledger` (team `6YJVKL5GXV`), SKU
      of your choice, primary language English (Chinese Simplified added).

## 2. Name

Decided: **BeanPilot** (home-screen name, in English and Chinese; the widgets
and the share extension are "BeanPilot Widgets" and "Save to BeanPilot").
It replaces "Bean Ledger", which App Store Connect refused in English: a US app
already holds that exact name, and a Finance app "BeanLedger" for Beancount sits
next to it. "Ledger" alone would not pass trademark review (hardware wallet
brand).

- Store names in App Store Connect: 中文 "BeanPilot：AI 自动记账", English
  "BeanPilot: AI Bookkeeping" (30 characters at most; the store name can differ
  from the home-screen name). Both were accepted when written. Nothing named
  "BeanPilot" was found on the US or China App Store.
- [ ] Check the trademark register for "BeanPilot" in the storefronts you sell
      in. BEANBOT, LLC holds a registration for accounting software; it is a
      different word, but it shares the "Bean" start in the same field.
- The subtitle (30 characters) says what the agent does: 说一句话，助手替你记账 /
  "Tell the agent, it books it".

## 3. Subscriptions

- [ ] Subscription group **BeanPilot Pro** with two auto-renewable products whose
      ids are exactly the App's: `com.qiaoborui.ledger.pro.monthly` (1 month)
      and `com.qiaoborui.ledger.pro.yearly` (1 year). Display name and
      description in English and Chinese (the local `Supporting/Ledger.storekit`
      has wording to copy).
- [ ] Prices: decide after measuring cost (section 6). A starting point:
      monthly USD 2.99, yearly USD 24.99, with the relay's
      `RELAY_PRO_MONTHLY_USD` set so DeepSeek cost stays well under the net
      price (Apple keeps 15% under the Small Business Program).
- [ ] Review screenshot of the subscription page (模型与密钥 with 内置 chosen).

## 4. Deploy the relay

`docs/ai-relay.md` has every setting. Cloud Run example:

```bash
gcloud run deploy ledger-ai-relay --source . --region <region> \
  --set-env-vars RELAY_PRO_PRODUCTS=com.qiaoborui.ledger.pro.monthly,com.qiaoborui.ledger.pro.yearly \
  --set-env-vars RELAY_TRUST_PROXY=true,RELAY_SANDBOX=true \
  --set-secrets DEEPSEEK_API_KEY=deepseek-key:latest,RELAY_TOKEN_SECRET=relay-token-secret:latest,RELAY_DATABASE_URL=relay-db-url:latest
```

(`--source .` with `docker/ai-relay.Dockerfile`; or build the image and
`--image`.)

- [ ] A DeepSeek account with a funded API key.
- [ ] Postgres for `RELAY_DATABASE_URL` (any managed one; the relay creates its
      table).
- [ ] `RELAY_SANDBOX=true` while TestFlight and App Review use sandbox
      purchases. Production and sandbox transactions both verify then; turn it
      off only if you run a separate review relay.
- [ ] `curl https://<relay>/healthz` answers `ok`.

## 5. Build against the relay

- [ ] Repository variable `LEDGER_AI_RELAY_URL` = `https://<relay>/v1`
      (Settings → Secrets and variables → Actions → Variables).
- [ ] Repository variable `TESTFLIGHT_UPLOAD` = `true` (already used).
- [ ] Release tag per `.agents/skills/ios-release/SKILL.md`; the TestFlight
      upload is the App Store build.

## 6. Measure cost before pricing

From TestFlight with your own use for a week: the relay's `relay_spend` table
gives micro-USD per subject per month. Set `RELAY_FREE_MONTHLY_USD` (default
0.20) so a new user can finish AI 开账 and a few questions, and
`RELAY_PRO_MONTHLY_USD` (default 3.00) from the price minus Apple's share and
a margin.

## 7. App Privacy (must match `PrivacyInfo.xcprivacy`)

Data collected, none **used for tracking**:

| Type | Linked to the user | Purposes | Why |
| --- | --- | --- | --- |
| Device ID | yes | App Functionality, Analytics | the allowance is keyed by a random install id (or App Attest key id), which the relay links to the install's subscription and usage |
| Purchase History | yes | App Functionality, Analytics | the relay checks the subscription transaction; App Store Server Notifications (purchase, renewal, refund, …) carry the install id as `appAccountToken` |
| Product Interaction | yes | App Functionality, Analytics | per built-in-model request: time, model, token counts, cost, result, duration (180 days) |
| Other User Content | no | App Functionality | questions and ledger excerpts pass through the relay to DeepSeek; not stored by the relay |

"Linked": the relay keeps these under the install id or the subscription's
original transaction id and links them; there is no account, name or email.

Exchange rates (off until the user turns them on) are fetched from Frankfurter
with currency codes only; it keeps no request logs, so nothing is added to the
table. Nothing else leaves the device: the ledger, backups and Git/iCloud sync stay
with the user's own storage.

- [ ] Privacy policy URL: `docs/privacy-ios.md` on GitHub (Chinese and
      English; the app links to it from the consent and subscription pages).
      A page on your own domain reads better; keep the two in step.

## 8. Review notes (paste into App Review Information)

> BeanPilot is a double-entry bookkeeping app. Everything is stored on the
> device. To see it without entering data, tap **先看看示例账本 / Try the
> sample ledger** on the first screen.
>
> The AI assistant needs no account or API key: tap the round assistant
> button beside the tab bar (or **从零新建一本** on the first screen). The app
> first shows who receives the conversation (DeepSeek, through our relay) and
> asks for consent. The free allowance covers testing; the subscription is in
> Pilot 设置 → 模型 (Pilot Settings → Model) and uses sandbox purchases.
>
> The optional built-in Linux (Settings → 内置 Linux) is not part of the
> app binary's features until the user taps **Download**: it fetches Alpine
> Linux's root filesystem (checked against a pinned SHA-256) and runs it in a
> user-space interpreter (iSH) with no JIT, seeing only the current
> conversation's draft folder. It does not download or run code that changes
> the app's features or UI.

## 9. Store listing

- [ ] Screenshots: a first 6.9" iPhone set in English and Chinese is in
      `App/LedgerMobile/Screenshots/20261204-app-store/` (sample ledger,
      clean status bar); `e2e/tests/store-screenshots.e2e.ts` retakes them.
      The 13" iPad set (landscape) is in `ipad-13/` beside it. Still
      needed: captions or frames if wanted.
- [ ] Description, keywords, support URL, marketing URL (optional).
- [ ] Age rating questionnaire (no objectionable content; unrestricted web
      access: no).
- [ ] Export compliance: `ITSAppUsesNonExemptEncryption` is already `false`
      (HTTPS only).

## Known follow-ups (not blocking a first release)

- App Attest on `/v1/session`, so the free tier cannot be farmed with
  invented device ids (today: a per-address brake only).
- Mainland China: ICP filing, generative-AI filing, and a filed model.
