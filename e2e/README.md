# iOS e2e tests

End-to-end tests of the iOS app with [e2e](https://github.com/e2e-inc/e2e)
and its mobile engine (`@e2e-dev/mobile`), on a simulator, against the safe
preview ledger (`--safe-preview`). They are a trial alongside the XCUITest
suite in `App/LedgerMobile/UITests/`, which stays the reference until this one
covers it; CI runs neither on pull requests.

## Run

On a Mac with Xcode, an iOS simulator runtime and Node 22.22.3+ or 24.8+:

```bash
bash e2e/run-ios.sh                         # every test
bash e2e/run-ios.sh tests/overview.e2e.ts   # one file
bash e2e/run-ios.sh tests/overview.e2e.ts:42
```

`run-ios.sh` builds the app for the newest iPhone simulator (Xcode's state is
kept between runs), installs it afresh, installs the Node packages on first
use, and runs `e2e run` with the arguments given. `E2E_IOS_APP` tests an app
already built, `E2E_IOS_DEVICE` picks the simulator. The frameworks the app
links must be in `server/.build`; the script names the build script of a
missing one.

`npm run typecheck` in `e2e/` checks the tests' types.

## Why

On a laptop the XCUITest class `TerminalOverviewUITests` takes about 92 s for
its six tests plus about 49 s for `xcodebuild` to start them. Its port here,
`tests/overview.e2e.ts`, takes about 57 s, with the app built and installed.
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
- Do not run these and XCUITest on the same simulator at once; both drive it.

If a run fails with `Runner did not accept connection` or a device "owned by
session", a previous run left its session behind:

```bash
pkill -f agent-device; rm -rf ~/.agent-device/sessions ~/.agent-device/leases
```

Telemetry: `run-ios.sh` sets `E2E_TELEMETRY_DISABLED=1`; set it yourself when
running `npx e2e` directly.
