#!/usr/bin/env bash
# Build an Xcode scheme of the iOS app for a simulator and run one test target.
#
# `swift test` and the iOS SDK cross-build in the iOS core job only compile the
# files Package.swift lists. The app's UI layer (RootView, MoreView, the agent
# screen), the widgets and the share extension are compiled only by Xcode, so a
# change there could pass that job and still break the IPA build.
#
# Usage: bash .github/scripts/ios-app-check.sh <mode>   (from any directory)
#   app       build the LedgerMobile scheme (the app, both extensions and every
#             test bundle) and run LedgerMobileTests
#   widgets   build the LedgerWidgets scheme and run LedgerWidgetsTests; needs
#             neither LedgerCore nor the Beancount runtime, so it is quick
#   ui-tests  build the LedgerMobile scheme and run LedgerMobileUITests, the
#             XCUITest classes e2e/ does not cover; several of them time out on
#             a loaded machine, so CI runs them nightly and when a manual run
#             asks for them. UI_TESTS_ONLY narrows the run to the classes or
#             Class/testMethod entries it lists (space or comma separated, no
#             target prefix); empty runs every UI test except the screenshot
#             generators. Those write their PNGs to UI_SCREENSHOT_DIR when it
#             is set, which is how CI collects the ones it keeps as artifacts.
#   e2e       build the app for a simulator and run the e2e tests in e2e/ on it
#             (e2e/run-ios.sh). E2E_ARGS is passed to `e2e run`: test files,
#             `--tag smoke`, or empty for every test.
#
# On the CI runner the build products outlive the job. The checkout step cleans
# the workspace, so they live in $RUNNER_WORKSPACE/ledger-ci-cache (override
# with LEDGER_CI_CACHE), which belongs to one runner and so to one job at a
# time:
#   server-build/        what server/.build holds: the downloads and the two
#                        frameworks, each rebuilt only when its inputs changed
#   DerivedData-<scheme> Xcode's incremental build state
# IOS_CI_CLEAN=true discards them first. Outside CI nothing is kept or reused.
#
# IOS_WARNINGS_BASE=<sha> fails the build when a Swift file changed since that
# commit has more compiler warnings than .github/ios-warnings-baseline.json
# allows; IOS_WARNINGS_RECORD=<file> writes this build's per-file counts there
# (it discards Xcode's build state first, so every file is compiled).
#
# A Mac that builds other iOS projects too can provide a machine-wide build
# lock, `mac-build-lock -- <command>` (override the path with MAC_BUILD_LOCK).
# When it exists, the compile steps (the framework builds and xcodebuild's
# build) run under it and queue behind the other projects' builds instead of
# competing with them for the CPU. The simulator tests run outside it: each
# project has a simulator of its own, and holding the lock through a 20-minute
# e2e run would stall the other project's builds and releases for as long.
set -euo pipefail

# A runner started outside a login shell (a launcher app, launchd) may have no
# USER, and xcodegen exits with "Couldn't find current username" without it.
export USER="${USER:-$(id -un)}" LOGNAME="${LOGNAME:-$(id -un)}"

build_lock="${MAC_BUILD_LOCK:-$HOME/.local/bin/mac-build-lock}"
build_jobs="${IOS_BUILD_JOBS:-6}"
# Runs a compile step under the build lock (when there is one) and lowered CPU
# priority so the shared Mac stays responsive. A caller that already holds the
# lock sets LEDGER_BUILD_LOCKED, and the step runs directly.
locked() {
  if [[ -z "${LEDGER_BUILD_LOCKED:-}" && -x "$build_lock" ]]; then
    LEDGER_BUILD_LOCKED=1 "$build_lock" -- nice -n 10 "$@"
  else
    nice -n 10 "$@"
  fi
}

mode="${1:-}"
skipped_tests=()
only_tests=()
case "$mode" in
  app)
    scheme=LedgerMobile
    test_target=LedgerMobileTests
    needs_frameworks=true
    # Unsigned simulator builds have no keychain access group, so these tests
    # fail on every unsigned run regardless of the change.
    skipped_tests=(
      LedgerMobileTests/LocalGitBackgroundCredentialTests/testDeviceOnlyCredentialMigratesAccessibilityWithoutChangingToken
      # Timing probes: they print measurements and check no behaviour, and
      # together they took a third of the test phase (18 s and 14 s of 95 s).
      # iOS core still runs the staging one on macOS.
      LedgerMobileTests/PerfProbeTests
      LedgerMobileTests/LocalLedgerWorkspaceStagingTests/testSyntheticLedgerStagingTiming
    )
    ;;
  widgets)
    scheme=LedgerWidgets
    test_target=LedgerWidgetsTests
    needs_frameworks=false
    ;;
  ui-tests)
    scheme=LedgerMobile
    test_target=LedgerMobileUITests
    needs_frameworks=true
    only_input="${UI_TESTS_ONLY:-}"
    read -r -a requested <<< "${only_input//,/ }"
    for item in ${requested[@]+"${requested[@]}"}; do
      if [[ "$item" == smoke ]]; then
        echo "::error::the smoke set is the e2e tests tagged smoke now: run the iOS e2e job (e2e_only: smoke)" >&2
        exit 2
      fi
      # Class or Class/testMethod: letters, digits, `_` and at most one `/`.
      if [[ ! "$item" =~ ^[A-Za-z0-9_]+(/[A-Za-z0-9_]+)?$ ]]; then
        echo "::error::invalid UI_TESTS_ONLY entry: $item (expected Class, Class/testMethod or smoke)" >&2
        exit 2
      fi
      only_tests+=("$test_target/$item")
    done
    ;;
  e2e)
    scheme=LedgerMobile
    test_target=
    needs_frameworks=true
    ;;
  *)
    echo "usage: $0 app|widgets|ui-tests|e2e" >&2
    exit 2
    ;;
esac

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$repo_root/.github/scripts/select-xcode.sh"
export PATH="/opt/homebrew/bin:$PATH"

cache_root="${LEDGER_CI_CACHE:-${RUNNER_WORKSPACE:+$RUNNER_WORKSPACE/ledger-ci-cache}}"
server_build="$repo_root/server/.build"
linked_server_build=false
work_dir="$(mktemp -d "${TMPDIR:-/tmp}/ledger-ios-app.XXXXXX")"
cleanup() {
  # Temporary: small copies of the page shots in the log, to compare them.
  if [[ "$mode" == ui-tests && -d "${UI_SCREENSHOT_DIR:-}" ]]; then
    for shot in "$UI_SCREENSHOT_DIR"/*; do
      case "$shot" in
        *.png)
          sips -Z 1310 -s format jpeg -s formatOptions 60 "$shot" --out "$work_dir/shot.jpg" >/dev/null 2>&1 || continue
          echo "SHOT-BEGIN $(basename "$shot" .png).jpg"; base64 < "$work_dir/shot.jpg" | fold -w 4000 ;;
        *) echo "SHOT-BEGIN $(basename "$shot")"; base64 < "$shot" | fold -w 4000 ;;
      esac
      echo "SHOT-END"
    done
  fi
  rm -rf "$work_dir"
  # Leave no link behind: the release build shares this workspace and must
  # build into a directory of its own.
  if [[ "$linked_server_build" == true ]]; then
    rm -f "$server_build"
  fi
}
trap cleanup EXIT

# Where the job's time went, for the log and the run summary.
phase_started=$SECONDS
phase_done() {
  local line="$1: $((SECONDS - phase_started)) s"
  phase_started=$SECONDS
  echo "$line"
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    echo "- $line" >> "$GITHUB_STEP_SUMMARY"
  fi
}

if [[ -n "$cache_root" && "${IOS_CI_CLEAN:-false}" == true ]]; then
  echo "Discarding the build caches in $cache_root"
  rm -rf "$cache_root/DerivedData-$scheme"
  # Everything but the built-in Linux's sources: its upstream (ShellBox) is gone,
  # and this cache is the seed build-linux-ios.sh rebuilds it from. Its built
  # output goes, so the framework is still rebuilt.
  if [[ -d "$cache_root/server-build" ]]; then
    find "$cache_root/server-build" -mindepth 1 -maxdepth 1 ! -name linux-ios -exec rm -rf {} +
    if [[ -d "$cache_root/server-build/linux-ios" ]]; then
      find "$cache_root/server-build/linux-ios" -mindepth 1 -maxdepth 1 ! -name downloads ! -name upstream -exec rm -rf {} +
    fi
  fi
fi
# Recording warning counts needs every Swift file compiled: start Xcode's
# build state afresh, but keep the frameworks.
if [[ -n "$cache_root" && -n "${IOS_WARNINGS_RECORD:-}" ]]; then
  echo "Discarding $cache_root/DerivedData-$scheme to record every file's warnings"
  rm -rf "$cache_root/DerivedData-$scheme"
fi

# Run a framework build script unless its output is already there from the same
# inputs: the Xcode and Go versions and the Git objects named after the script.
# The inputs are read from HEAD, so this is only for a clean CI checkout.
build_framework() {
  local name="$1" script="$2" output="$3"
  shift 3
  local stamp="$server_build/.ci-inputs-$name" key
  key="$({
    xcodebuild -version
    go version
    git -C "$repo_root" rev-parse "HEAD:$script" "$@"
  } | shasum -a 256 | cut -d ' ' -f 1)"
  if [[ -n "$cache_root" && -d "$output" && -f "$stamp" && "$(cat "$stamp")" == "$key" ]]; then
    echo "$name: inputs unchanged, reusing $output"
    return
  fi
  # A build that is cancelled half way must not pass for a finished one.
  rm -f "$stamp"
  locked bash "$repo_root/$script"
  echo "$key" > "$stamp"
}

if [[ "$needs_frameworks" == true ]]; then
  # The frameworks the app links: LedgerCore (gomobile) and the embedded
  # Beancount runtime (Rust). They are built under server/.build, which the
  # checkout step cleans, so in CI it is a link into the cache.
  if [[ -n "$cache_root" && ! -e "$server_build" && ! -L "$server_build" ]]; then
    mkdir -p "$cache_root/server-build"
    ln -s "$cache_root/server-build" "$server_build"
    linked_server_build=true
  fi
  echo "::group::Build LedgerCore, the Beancount runtime and the built-in Linux"
  # The runtime builds with the pinned Rust, which the self-hosted Mac need
  # not have; it is kept outside the runner user's own ~/.cargo.
  eval "$(bash "$repo_root/.github/scripts/install-rust.sh")"
  build_framework beancount scripts/build-beancount-ios.sh \
    "$server_build/beancount-ios/BeancountRuntime.xcframework" \
    HEAD:App/LedgerMobile/Runtime
  build_framework linux scripts/build-linux-ios.sh \
    "$server_build/linux-ios/LedgerLinux.xcframework" \
    HEAD:App/LedgerMobile/Linux
  # LedgerCore with the built-in Linux engine (SwiptermKit) bound into it,
  # so it is rebuilt when either changes. After the Linux build, whose
  # licence folder it adds SwiptermKit's licence to.
  build_framework swipterm scripts/build-swipterm-ios.sh \
    "$server_build/swipterm-ios/SwiptermKit/Frameworks/LibSwipterm.xcframework" \
    HEAD:scripts/build-ledgercore-xcframework.sh \
    HEAD:server/go.mod HEAD:server/go.sum HEAD:server/internal \
    HEAD:server/mobilecore HEAD:server/mobilegit HEAD:server/mobileagent
  echo "::endgroup::"
  phase_done "Frameworks"
elif [[ ! -f "$server_build/swipterm-ios/SwiptermKit/Package.swift" ]]; then
  # project.yml names SwiptermKit as a local package, and xcodegen refuses a
  # path that is not there. The widgets never link it, so a package with the
  # same products and nothing in them stands in for the real one.
  stub="$server_build/swipterm-ios/SwiptermKit"
  mkdir -p "$stub/Sources/SwiptermKit" "$stub/Sources/SwiptermKernel"
  touch "$stub/Sources/SwiptermKit/Empty.swift" "$stub/Sources/SwiptermKernel/Empty.swift"
  cat > "$stub/Package.swift" <<'SWIFT'
// swift-tools-version:5.9
import PackageDescription
let package = Package(
    name: "SwiptermKit",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "SwiptermKit", targets: ["SwiptermKit"]),
        .library(name: "SwiptermKernel", targets: ["SwiptermKernel"]),
    ],
    targets: [.target(name: "SwiptermKit"), .target(name: "SwiptermKernel")]
)
SWIFT
fi

cd "$repo_root/App/LedgerMobile"
# The Xcode project is generated and git-ignored.
xcodegen generate --spec project.yml --quiet

# An iPhone 18 Pro on the newest iOS runtime that has one. The tests and the
# unit tests run on one model, here and on CI, so a layout that depends on the
# screen size behaves the same everywhere; another model is an explicit choice.
simulator="$(xcrun simctl list devices available --json | IOS_SIMULATOR_MODEL="${IOS_SIMULATOR_MODEL:-iPhone 18 Pro}" python3 -c '
import json, os, re, sys
model = os.environ["IOS_SIMULATOR_MODEL"]
best, names = None, set()
for runtime, entries in json.load(sys.stdin)["devices"].items():
    match = re.search(r"iOS-(\d+)-(\d+)", runtime)
    if not match:
        continue
    version = (int(match[1]), int(match[2]))
    for device in entries:
        names.add(device["name"])
        if device["name"].startswith("iPad Pro") or device["name"].startswith("iPad Air"):
            best = max(best or (version, ""), (version, device["udid"]))
if not best:
    sys.exit("No available %s simulator (have: %s); add one in Xcode or set IOS_SIMULATOR_MODEL." % (model, ", ".join(sorted(names)) or "none"))
print(best[1])
')"
echo "Simulator: $simulator"
# A system alert (a permission or deep-link prompt) an earlier run left open
# stays on screen across installs and makes the app under test inactive, so
# tests that expect an active host app (the shell's idle tab prebuild) fail.
# e2e reboots the simulator itself in e2e/run-ios.sh; every other mode starts
# from a fresh boot here.
if [[ "$mode" != e2e ]]; then
  xcrun simctl shutdown "$simulator" 2>/dev/null || true
  for _ in $(seq 120); do
    xcrun simctl list devices | grep -q "$simulator) (Shutdown)" && break
    sleep 1
  done
  xcrun simctl bootstatus "$simulator" -b >/dev/null || { sleep 10; xcrun simctl bootstatus "$simulator" -b >/dev/null; }
fi
# Switch off the simulator's background services the app never needs, so the
# tests share the Mac with less (no-op without simslim; see the script).
bash "$repo_root/.github/scripts/slim-simulator.sh" "$simulator"

if [[ "$mode" == ui-tests ]]; then
  # The app keeps its layout preferences (compact tab bar, hidden amounts,
  # overview sections) in UserDefaults, and the simulator outlives the job: a
  # run that customised the bar leaves every later run starting from a bar the
  # tests do not expect, and the failures cascade. Begin from a clean install.
  for bundle in com.qiaoborui.ledger com.qiaoborui.ledger.mobile; do
    xcrun simctl uninstall "$simulator" "$bundle" 2>/dev/null || true
  done
fi

if [[ -n "$cache_root" ]]; then
  derived_data="$cache_root/DerivedData-$scheme"
else
  derived_data="$work_dir/DerivedData"
fi
common=(
  -project LedgerMobile.xcodeproj
  -scheme "$scheme"
  -destination "platform=iOS Simulator,id=$simulator"
  -derivedDataPath "$derived_data"
  -jobs "$build_jobs"
  CODE_SIGNING_ALLOWED=NO
)

if [[ "$mode" == e2e ]]; then
  # Only the app: e2e drives it from outside, as a user would.
  echo "::group::Build the app"
  locked xcodebuild build -quiet "${common[@]}"
  echo "::endgroup::"
  phase_done "Build"
  e2e_status=0
  # shellcheck disable=SC2086 # E2E_ARGS is a list of words
  E2E_IOS_APP="$derived_data/Build/Products/Debug-iphonesimulator/LedgerMobile.app" \
    E2E_IOS_DEVICE="$simulator" bash "$repo_root/e2e/run-ios.sh" ${E2E_ARGS:-} || e2e_status=$?
  phase_done "e2e tests"
  exit "$e2e_status"
fi

echo "::group::Build the $scheme scheme and its test bundles"
build_log="$work_dir/build.log"
build_status=0
locked xcodebuild build-for-testing -quiet "${common[@]}" 2>&1 | tee "$build_log" || build_status=$?
echo "::endgroup::"
phase_done "Build"
if [[ "$build_status" != 0 ]]; then
  # Compiler errors as annotations: they show on the pull request's diff and
  # can be read from the check run without opening the log.
  python3 - "$build_log" "$repo_root" <<'PY'
import re, sys
log, root = sys.argv[1], sys.argv[2].rstrip("/") + "/"
seen = []
for line in open(log, errors="replace"):
    match = re.match(r"(/[^:]+):(\d+):(\d+): error: (.*)", line.rstrip("\n"))
    if not match or match.groups() in seen:
        continue
    seen.append(match.groups())
    path, row, column, message = match.groups()
    if path.startswith(root):
        path = path[len(root):]
    message = message.replace("%", "%25").replace("\r", "%0D")
    # GitHub shows at most ten error annotations for a step.
    if len(seen) <= 10:
        print("::error file=%s,line=%s,col=%s::%s" % (path, row, column, message))
print("%d compiler error(s)" % len(seen))
PY
  exit "$build_status"
fi

# Compiler warnings may not grow (.github/scripts/ios-warnings.py): a clean
# build records the per-file counts, and a pull request's changed files may not
# exceed theirs. Fail before the tests, so the fix comes back quickly.
if [[ -n "${IOS_WARNINGS_RECORD:-}" ]]; then
  python3 "$repo_root/.github/scripts/ios-warnings.py" record "$build_log" --out "$IOS_WARNINGS_RECORD"
fi
if [[ -n "${IOS_WARNINGS_BASE:-}" ]]; then
  python3 "$repo_root/.github/scripts/ios-warnings.py" check "$build_log" --base "$IOS_WARNINGS_BASE"
  phase_done "Warnings"
fi

only_args=()
for test in ${only_tests[@]+"${only_tests[@]}"}; do
  only_args+=("-only-testing:$test")
done
if [[ ${#only_args[@]} -eq 0 ]]; then
  only_args=("-only-testing:$test_target")
fi
echo "Selected: ${only_args[*]}"
if [[ ${#skipped_tests[@]} -gt 0 ]]; then
  echo "Skipped: ${skipped_tests[*]}"
fi
skip_args=()
for test in ${skipped_tests[@]+"${skipped_tests[@]}"}; do
  skip_args+=("-skip-testing:$test")
done
test_log="$work_dir/test.log"
# XCTest hands TEST_RUNNER_-prefixed variables to the test runner with the
# prefix removed; that is how the screenshot generators learn where to write.
if [[ -n "${UI_SCREENSHOT_DIR:-}" ]]; then
  export TEST_RUNNER_UI_SCREENSHOT_DIR="$UI_SCREENSHOT_DIR"
fi
nice -n 10 xcodebuild test-without-building "${common[@]}" \
  -parallel-testing-enabled NO \
  "${only_args[@]}" \
  ${skip_args[@]+"${skip_args[@]}"} \
  -resultBundlePath "$work_dir/Tests.xcresult" > "$test_log" 2>&1 || true
phase_done "Tests"
grep -E '(error|failed|passed|Executed|TEST (SUCCEEDED|FAILED)|\*\* )' "$test_log" || true
# The slowest tests decide how long this phase takes; keep them in view.
python3 - "$test_log" <<'PY'
import os, re, sys
cases = []
for line in open(sys.argv[1], errors="replace"):
    match = re.search(r"Test Case '-\[\S+?\.(\S+) (\S+)\]' \w+ \(([\d.]+) seconds\)", line)
    if match:
        cases.append((float(match[3]), "%s/%s" % (match[1], match[2])))
cases.sort(reverse=True)
lines = ["%d tests took %.0f s; the slowest:" % (len(cases), sum(case[0] for case in cases))]
lines += ["- %.1f s %s" % case for case in cases[:8]]
print("\n".join(lines))
summary = os.environ.get("GITHUB_STEP_SUMMARY")
if summary:
    with open(summary, "a") as out:
        out.write("\n" + "\n".join(lines) + "\n")
PY
# The step-by-step lines around a failure are what make it diagnosable, and
# grep above drops them: print them for every failing test.
awk '/error: -\[/ { start = NR } { line[NR] = $0 }
     END { for (i = 1; i <= NR; i++) if (line[i] ~ /error: -\[/) {
             print "::group::context for " line[i]
             for (j = (i > 40 ? i - 40 : 1); j <= i; j++) print line[j]
             print "::endgroup::"
           } }' "$test_log" || true
# The grep hides the full log, so take the verdict from the result bundle.
xcrun xcresulttool get test-results summary --path "$work_dir/Tests.xcresult" \
  | python3 -c '
import json, sys
summary = json.load(sys.stdin)
result = summary.get("result")
print("%s: %s passed, %s failed, %s skipped" % (result, summary.get("passedTests"),
      summary.get("failedTests"), summary.get("skippedTests")))
for failure in summary.get("testFailures", []):
    print("::error::%s: %s" % (failure.get("testIdentifierString"), failure.get("failureText")))
# A filter that matches nothing also reports Passed.
if not summary.get("passedTests"):
    print("::error::no tests ran")
    sys.exit(1)
sys.exit(0 if result == "Passed" else 1)
'
