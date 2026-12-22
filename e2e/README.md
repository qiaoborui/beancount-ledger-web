# iOS e2e tests

End-to-end tests of the iOS app with [e2e](https://github.com/e2e-inc/e2e)
and its mobile engine (`@e2e-dev/mobile`), on an iPhone simulator. They replaced the
XCUITest classes listed below, which were deleted.

CI's iOS e2e job runs them on the Mac runner. A pull request runs the test
files it adds or changes, or every test when it changes a file they share
(`tests/support.ts`, `tests/local.ts`, the config, the packages, `run-ios.sh`);
`.github/scripts/e2e-select.sh` decides. A change to the app with no e2e
change runs none, so add or update the test of the behaviour you change.
Nightly and manual runs run every test; tests tagged `smoke` are the
pre-release set (`npx e2e run --tag smoke`). On CI a failed test is retried
once.

| File | Ports | Ledger |
|---|---|---|
| `tests/overview.e2e.ts` | `TerminalOverviewUITests` | safe preview |
| `tests/accounts-more.e2e.ts` | `TerminalAccountsMoreUITests` | safe preview |
| `tests/reports.e2e.ts` | `TerminalReportsUITests` | safe preview |
| `tests/ledger-search.e2e.ts` | `LedgerMobileUITests`: search, navigation, deep links | safe preview |
| `tests/ledger-browse.e2e.ts` | `LedgerMobileUITests`: read-only pages | safe preview |
| `tests/ledger-edit.e2e.ts` | `LedgerMobileUITests`: editing, import, charts | safe preview |
| `tests/local-surfaces.e2e.ts` | `TabMenuUITests`, `LocalSyncToolbarUITests`, `LocalOnlySurfaceUITests`, `ImportLayoutUITests` | local sandbox |
| `tests/local-ledger.e2e.ts` | `LocalLedgerUITests` | local sandbox |
| `tests/agent-drawer.e2e.ts` | — (IOS-80; no XCUITest class) | local sandbox |
| `tests/agent-drawer-cold-start.e2e.ts` | — (no XCUITest class) | local sandbox; debug hook `LEDGER_TEST_LAUNCH_REDACTION=<seconds>` hands the history drawer `.privacy` for that long, as SwiftUI can after a cold launch |
| `tests/agent-write-summary.e2e.ts` | — (no XCUITest class) | local sandbox, stand-in relay |
| `tests/assistant-unlock.e2e.ts` | — (no XCUITest class) | local sandbox; debug hook `LEDGER_TEST_ASSISTANT_ACCESS=lifetime\|subscribed` unlocks the assistant; `LEDGER_TEST_PURCHASES=1` forces the purchase on |
| `tests/assistant-entitlement.e2e.ts` | — (no XCUITest class) | local sandbox; `LEDGER_TEST_ASSISTANT_CACHE=lifetime\|subscribed` plays a purchase the device remembers while StoreKit answers nothing: no 试用 or lock after a relaunch |
| `tests/assistant-open.e2e.ts` | — (no XCUITest class) | local sandbox; the purchase forced off (`LEDGER_TEST_PURCHASES=0`): the assistant is open, no purchase entry |
| `tests/recurring.e2e.ts` | — (no XCUITest class) | local sandbox |
| `tests/builtin-model.e2e.ts` | — (no XCUITest class) | local sandbox, stand-in relay |

Left in XCUITest (`App/LedgerMobile/UITests/`): the iPad branches of these classes; the three
`LocalLedgerUITests` tests listed at the top of `tests/local-ledger.e2e.ts`
(two cold-launch the app from a link, which e2e does without launch
arguments, and one needs an iPad). The XCUITest screenshot generators are gone:
store screenshots come from `tests/store-screenshots.e2e.ts`.

## Run

On a Mac with Xcode, an iOS simulator runtime and Node 22.22.3+ or 24.8+:

```bash
bash e2e/run-ios.sh                         # every test
bash e2e/run-ios.sh tests/overview.e2e.ts   # one file
bash e2e/run-ios.sh tests/overview.e2e.ts:42
```

`run-ios.sh` builds the app for an iPhone 18 Pro simulator on the newest iOS
runtime that has one (Xcode's state is kept between runs), installs it afresh,
installs the Node packages on first use, and runs `e2e run` with the arguments
given. The tests and CI's unit tests use that one model, so a layout that
depends on the screen size behaves the same here and on CI; add the simulator
in Xcode if it is missing. `E2E_IOS_APP` tests an app already built,
`E2E_IOS_DEVICE` picks a simulator by UDID and `IOS_SIMULATOR_MODEL` by name. The frameworks the app
links must be in `server/.build`; the script names the build script of a
missing one.

With [simslim](https://github.com/MobAI-App/simslim) installed
(`brew install mobai-app/tap/simslim`), `run-ios.sh` and CI's iOS jobs first
switch off the simulator's background services the app never needs (Siri,
Spotlight, iCloud, widgets, photo analysis…), which takes an iPhone simulator
from about 2.5 GB to 0.7 GB. `simulator-profile.json` lists what stays on:
`store`, for StoreKit. The first run on a simulator reboots it once; later runs
only check it. `SIMSLIM=0` skips this, and `simslim off <udid>` restores a
simulator. Locally, without simslim the simulator is used as it is; CI's runners
build the pinned version themselves (`docs/ios-ci-runners.md`).

`npm run typecheck` in `e2e/` checks the tests' types.

## Why

On a laptop the XCUITest class `TerminalOverviewUITests` takes about 92 s for
its six tests plus about 49 s for `xcodebuild` to start them. Its port here,
`tests/overview.e2e.ts`, takes about 57 s, with the app built and installed.
`LocalLedgerUITests`' pagination test takes 140–160 s in XCUITest and 28 s
here.
e2e keeps its XCUITest-based runner alive between runs and reads the screen
every 150 ms instead of waiting for the app to go idle after each action.

## Writing tests

- Tests use locators and assertions only; no model is configured, so agent
  steps (`agent.act`) would fail. Keep it that way for anything that gates a
  change.
- Accessibility identifiers are `getByTestId`. Element types differ from
  XCUITest's: the system tab bar's items are `tab`, the search field is a
  `textbox`. A failing test's `.e2e/results/<test>/trace.md` shows the screen
  as e2e reads it.
- `tests/support.ts` has what `UITests/UITestTabBar.swift` has for XCUITest,
  such as tapping a tab of the minimized iOS 26 tab bar.
- `app.open()` relaunches the app but keeps its data: a test that changes a
  preference later tests rely on should change it back.
- e2e passes launch arguments but no launch environment. A debug simulator
  build reads `--env KEY=VALUE` arguments into its environment
  (`Sources/UITestLaunchEnvironment.swift`); `tests/local.ts` uses them to give
  each local-ledger test its own sandbox (`LEDGER_LOCAL_TEST_ID`).
- A tap just after typing can land while the keyboard or a new row still
  moves the button, and is lost; `tapUntil` in `tests/support.ts` taps until
  the change it should cause shows. A button under the keyboard takes the tap
  as a key: submit with `press('Enter')` or lower the keyboard first.
- `run-ios.sh` turns off the simulator's automatic keyboard minimization: the
  engine's typing counts as a hardware keyboard, which made iOS hide the keys
  now and then and `isKeyboardShown` fail.
- `ledger://` links: `openAppLink` waits for the page a link leads to and
  answers the simulator's "在“Ledger”中打开？" whenever it shows, which can be
  seconds late. Every file cancels one an earlier test left up before each
  test. `run-ios.sh` uninstalls `com.qiaoborui.ledger.mobile`, another build
  that would take the links.
- Read sizes from `device.viewport()` and give gestures in percentages; the
  simulator's model is fixed, but a number written for one screen still hides
  what the test means.
- Do not run these and XCUITest on the same simulator at once; both drive it.

If a run fails with `Runner did not accept connection` or a device "owned by
session", a previous run left its session behind:

```bash
pkill -f agent-device; rm -rf ~/.agent-device/sessions ~/.agent-device/leases
```

Telemetry: `run-ios.sh` sets `E2E_TELEMETRY_DISABLED=1`; set it yourself when
running `npx e2e` directly.
