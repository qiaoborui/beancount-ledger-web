# iOS local-first ledger architecture

## Implementation status

The production application is local-only. It provides an on-device ledger
library, creation and directory import, native browsing/search/reports/BQL,
transaction creation/editing/deletion, file editing/export, and local bill import.
All financial operations use the active device-private workspace. Persisted
legacy server preferences stay recoverable; production never instantiates their
remote repository or network client.

Local repositories invoke the existing Go application services through an
in-process JSON dispatcher. This transport opens no HTTP listener and has an
explicit endpoint allowlist with no cloud, AI, Git, authentication or push routes.
It uses app-private paths and ignores server environment configuration.
Mutations operate on staging generations; the embedded pure-Rust Beancount
runtime (rustledger) validates the complete workspace before atomic publication.
The lightweight parser APIs remain available for diagnostics, while product
financial writes use the canonical validator. Missing runtimes fail closed.

`LogicalLocalStorage` supplies the workspace, committed-revision notification,
status, synchronization, and conflict-resolution interfaces. Device storage and
HTTPS Git storage are implemented. Git uses an embedded pure-Go transport within
the app process, with default-on automatic synchronization and an immediate-sync
action. Foreground saves and network recovery trigger synchronization; iOS grants
background execution opportunities. SQLite indexing and iCloud/S3 provider
adapters remain future work. Reports reuse the Go read model against a pinned local generation.
Files/iCloud Drive sharing currently exports a snapshot. Gmail automation and
hosted ledger automation are outside the local-only product. Ledger queries,
validation and writes run entirely on the device.

An on-device ledger Agent is in progress in `server/mobileagent`. It runs a
PiG (Pi in Go) agent loop inside LedgerCore and calls the model provider
directly with a user-supplied key. Its tools are the read-only server Agent
tools (BQL, summary, search, accounts) executed against a pinned committed
generation; it cannot stage, write, or reach the dispatcher's endpoint
allowlist. Write tools will follow once the shell can pause a turn for an
explicit confirmation card.

A turn keeps running when the user leaves the Agent page or the app. The
conversation is shared rather than owned by the page. On iOS 26 each turn is
submitted as a `BGContinuedProcessingTask` (`com.qiaoborui.ledger.mobile.agent.*`),
whose system progress shows the step the loop reports through
`mobileagent.SetObserver`. Elsewhere the turn holds the usual background grace
time and shows the `LedgerAgentActivityAttributes` Live Activity. When the
system takes the time back, the turn is interrupted. The question returns for a
retry and the draft keeps its edits. A turn that ends off screen posts a local
notification, and tapping it opens `ledger://agent`. With privacy protection
on, the Lock Screen and notification text say only that the assistant is
working or done.

Conversations are saved per ledger as `runtime/agent-history/<id>.json`, which
is outside every generation, so they never reach a commit, a backup or Git
sync. `LedgerAgentSessions` keeps the conversation on screen. It also keeps one
that is still answering after the user moved on, because only one turn runs at
a time. Leaving a conversation drops its draft. A change it never wrote is lost,
and the reopened conversation says so. Each turn sends a thinking effort: the
user's pick, clamped to the levels `ModelCatalogJSON` lists for the model.

The chat page's composer has two switchers: one for starred models and one for the
thinking effort. The model picker can fetch the provider's own list with the saved
key (`ListModelsJSON`), so models newer than the built-in catalog can be picked and
starred. Such a model borrows the protocol, base URL and quirks of the catalog entry
whose id shares the longest prefix with it. Like a custom endpoint, it is offered
efforts up to high, and the provider ignores them if the model cannot reason.
Favorites keep their provider and endpoint, and each one uses that provider's key.

A reply can carry charts. The system prompt teaches the model a fenced `chart`
block of JSON (bar, line or pie; labels plus series of values), and the chat page
draws it with Swift Charts. A block that fails validation shows as code, so a bad
spec stays visible. The prompt also tells the model not to refer to a chart it did
not write.

## Product decision

The architecture uses an app-managed local Beancount workspace. SwiftUI reads
through the local repository, financial writes commit to local `.bean` files
after validation, and storage providers exchange committed revisions. Git is a
logical local storage provider whose network operations stay below that boundary.

The local workspace is the financial source of truth for the active device.
SQLite caches, Widget snapshots, search indexes, and sync queues are derived or
runtime state and can be rebuilt from a committed workspace generation.

## Runtime boundaries

```text
SwiftUI, App Intents
        |
        v
LocalLedgerRepository
        |-- LedgerCore XCFramework (queries/imports/write plans)
        |-- embedded Beancount validator
        `-- LogicalLocalStorage
               |-- DeviceLocalStorage -> LocalLedgerWorkspace
               `-- GitLocalStorage -> LocalLedgerWorkspace
                      `-- embedded Git transport -> HTTPS remote

Share extension -> App Group import inbox
Widget extension <- reduced App Group snapshot
```

Platform integration stays in Swift: file coordination, protected storage,
Keychain, background tasks, File Provider access, and Widget publication. The
portable Go core owns Beancount parsing, normalized ledger models, BQL,
analytics, import compilation, and write planning. The embedded Beancount
runtime performs canonical booking, plugin transformations, and validation in
process. Its versioned canonical snapshot supplies the Go financial read model;
the original parsed source supplies editor drafts and mutation locators. Derived
plugin entries without an original transaction remain read-only. The native
engine caches only the latest immutable generation model; mutable stages reload.

The Swift/Go boundary uses versioned JSON request and response envelopes. This
keeps generated gomobile APIs small and makes server/mobile parity fixtures
easy to compare.

`DispatchJSON` accepts a versioned request with workspace and runtime roots,
entrypoint, method, allowlisted API path, query and body. Swift owns the paths and
selects a managed generation for reads or a managed staging directory for writes.
Endpoint-compatible results populate existing native models. A staging success
is a proposal; canonical validation and workspace publication must still succeed.
Relative transaction source paths and content hashes survive generation moves.

`ParseTextJSON` and `CompileTextJSON` accept `version`, `filename`, and `text`.
`CompileWorkspaceJSON` accepts `version`, `entrypoint`, and
`files: [{path, text}]`. It expands relative includes and sorted glob matches
within the supplied file set, loads each file once, and preserves original
filename/line diagnostics. Paths, include cycles, missing targets, and cumulative
resource limits return structured errors. The mobile input budget is 8 MiB of
JSON and 2 MiB of ledger text; larger ledgers need a later streaming/index design.

## On-device layout

Each configured ledger receives a stable UUID and an app-private directory:

```text
Application Support/Ledgers/<ledger-id>/
  generations/<revision-id>/workspace/
  generations/<revision-id>/revision.json
  generations/<revision-id>/.committed
  current.json
  ledger.json
  sync/<git-configuration-id>/
    state.json
    repository.git/
    candidates/<attempt-id>/
  staging/
  runtime/imports/<import-id>/
  runtime/scratch/imports/<import-id>/
```

`current.json` identifies the committed generation. A write builds a sibling
generation, validates its complete include graph, and atomically replaces the
pointer after success. Readers pin one revision for the duration of an
operation. Failed and cancelled writes leave the previous generation current.

Writers hold a root-scoped file lock through staging, validation, and pointer
publication. A mutation supplies the revision observed during its preview;
the writer checks it after taking the lock. An empty expected revision denotes
a new workspace. Stale edits return a conflict before staging any changes.
Recovery acquires the same lock and re-reads the pointer before
repairing it. A post-publication marker identifies recovery candidates, and the
committed parent graph selects the head independently of wall-clock time.
Ambiguous or cyclic histories require repair. Readers use a scoped snapshot;
its directory is read-only by caller contract and stays within that operation.

Committed generations are retained until synchronization defines explicit
references for active readers, pending changes, and provider merge bases.
Abandoned staging directories are disposable. The initial implementation copies
the workspace for each write; clone-based copies and storage quotas need device
performance measurements before broad local-write rollout.

Import previews and extracted files live in runtime storage. A stage's runtime
sibling is removed before its ledger generation is published. Successful import
publication records an exact-ID cleanup intent; cleanup failures retain that
intent for retry while the financial commit stays successful. Failed validation
preserves the original preview for retry. Preview creation and cleanup share the
workspace write lock. Previews expire after 24 hours; maintenance on preview/write
operations and hourly opportunistic read maintenance remove expired app-owned
import directories and runtime siblings
left in committed generations by earlier development builds. Ledger workspaces
and committed revision history are retained.

Local requests validate the selected workspace and runtime tree plus their
managed ancestors. Unselected generations, sync candidates, and Git object
storage are outside this request scan. Runtime cleanup may remove a file during
validation; missing runtime descendants are tolerated while selected workspace
and ancestor checks remain strict.

Workspace paths are normalized relative paths. Absolute paths, `..`
components, symlink traversal, and destinations outside the generation root are
rejected. External directory copies pin each ancestor with directory descriptors
and open children with `openat` and `O_NOFOLLOW`. The future Files onboarding
layer also owns security-scoped access, file coordination, and download readiness.
Workspace files, staging generations, runtime state and Git caches use iOS
`completeUntilFirstUserAuthentication` protection. Git credentials use device-only
`AfterFirstUnlockThisDeviceOnly` Keychain accessibility. This explicitly permits
background synchronization while locked after the first device unlock following
reboot. Existing workspace attributes and credentials are prepared after a
successful foreground authentication before background authorization is recorded.
Face ID and privacy shielding continue to gate the app UI. Manual app locking or
leaving the ledger revokes background authorization until the next explicit unlock.
The initial workspace limits are 10,000 entries, 256 MiB per generation, and
32 path components; revision metadata is capped at 1 MiB. Committed history
uses additional disk space and requires an explicit future retention policy.

The full ledger remains in the main app container. The App Group contains only
the existing reduced Widget snapshot and Share Extension import inbox.

## Repository contract

LedgerSession talks to the local repository selected by the active workspace.
The repository owns bootstrap reads, reports, imports, transaction mutations,
query history, locking, and refresh, using the workspace, core, validator, and
local runtime stores. Production sets `localOnly: true` and refuses remote
locations before invoking any repository factory. Legacy remote implementations
remain reachable only through explicitly injected compatibility test composition.

Repository results retain the current `LedgerModels` data shapes while the
migration is active. This lets existing native screens move to local data
without a second presentation model.

Local mode uses biometric authentication (no device passcode fallback; only a
device without biometric hardware uses its password), privacy shielding, and per-ledger lock intervals. Authentication and
import completion recheck the session identity and foreground state before
activation. Preferences use a private `ledger-local://<UUID>` identity; that
identity is never sent to URLSession. Widget network credentials are suspended
when a local ledger becomes active, and only reduced local summaries are shared.

## Unified bookkeeping pipeline

The native inputs converge on a reviewable local change set:

```text
Manual entry ----> exact structured records
Statements ------> existing engine extraction and source-aware deduplication
                           |
                           v
                BookkeepingDraft + source evidence
                           |
                Editable review of missing accounts
                           |
                Existing local engine renders exact postings
                           |
.bean transaction text -> original-byte import, preserving comments/postings
                           |
                Private staged workspace + canonical Beancount validation
                           |
                PreparedBookkeepingChange: actual file diff + ledger revision
                           |
                User confirms -> revision check -> atomic local publication
                           |
                Optional storage synchronization
```

Whole-ledger directory imports keep their separate catalog import workflow and
never classify existing transactions. The `.bean` transaction-file route accepts
transaction directives and comments only; account declarations, includes, plugins
and configuration belong to the whole-ledger workflow. The native parser checks
the fragment and the canonical validator checks it in the destination ledger.
The exact UTF-8 fragment is stored in a content-addressed `.bean` file beside the
entrypoint and included from that entrypoint. Importing identical bytes again is
rejected. Users review possible semantic duplicates with different source text.

`BookkeepingDraft` carries multiple transaction records, exact posting strings
and source fingerprint/location/original text. Existing statement commit requests retain the engine's source
metadata, archive receipts and deduplication identity. Legacy statement summary
amounts remain display values; the new writer path requires exact posting strings.

Natural-language bookkeeping (一句话记账) and the optional Jev import
classification (智能分类) were removed in November 2026. The ledger assistant
covers natural-language entry: it drafts changes that go through the same
prepared-change review. A Beancount draft in one of its answers can be checked and
written with 核对并写入账本, through the `.bean` transaction-file route above.

### Prepared changes and validation

`LocalLedgerWorkspace.prepare` uses a private staging copy and the same local
writers/canonical validator as commit. It publishes no ledger revision. The
preview contains actual changed file bytes, source ledger revision and draft
revision. Repository-owned opaque tokens expire after 15 minutes, are bounded to
four retained previews (up to 64 MiB of changed bytes per preview), and are
single-use. Returning to editing discards a token. The financial preview shows
transaction text and attachments; internal write receipts remain bound to the
commit token.
Confirmation copies exactly those prepared bytes into a fresh stage, checks the
expected revision, validates again and atomically publishes. Inference runs before
workspace locking. Concurrent edits/sync require a fresh preview. Failures retain
the previous generation; original statement runtime is consumed only after a
successful import publication.

Run `BookkeepingPipelineTests`,
`LocalLedgerRepositoryTests`, `LocalLedgerWorkspaceTests`, `LedgerImportModelsTests`
and the native creation/import/settings UI tests. Synthetic integration tests use
the app-linked Go engine and embedded Beancount runtime, including split
entries, precision, original-byte import, rejected directives/duplicates, failed
validation and stale revisions.

## Local write transaction

1. The UI creates a confirmed mutation with a stable operation ID.
2. The workspace actor pins the current revision and creates a staging
   generation.
3. LedgerCore resolves stable transaction identity and prepares file changes.
4. The embedded Beancount runtime validates the complete staging ledger with
   hardcore validations.
5. The workspace atomically publishes the new generation and records a local
   revision.
6. The read model applies the new normalized snapshot and publishes Widget data.
7. The storage provider records pending synchronization. Failure to record sync
   metadata leaves the successful local financial commit intact; status also
   derives pending changes from the current workspace revision.

App-created transactions carry `ledger_id` metadata containing a UUID. A
legacy transaction keeps its source path and content hash until its first
successful local edit, when it receives a stable ID. This identity survives
line movement and supports semantic conflict detection.

## Validation and plugins

iOS executes validation inside the app process. The packaged pure-Rust runtime
loads, books and validates the workspace with beancount-compatible semantics and
returns structured filename, line, code, and message diagnostics.

The validator checks every Beancount `plugin` directive before executing plugins.
Only plugins on its explicit bundled safe-plugin allowlist run. External paths
and `insert_pythonpath` block import or publication with a compatibility error;
the original source folder remains unchanged. Canonical validation and the Go
read-side limits both pass before a generation can become current.

A ledger that declares any other plugin opens read-only. The runtime leaves the
plugin out and records its name in the canonical stream, so its effects are
missing and results may differ from Beancount; the app says so under every
page's bar. The rest of the ledger must still validate. The state is read from
the current generation's files and never stored as a flag:

- The repository refuses every write before staging, and the Go core refuses
  every mutation on such a model. A write also cannot introduce an unsupported
  plugin into a writable ledger.
- Git, shared-folder and linked-folder storage keep receiving versions but do
  not publish local changes; synchronization reports why.
- A received version without the plugin restores writing, and changes held back
  are then published.

The runtime is a static Rust library (`rustledger` crates pinned by
`Cargo.lock`) linked into the app executable. No Python interpreter or embedded
framework is shipped; release checks reject an IPA that contains the retired
Python runtime.

## Revision and sync semantics

Every provider implements three capabilities: fetch the remote head, publish a
new revision against an expected base revision, and return enough material for
conflict resolution. Provider credentials live in the device-only Keychain.

- Git fetches an explicitly selected HTTPS branch into a private bare cache and
  materializes immutable candidates. It merges files against the durable base,
  validates the whole candidate, then publishes a local generation. Push uses a
  non-forced expected-head update. Adding a Git ledger only reads the remote;
  automatic synchronization then handles saved revisions, foreground entry and
  network recovery. Users may pause automatic sync or request immediate sync.
- Future iCloud Drive storage uses a coordinated versioned `.ledgerbundle` selected through
  Files. `NSFileCoordinator` and file versions expose concurrent changes.
- Future S3 storage uses client-encrypted immutable revision bundles plus a small manifest.
  Conditional ETag updates protect the manifest head.

Different-file changes merge automatically. Divergent changes in the same file,
including edit/delete conflicts and structural path collisions, preserve both
versions for review. Users can export both versions and choose local or remote
for the listed conflicts. Resolution checks the originally observed local
revision and validates the complete candidate before committing locally. Every
merged generation passes canonical validation before publication. Transaction-
level semantic merging is future work.

The UI reports local and remote state independently: committed locally,
syncing, synced, or conflict. Network availability never controls local commit
success.

The foreground coordinator debounces saves by two seconds, polls for remote
changes every five minutes, serializes attempts and retries transient failures
with capped exponential backoff. Authentication/authorization errors and conflicts
persist a paused state until credentials or conflict choices are updated.
`BGProcessingTask` requests a network opportunity with an earliest start of fifteen
minutes; iOS controls actual execution. Expiration cancels the operation. No
fixed lock-screen refresh interval is promised.

After successful synchronization, the main app builds a reduced Widget snapshot
from local reports. Revision and active-ledger authorization checks reject mixed
or stale results before App Group publication and a WidgetKit reload request.
The Widget extension reads only that local snapshot; it creates no remote client
and stores no Git credentials. Web imports appear after the web deployment has
pushed the same Git branch and the phone receives a synchronization opportunity.

## Delivery slices

1. Extract a portable Go parsing/core boundary and run the existing server
   through it with golden parity tests.
2. Add the local-only repository composition, workspace generations, local
   validation, and ledger library.
3. Add validated local transaction mutations and revision recovery.
4. Add logical storage providers, embedded HTTPS Git, and native conflict review.
5. Move bill import compilation into the local core.
6. Add iCloud Drive and S3 provider adapters independently.

Each slice leaves a usable application and can merge separately. The first
local milestone is complete when a physical iPhone in airplane mode opens a
ledger, restarts with the same revision, and performs an add, edit, and delete
whose invalid candidates are rejected without changing the committed files.

## Verification gates

Foundation checks from the repository root:

```sh
(cd server && go test ./... && go build ./cmd/ledger-web)
swift test --package-path App/LedgerMobile   # portable core tests, no Xcode project needed
bash scripts/build-ledgercore-xcframework.sh
bash scripts/build-beancount-ios.sh
bash scripts/build-beancount-ios-smoke.sh
# With an already booted simulator:
bash scripts/test-ledgercore-simulator.sh <simulator-udid>
```

Select a full Xcode installation with `DEVELOPER_DIR` when the default developer
directory points to Command Line Tools. The standalone framework builder uses
Go 1.26 or newer, pins `golang.org/x/mobile`, and writes
`server/.build/ledgercore/LedgerCore.xcframework`. Its slices support iOS arm64
and iOS Simulator arm64/x86_64, with an iOS 17 deployment target. The generated
framework is a static build input linked by the app. `scripts/build-beancount-ios.sh`
builds the Rust runtime crate into `BeancountRuntime.xcframework`, also linked
statically. Source files and build scripts are committed; generated binaries
remain local build artifacts.
The simulator smoke test links the generated Objective-C API and executes Go
parsing, balance checks, and include-aware diagnostics in the simulator runtime.

The following gates apply to the complete local product milestone:

- Golden fixtures produce equivalent normalized entries on the server and
  mobile core.
- Every local write passes valid, invalid, cancellation, crash-recovery, path
  traversal, symlink, and stale-base tests.
- Ten-times-size example ledgers meet the launch and mutation performance
  budget recorded by the test run.
- Widget and Share extensions retain reduced App Group access only.
- SideStore/iLoader renewal preserves the workspace, active revision, and Widget
  namespace on a physical device.
- GitHub conflicts, iCloud conflict versions, and S3 ETag races preserve both
  revisions until the user resolves them.

## Distribution gate

The CPython, Python Beancount and regex combination has been removed from the
app. The embedded runtime is now the GPL-3.0-only rustledger workspace; an owner
distribution decision and a complete audit of the Rust and Go dependencies and
their notices are still required. See `App/LedgerMobile/Runtime/THIRD_PARTY.md`
for pinned sources and bundled notices. Publishing source changes and reporting
private device test results must not be described as public binary release approval.
