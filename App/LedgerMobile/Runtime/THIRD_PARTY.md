# Embedded iOS Beancount runtime

The iOS build embeds the pure-Rust rustledger workspace. The CPython
interpreter, upstream Python Beancount, regex and their C extensions that
earlier builds carried are no longer bundled. This document changes no
repository license.

* rustledger 0.25.0, copyright rustledger contributors:
  GPL-3.0-only, as declared by the workspace and crate manifests and LICENSE
  (bundled in the app with each rustledger crate's notices).
  Source: https://github.com/rustledger/rustledger/tree/v0.25.0 . The app links
  these crates statically through `App/LedgerMobile/Runtime/rustledger-runtime`
  (`Cargo.lock` pins the exact versions and checksums):
  rustledger-loader, rustledger-core, rustledger-booking, rustledger-parser,
  rustledger-plugin, rustledger-plugin-types, rustledger-validate,
  rustledger-ops, rustledger-budget, and their transitive Rust dependencies.
  The canonical Beancount validation, booking, native built-in plugins and
  canonical stream exporter now run in this runtime.
* Rust dependencies include crates under MIT and/or Apache-2.0 terms
  (for example rust_decimal, serde, serde_json, sha2, glob, rayon, bigdecimal
  and thiserror), jiff under Unlicense/MIT, and two MPL-2.0 crates. Their
  exact versions are pinned by `Cargo.lock`. `scripts/build-beancount-ios.sh`
  runs `scripts/collect-rust-runtime-licenses.py`, which copies the licence
  files of every crate linked for iOS (normal dependencies of the resolved
  graph), with an index `CRATES.md` and this document, into the app's
  `BeancountRuntime-licenses` folder; `scripts/build-ios-ipa.sh` refuses a
  package without them. rustledger's crates are published without a licence
  file, so its GPL-3.0 LICENSE from v0.25.0 is vendored as
  `App/LedgerMobile/Runtime/licenses/rustledger-LICENSE`, and the collector
  fails on any other crate that ships none.
* go-git v5.16.5: Apache-2.0, declared in its LICENSE.
  Source: https://github.com/go-git/go-git/tree/v5.16.5 . The Git storage bridge
  links this dependency through the pinned Go module graph in `server/go.mod`
  and `server/go.sum`. It adds another Apache-2.0 component to the combined
  application; its transitive dependencies also require the full notice audit.
* ShellBox v1.0.55 (iSH ARM64, a fork of iSH; formerly lollipopkit/ShellBox), copyright Theodore
  Dubois and contributors: GPL-3.0 (earlier iSH code) with later contributions
  under GPL-2.0, plus the App Store exception in its LICENSE.IOS. The built-in
  Linux links its prebuilt static libraries (libish, libish_emu, libfakefs)
  through `scripts/build-linux-ios.sh`, which pins the release archives' SHA-256
  checksums and the source commit; LICENSE.md and LICENSE.IOS are bundled in the
  app's `licenses` folder. Source (commit 5dfc962fe5e03fe5bc6b869b8744312ebe6af627):
  https://github.com/OpenMinis/ish-arm64/tree/5dfc962fe5e03fe5bc6b869b8744312ebe6af627 ;
  lollipopkit/ShellBox, where v1.0.55 was published, no longer exists.
  GPL terms on the combined application are part of the unresolved licensing
  issue above.
* Alpine Linux 3.22 mini root filesystem (aarch64): bundled unmodified as a
  tarball and unpacked on device; its packages carry their own licenses (musl
  MIT, BusyBox GPL-2.0, apk-tools GPL-2.0 and others). Source:
  https://alpinelinux.org/downloads/ and https://git.alpinelinux.org/aports .
* xterm.js 6.0.0 and @xterm/addon-fit 0.11.0 (npm), copyright the xterm.js
  authors: MIT. Bundled unmodified (source-map comments removed) in
  `App/LedgerMobile/Resources/Terminal/` with its license as xterm-LICENSE.txt;
  the terminal page loads them from the app bundle.

`scripts/build-beancount-ios.sh` builds the Rust crate for iOS arm64 and the
iOS simulator (arm64/x86_64) with the pinned `Cargo.lock` and packages the
static archive as `BeancountRuntime.xcframework`; Xcode links it into the app
executable. Build tools require Xcode and Rust 1.97.1+ with the three iOS
targets (the script installs missing rustup targets). Build artifacts live under
ignored `server/.build/beancount-ios/`.

The runtime supports ledgers whose `include`/glob references stay inside the
ledger directory without symlinks, rejects encrypted (`.gpg`/`.asc`) inputs,
only runs the application's native built-in plugins (the allowlist in
`ledger-runtime`), and rejects `insert_pythonpath`. A ledger that declares other
plugins can be exported for reading with those plugins left out and named; they
are never executed, and validating a write rejects them. Arbitrary Python or WASM
plugins, plugin configs that evaluate Python, external include/document paths,
encrypted ledger inputs, and imported pickle caches are outside this runtime's
supported ledger format. Validation errors block commits.

The previous combined-work question around Beancount's GPL-2.0-only and
regex's Apache-2.0 AND CNRI-Python terms is removed with those components, but
the GPL-3.0-only runtime and the remaining combined-application terms still
need an owner distribution decision and a complete notice audit. The owner's
decision to publish private IPAs through SideStore (`scripts/publish-sidestore-release.py`,
repository `qiaoborui/beancount-ledger-releases`) does not resolve that audit.
