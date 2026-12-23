import Foundation
#if canImport(LedgerCore)
import LedgerCore
#endif

enum LocalLedgerError: LocalizedError, Equatable {
    case runtimeUnavailable
    case invalidConfiguration(String)
    case operationFailed(String)
    case previewRequired
    case staleTransactionCursor
    /// The ledger declares plugins this app does not run, so nothing may
    /// write to it here.
    case readOnly(plugins: [String])

    var errorDescription: String? {
        switch self {
        case .runtimeUnavailable: String(localized: "此版本缺少设备端账本引擎，请安装完整的本地账本版本")
        case let .invalidConfiguration(message), let .operationFailed(message): message
        case .staleTransactionCursor: String(localized: "账本版本已变更，请重新加载交易列表")
        case let .readOnly(plugins):
            String(localized: "账本使用了本机不支持的插件 \(LedgerPluginNames.list(plugins))，目前只能查看，不能修改。")
        case .previewRequired: String(localized: "请刷新账本并预览修改后再保存")
        }
    }
}

struct LocalLedgerEngineRequest: Encodable, Sendable {
    struct ImportFile: Encodable, Sendable { let name: String; let data: Data }
    let version = 1
    var operation = "request"
    let workspaceRoot: String
    let runtimeRoot: String
    let entrypoint: String
    let method: String
    let path: String
    var query: [String: String] = [:]
    var body: BQLCell? = nil
    var importFile: ImportFile? = nil
    var staging = false
    var canonical: BQLCell? = nil
    var modelHandle: String? = nil
    var streamFile: String? = nil
    var sourceVersion: String? = nil
}

/// A process-local JSON boundary. Implementations never open an HTTP listener.
protocol LocalLedgerEngine: Sendable {
    func dispatch(_ request: LocalLedgerEngineRequest) async throws -> Data
    func response(_ request: LocalLedgerEngineRequest) async throws -> LocalLedgerResponse
    /// Best-effort publication hook. The publish validator retains the stage
    /// model it registered; promotion re-binds that model to the new immutable
    /// generation so the first read does not import the canonical stream again.
    /// Implementations must be silent on failure: the caller always keeps the
    /// full re-registration path.
    func promoteRetainedStageModel(ledgerRoot: URL, runtimeRoot: URL, entrypoint: String, generationRoot: URL) async
    /// Releases the retained stage model when a publish is cancelled or fails.
    func discardRetainedStageModel(ledgerRoot: URL, entrypoint: String) async
    /// The registered model of a committed generation, registering it first if
    /// needed, for a caller that reads it outside this engine (the on-device
    /// Agent). `replacing` names a handle the core reported unavailable, which
    /// is dropped first. Nil when the engine has no native models.
    func committedModelHandle(for request: LocalLedgerEngineRequest, replacing stale: String?) async throws -> String?
    /// The plugins the ledger in `workspace` declares and this engine does not
    /// run. Any makes the ledger read-only.
    func unsupportedPlugins(workspace: URL, entrypoint: String) async throws -> [String]
}

extension LocalLedgerEngine {
    func response(_ request: LocalLedgerEngineRequest) async throws -> LocalLedgerResponse {
        LocalLedgerResponse(result: try await dispatch(request))
    }

    // Engines that cannot retain native models still serve every request; the
    // generation then registers through the normal path on its first read.
    func promoteRetainedStageModel(ledgerRoot: URL, runtimeRoot: URL, entrypoint: String, generationRoot: URL) async {}
    func discardRetainedStageModel(ledgerRoot: URL, entrypoint: String) async {}
    func committedModelHandle(for request: LocalLedgerEngineRequest, replacing stale: String?) async throws -> String? { nil }
    func unsupportedPlugins(workspace: URL, entrypoint: String) async throws -> [String] { [] }
}

/// Retain the native envelope until the caller knows its result type. Only the
/// persisted bootstrap presentation/legacy callers need materialized result JSON.
struct LocalLedgerResponse: Sendable {
    private let data: Data
    private let isEnvelope: Bool

    init(result: Data) { data = result; isEnvelope = false }
    init(envelope: Data) { data = envelope; isEnvelope = true }

    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        if isEnvelope { return try LocalLedgerJSON.decodeResult(type, from: data) }
        return try JSONDecoder().decode(type, from: data)
    }

    var modelUnavailable: Bool {
        guard isEnvelope else { return false }
        struct Envelope: Decodable {
            struct Diagnostic: Decodable { let code: String }
            let diagnostics: [Diagnostic]
        }
        return (try? JSONDecoder().decode(Envelope.self, from: data).diagnostics.contains { $0.code == "model.unavailable" }) ?? false
    }

    /// Bound the complete wire response (including a native envelope) before any
    /// JSON decoding. The native page encoder reserves envelope headroom.
    func decodeTransactionPage(maximumBytes: Int? = nil) throws -> LedgerTransactionPage {
        if let maximumBytes, maximumBytes < 0 || data.count > maximumBytes {
            throw LocalLedgerError.operationFailed(String(localized: "交易分页响应超过容量限制"))
        }
        do { return try decode(LedgerTransactionPage.self) }
        catch let error as LocalLedgerError {
            // Interpret conflict only at this endpoint; other mutation conflicts
            // retain their existing error behavior and messages.
            struct Header: Decodable { let status: Int }
            if isEnvelope, case .operationFailed = error,
               (try? JSONDecoder().decode(Header.self, from: data).status) == 409 {
                throw LocalLedgerError.staleTransactionCursor
            }
            throw error
        }
    }

    func decodeBootstrapPage(maximumBytes: Int = 1 << 20) throws -> LocalBootstrapPage {
        // The native result reserves 4KiB for the bridge envelope. Bound the
        // entire response here so a valid near-limit enveloped result still fits.
        guard (0...(1 << 20)).contains(maximumBytes), data.count <= maximumBytes else {
            throw LocalLedgerError.operationFailed(String(localized: "启动分页响应超过容量限制"))
        }
        do { return try decode(LocalBootstrapPage.self) }
        catch let error as LocalLedgerError {
            struct Header: Decodable { let status: Int }
            if isEnvelope, case .operationFailed = error,
               (try? JSONDecoder().decode(Header.self, from: data).status) == 409 {
                throw LocalLedgerError.staleTransactionCursor
            }
            throw error
        }
    }

    func decodeReconciliationSnapshot() throws -> LocalReconciliationSnapshot {
        guard data.count <= 1 << 20 else { throw LocalLedgerError.operationFailed(String(localized: "对账快照响应超过容量限制")) }
        return try decode(LocalReconciliationSnapshot.self)
    }

    func decodeAccountPage() throws -> LedgerAccountPage {
        guard data.count <= 1 << 20 else {
            throw LocalLedgerError.operationFailed(String(localized: "账户分页响应超过容量限制"))
        }
        do { return try decode(LedgerAccountPage.self) }
        catch let error as LocalLedgerError {
            struct Header: Decodable { let status: Int }
            if isEnvelope, case .operationFailed = error,
               (try? JSONDecoder().decode(Header.self, from: data).status) == 409 {
                throw LocalLedgerError.staleTransactionCursor
            }
            throw error
        }
    }

    func resultData() throws -> Data {
        if isEnvelope { return try LocalLedgerJSON.resultData(data) }
        return data
    }
}

/// One committed generation registration remembered by the engine. Committed
/// generation directories are immutable, so a handle stays valid until it is
/// released or the core evicts it.
struct LocalCanonicalHandle: Sendable, Equatable {
    let workspace: String
    let entrypoint: String
    let handle: String
    let version: String
}

/// Pure path/registration matching for the model handles. Managed layouts nest
/// <ledger>/generations/<id>/workspace and <ledger>/staging/<id>/workspace, so a
/// staging request and the committed generation it was cloned from share a
/// ledger root but never a workspace path.
enum LocalModelHandleMatching {
    /// The ledger that owns either managed layout; roots outside them map to
    /// themselves. This matches the Go `localModelLedgerRoot` key.
    static func ledgerRoot(_ workspace: String) -> String {
        let container = URL(fileURLWithPath: workspace).deletingLastPathComponent().deletingLastPathComponent()
        return container.lastPathComponent == "generations" || container.lastPathComponent == "staging"
            ? container.deletingLastPathComponent().path : workspace
    }

    /// The committed registration a staging request may adopt its model from:
    /// same ledger, same entrypoint. Handles are most-recently-used first, so
    /// the first match is the generation currently serving reads.
    static func adoptionSource(in handles: [LocalCanonicalHandle], entrypoint: String,
                               stagingRoot: String) -> LocalCanonicalHandle? {
        let ledger = ledgerRoot(stagingRoot)
        return handles.first { $0.entrypoint == entrypoint && ledgerRoot($0.workspace) == ledger }
    }
}

/// Native control operations configure the runtime or drop cached models. They
/// carry no ledger data, so they are valid standalone requests; the Go
/// dispatcher rejects unknown fields, hence the exact property list.
struct LocalModelControlRequest: Encodable, Sendable {
    let version = 1
    let operation: String
    var modelHandle: String? = nil
    var availableBytes: Int64? = nil
}

/// Recency-ordered committed handles. Pure value logic, so the eviction and
/// memory-pressure policy stays testable without the native core.
struct LocalCanonicalHandleCache {
    private(set) var handles: [LocalCanonicalHandle] = []
    static let limit = 4

    /// One ledger across its immutable generations
    /// (<ledger>/generations/<id>/workspace); other roots key by themselves.
    static func ledgerKey(_ workspace: String) -> String {
        let generations = URL(fileURLWithPath: workspace).deletingLastPathComponent().deletingLastPathComponent()
        return generations.lastPathComponent == "generations" ? generations.path : workspace
    }

    func handle(workspace: String, entrypoint: String) -> LocalCanonicalHandle? {
        handles.first { $0.workspace == workspace && $0.entrypoint == entrypoint }
    }

    /// A committed read is the evidence that its ledger is the one being viewed:
    /// move the hit to the front so a memory warning keeps it and drops the
    /// other ledgers. Registration order alone is stale after switching back to
    /// an already-registered ledger.
    mutating func touch(workspace: String, entrypoint: String) -> LocalCanonicalHandle? {
        guard let index = handles.firstIndex(where: { $0.workspace == workspace && $0.entrypoint == entrypoint }) else {
            return nil
        }
        if index > 0 {
            let hit = handles.remove(at: index)
            handles.insert(hit, at: 0)
        }
        return handles[0]
    }

    mutating func forget(_ handle: String) {
        handles.removeAll { $0.handle == handle }
    }

    /// Insert a newly registered handle and return the handles it supersedes or
    /// pushes beyond the limit.
    mutating func remember(_ handle: LocalCanonicalHandle) -> [String] {
        var released: [String] = []
        handles.removeAll { cached in
            let superseded = cached.entrypoint == handle.entrypoint
                && Self.ledgerKey(cached.workspace) == Self.ledgerKey(handle.workspace)
            if superseded { released.append(cached.handle) }
            return superseded
        }
        handles.insert(handle, at: 0)
        while handles.count > Self.limit {
            released.append(handles.removeLast().handle)
        }
        return released
    }

    /// A memory warning only drops idle ledgers: the current (most recently
    /// used) committed ledger is what the visible view is reading, and dropping
    /// it would force an expensive re-register. Returns the kept handle and the
    /// ones the native core must release.
    mutating func releaseIdleModels() -> (keep: String?, released: [String]) {
        guard let current = handles.first else { return (nil, []) }
        let released = handles.dropFirst().map(\.handle)
        handles = [current]
        return (current.handle, Array(released))
    }
}

/// Tracks the stage model a publish validation retained so promotion can reuse
/// it instead of importing the same canonical stream again. One registration is
/// kept per ledger/entrypoint; retaining again returns the handles the caller
/// must release, so a replaced stage can never be promoted later.
struct LocalStageRetention: Sendable, Equatable {
    struct Entry: Sendable, Equatable {
        let handle: String
        let workspace: String
        let sourceVersion: String
    }

    /// Bounded across ledgers; the publish in progress is always the newest.
    static let limit = 2

    private(set) var entries: [String: Entry] = [:]
    private(set) var order: [String] = []

    static func key(ledgerRoot: String, entrypoint: String) -> String {
        ledgerRoot + "\u{0}" + entrypoint
    }

    func entry(for key: String) -> Entry? { entries[key] }

    /// Records `entry` for `key` and returns every handle that was replaced or
    /// evicted and must therefore be released.
    mutating func retain(_ entry: Entry, for key: String) -> [String] {
        var released: [String] = []
        if let previous = entries[key] {
            released.append(previous.handle)
            order.removeAll { $0 == key }
        }
        entries[key] = entry
        order.append(key)
        while order.count > Self.limit {
            let evicted = order.removeFirst()
            if let stale = entries.removeValue(forKey: evicted) { released.append(stale.handle) }
        }
        return released
    }

    /// Removes and returns the retained stage for `key`, if any.
    mutating func take(_ key: String) -> Entry? {
        order.removeAll { $0 == key }
        return entries.removeValue(forKey: key)
    }
}

actor EmbeddedLocalLedgerEngine: LocalLedgerEngine {
    static let shared = EmbeddedLocalLedgerEngine()

    /// Writes the canonical stream for `workspace` to `output`. The default is
    /// the embedded Python exporter; tests wrap it to observe or pause it.
    typealias CanonicalExporter = @Sendable (_ workspace: URL, _ entrypoint: String, _ output: URL) async throws
        -> EmbeddedBeancountValidator.StreamDescriptor

    // Committed generation directories are immutable. Keep a handle for each of
    // the few most recently used ledgers (the core holds a bounded LRU of the
    // same size and may evict earlier); mutable stages always load their
    // current contents independently. Most recently registered first.
    private var canonicalHandles = LocalCanonicalHandleCache()
    // Stage registrations retained by a publish validation, awaiting promotion.
    private var retainedStages = LocalStageRetention()
    private let gate: LocalModelRequestGate
    private let lane: LocalModelWriterLane
    private let exportCanonical: CanonicalExporter

    init(gate: LocalModelRequestGate = .shared, lane: LocalModelWriterLane = .shared,
         exporter: @escaping CanonicalExporter = { workspace, entrypoint, output in
             try await EmbeddedBeancountValidator.shared.exportCanonical(
                 workspace: workspace, entryFile: entrypoint, to: output)
         }) {
        self.gate = gate
        self.lane = lane
        exportCanonical = exporter
    }

    func unsupportedPlugins(workspace: URL, entrypoint: String) async throws -> [String] {
        try await EmbeddedBeancountValidator.shared.unsupportedPlugins(workspace: workspace, entryFile: entrypoint)
    }

    /// Resolving a committed read also marks that ledger most recently used, so
    /// the memory-pressure eviction keeps the ledger the user is viewing rather
    /// than the one that happened to be registered last.
    private func cachedHandle(_ request: LocalLedgerEngineRequest) -> LocalCanonicalHandle? {
        canonicalHandles.touch(workspace: request.workspaceRoot, entrypoint: request.entrypoint)
    }

    private func forget(_ handle: String) {
        canonicalHandles.forget(handle)
    }
    /// Both retention and promotion derive this key with the same helper, so a
    /// validator's runtime root and the repository's ledger root cannot disagree.
    private static func retentionKey(ledgerRoot: String, entrypoint: String) -> String {
        LocalStageRetention.key(ledgerRoot: LocalModelHandleMatching.ledgerRoot(ledgerRoot), entrypoint: entrypoint)
    }

    /// Record a new committed handle, releasing the one it supersedes (an older
    /// generation of the same ledger) and any beyond the limit.
    private func remember(_ handle: String, version: String, request: LocalLedgerEngineRequest) {
        let entry = LocalCanonicalHandle(workspace: request.workspaceRoot,
            entrypoint: request.entrypoint, handle: handle, version: version)
        // Opt-in measurement recording only (a no-op otherwise): `version` is the
        // digest the native core computed over the ledger sources, which is the
        // ledger identity the report quotes next to the source-tree digest.
        LocalLedgerPerformance.recorder.recordLedgerIdentity(.init(sourceVersion: version))
        for old in canonicalHandles.remember(entry) { releaseHandle(old, request: request) }
    }

    func dispatch(_ request: LocalLedgerEngineRequest) async throws -> Data {
        try await response(request).resultData()
    }

    func response(_ request: LocalLedgerEngineRequest) async throws -> LocalLedgerResponse {
        // Fast path: an already-registered, committed generation is read-only, so
        // pages and analysis reads share the gate instead of queueing. Anything
        // that may register, export or release a handle falls through to the
        // exclusive path below.
        await gate.acquireRead()
        do {
            if let live = try await concurrentResponse(request) {
                await gate.releaseRead()
                return live
            }
        } catch {
            await gate.releaseRead()
            throw error
        }
        await gate.releaseRead()

        // Registration and staging requests write the scratch directory and the
        // stage slot (lane) and change the committed handle table (gate).
        await lane.acquire()
        await gate.acquireWrite()
        do {
            try Task.checkCancellation()
            let result = try await serializedResponse(request)
            await gate.releaseWrite()
            await lane.release()
            return result
        } catch {
            await gate.releaseWrite()
            await lane.release()
            throw error
        }
    }

    /// Serve a request from the live committed handle. Caller must hold the read
    /// lock. The dispatch suspends this actor, so other readers run alongside;
    /// the handle stays valid because only the exclusive gate releases committed
    /// handles, apart from a reader that just saw the same handle reported
    /// unavailable (it then is for every reader). The core also keeps a
    /// resolved model alive for the request that resolved it.
    /// Returns nil when this request needs the exclusive path.
    private func concurrentResponse(_ original: LocalLedgerEngineRequest) async throws -> LocalLedgerResponse? {
        #if canImport(LedgerCore)
        let request = normalized(original)
        guard !request.staging, let cached = cachedHandle(request) else { return nil }
        var small = request
        small.canonical = nil
        small.modelHandle = cached.handle
        let pageInterval = LocalLedgerPerformance.begin(.goPage)
        defer { LocalLedgerPerformance.end(pageInterval) }
        let result = try await Self.nativeResponse(small)
        guard !result.modelUnavailable else {
            // The generation moved or the core evicted the model. Drop the stale
            // handle and redo this request through the exclusive path, which
            // re-registers.
            forget(cached.handle)
            releaseHandle(cached.handle, request: request)
            return nil
        }
        return result
        #else
        // The portable package build has no native core; every request takes the
        // exclusive path, which reports `runtimeUnavailable`.
        return nil
        #endif
    }

    /// Publication validation performs a GET against a mutable stage too, so the
    /// staging scope is derived from the workspace, not only the POST flag.
    private func normalized(_ original: LocalLedgerEngineRequest) -> LocalLedgerEngineRequest {
        var request = original
        let container = URL(fileURLWithPath: request.workspaceRoot)
            .deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
        request.staging = request.staging || container == "staging"
        return request
    }

    /// Caller holds the lane and the exclusive gate.
    private func serializedResponse(_ original: LocalLedgerEngineRequest) async throws -> LocalLedgerResponse {
        #if canImport(LedgerCore)
        let request = normalized(original)
        let handle: String
        if !request.staging, let cached = cachedHandle(request) {
            handle = cached.handle
        } else if request.staging, let adopted = await adoptStageModel(request) {
            // The staged tree is a byte-identical clone of the committed parent
            // generation, so one shallow copy of that model serves this request
            // instead of importing the whole canonical stream again. The adopted
            // registration is one-shot and released below like any stage.
            handle = adopted
        } else {
            let registered = try await register(request)
            handle = registered.handle
            if !request.staging { remember(registered.handle, version: registered.version, request: request) }
        }
        defer { if request.staging { releaseHandle(handle, request: request) } }
        var small = request
        small.canonical = nil
        small.modelHandle = handle
        let pageInterval = LocalLedgerPerformance.begin(.goPage)
        defer { LocalLedgerPerformance.end(pageInterval) }
        let result = try await Self.nativeResponse(small)
        // Fail stale reads safely; do not retry financial writes automatically.
        if result.modelUnavailable {
            forget(handle)
            releaseHandle(handle, request: request)
        }
        return result
        #else
        throw LocalLedgerError.runtimeUnavailable
        #endif
    }

    /// The core keeps a resolved model alive for the reader that resolved it,
    /// so the Agent resolves the handle once per turn and then reads without
    /// holding the gate for the whole (minutes-long) conversation turn.
    func committedModelHandle(for original: LocalLedgerEngineRequest, replacing stale: String?) async throws -> String? {
        #if canImport(LedgerCore)
        let request = normalized(original)
        guard !request.staging else { return nil }
        await lane.acquire()
        await gate.acquireWrite()
        do {
            try Task.checkCancellation()
            if let stale, cachedHandle(request)?.handle == stale {
                forget(stale)
                releaseHandle(stale, request: request)
            }
            let handle: String
            if let cached = cachedHandle(request) {
                handle = cached.handle
            } else {
                let registered = try await register(request)
                remember(registered.handle, version: registered.version, request: request)
                handle = registered.handle
            }
            await gate.releaseWrite()
            await lane.release()
            return handle
        } catch {
            await gate.releaseWrite()
            await lane.release()
            throw error
        }
        #else
        return nil
        #endif
    }

    /// Canonical validation for a staged or imported tree. A successful export
    /// is a successful validation, so the export is kept: the generation this
    /// tree becomes then registers without a second Python pass, and a tree
    /// whose exact bytes were already validated skips the loader entirely.
    /// `retainForPromotion` is only for a tree that is about to be published;
    /// the retained model is then promoted into the generation after commit so
    /// the first read reuses it instead of importing the stream again.
    /// `requiringSupportedPlugins` is for a tree a write in this app produced:
    /// a tree opened, imported or synced may declare unsupported plugins (it is
    /// then read-only), but a write must not introduce one.
    ///
    /// Validation holds the writer lane throughout but never blocks committed
    /// reads for the export. Nothing it does before the retention bookkeeping is
    /// visible to a committed read:
    /// - `model-source` hashes the staged tree. The Go source memo it shares
    ///   with reads is mutex-guarded and keyed by full stat identity.
    /// - The export runs on `EmbeddedBeancountValidator`, whose Rust runtime
    ///   only validation and registration use; committed reads never enter it.
    ///   Output goes to a fresh scratch file that only lane holders create,
    ///   list or delete.
    /// - The stream cache and the stage registration belong to lane holders
    ///   too: committed reads resolve committed handles only, never the stage
    ///   slot, and never read the stream cache.
    /// - Warming builds the stage's own LedgerSnapshot under its own cache
    ///   mutex. Reads of committed models use different caches.
    /// Only the retention bookkeeping, which can release native handles, takes
    /// the gate exclusively, for a few microseconds. Publication still waits
    /// for this whole function, so a tree that fails validation is never
    /// published, and the generation a read sees changes only when the
    /// workspace swaps its revision pointer after validation succeeds.
    func validateCanonical(workspaceRoot: String, runtimeRoot: String, entrypoint: String,
                           retainForPromotion: Bool = false, requiringSupportedPlugins: Bool = false) async throws {
        await lane.acquire()
        do {
            try Task.checkCancellation()
            try await serializedValidateCanonical(workspaceRoot: workspaceRoot, runtimeRoot: runtimeRoot,
                entrypoint: entrypoint, retainForPromotion: retainForPromotion,
                requiringSupportedPlugins: requiringSupportedPlugins)
            await lane.release()
        } catch {
            await lane.release()
            throw error
        }
    }

    /// Caller holds the lane, not the gate.
    private func serializedValidateCanonical(workspaceRoot: String, runtimeRoot: String, entrypoint: String,
                                             retainForPromotion: Bool,
                                             requiringSupportedPlugins: Bool) async throws {
        #if canImport(LedgerCore)
        let interval = LocalLedgerPerformance.begin(.canonicalValidate)
        defer { LocalLedgerPerformance.end(interval) }
        var command = LocalLedgerEngineRequest(workspaceRoot: workspaceRoot, runtimeRoot: runtimeRoot,
            entrypoint: entrypoint, method: "GET", path: "/api/ledger/version")
        command.operation = "model-source"
        struct Version: Decodable { let sourceVersion: String }
        let version = try await Self.nativeResponse(command).decode(Version.self)
        let runtime = URL(fileURLWithPath: runtimeRoot)
        let cache = LocalCanonicalStreamCache(runtimeRoot: runtime)
        if !cache.contains(version.sourceVersion) {
            let directory = runtime.appendingPathComponent("canonical-stream")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard directory.standardizedFileURL.path == directory.resolvingSymlinksInPath().standardizedFileURL.path else {
                throw LocalLedgerError.invalidConfiguration(String(localized: "模型导出目录不允许符号链接"))
            }
            let output = directory.appendingPathComponent(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() + ".records")
            defer { try? FileManager.default.removeItem(at: output) }
            let descriptor = try await exportCanonical(URL(fileURLWithPath: workspaceRoot), entrypoint, output)
            cache.store(output, sourceVersion: version.sourceVersion, descriptor: descriptor)
        }
        // `validate` refuses unsupported plugins with the file and line of
        // each. A missing entry (only a snapshot is cached) scans for them:
        // `validate` also refuses a document whose file is gone, which must
        // not keep a ledger from being written.
        if requiringSupportedPlugins {
            let workspace = URL(fileURLWithPath: workspaceRoot)
            var plugins = cache.unsupportedPlugins(version.sourceVersion)
            if plugins == nil {
                plugins = try await EmbeddedBeancountValidator.shared.unsupportedPlugins(workspace: workspace, entryFile: entrypoint)
            }
            if plugins != [] {
                try await EmbeddedBeancountValidator.shared.validate(workspace: workspace, entryFile: entrypoint)
            }
        }
        if retainForPromotion {
            // Retention is an optimization only: a failure must never block the
            // publication the validator is gating. The generation then simply
            // registers through the full path on its first read.
            try? await retainStageModel(workspaceRoot: workspaceRoot, runtimeRoot: runtimeRoot,
                entrypoint: entrypoint, version: version.sourceVersion)
        }
        #else
        throw LocalLedgerError.runtimeUnavailable
        #endif
    }

    #if canImport(LedgerCore)
    /// A bridge call blocks its thread for as long as Go works, which for a cold
    /// snapshot build or a stream registration is seconds. Running it on the
    /// actor serialized readers the gate admits together and parked a Swift
    /// cooperative-pool thread. This queue takes the blocking call instead, and
    /// the actor suspends meanwhile. The Go side is safe for concurrent reads:
    /// the model registry, each LedgerCache (whose mutex also makes concurrent
    /// first reads join one snapshot build), the source memo and the page cache
    /// are mutex-guarded, built snapshots are immutable, and the Agent already
    /// reads committed models concurrently with the engine.
    private static let nativeQueue = DispatchQueue(label: "LedgerMobile.native-dispatch",
        qos: .userInitiated, attributes: .concurrent)

    private static func nativeResponse(_ request: LocalLedgerEngineRequest) async throws -> LocalLedgerResponse {
        try await withCheckedThrowingContinuation { continuation in
            nativeQueue.async { continuation.resume(with: Result { try nativeResponseNow(request) }) }
        }
    }

    /// Blocking form, kept for control operations that return immediately
    /// (`model-release`, memory limits).
    private static func nativeResponseNow(_ request: LocalLedgerEngineRequest) throws -> LocalLedgerResponse {
        let encoded = try JSONEncoder().encode(request)
        return LocalLedgerResponse(envelope: Data(MobilecoreDispatchJSON(String(decoding: encoded, as: UTF8.self)).utf8))
    }

    private static func nativeControlResponse(_ request: LocalModelControlRequest) throws -> LocalLedgerResponse {
        let encoded = try JSONEncoder().encode(request)
        return LocalLedgerResponse(envelope: Data(MobilecoreDispatchJSON(String(decoding: encoded, as: UTF8.self)).utf8))
    }
    #endif

    /// Reclaim committed models after an iOS memory warning. The exclusive gate
    /// keeps an in-flight read from observing a released handle, and the current
    /// (most recently used) ledger stays registered so the visible view keeps
    /// serving without a canonical re-register. The native side trims its LRU in
    /// one atomic operation instead of a per-handle release loop, so it cannot be
    /// observed half-evicted; staged models are intentionally left alone. It
    /// touches no writer-owned state, so it skips the lane and does not wait
    /// behind a publication's export.
    func releaseIdleModelsForMemoryPressure() async {
        await gate.acquireWrite()
        let plan = canonicalHandles.releaseIdleModels()
        #if canImport(LedgerCore)
        _ = try? Self.nativeControlResponse(
            LocalModelControlRequest(operation: "model-release-idle", modelHandle: plan.keep))
        #else
        _ = plan
        #endif
        await gate.releaseWrite()
    }

    /// Apply the native Go soft heap limit (GOMEMLIMIT) from the shell's
    /// available-memory reading. Called once at launch; a zero or unknown
    /// reading keeps the runtime default. The limit is soft: it targets GC
    /// rather than capping allocations.
    static func configureNativeMemoryLimit(availableBytes: Int64) {
        #if canImport(LedgerCore)
        _ = try? nativeControlResponse(
            LocalModelControlRequest(operation: "memory-limit", availableBytes: availableBytes))
        #endif
    }

    /// Report os_proc_available_memory() during launch, before the first model
    /// registration, when the reading is closest to the process's full budget.
    /// The simulator does not model the device's jetsam budget, so it keeps the
    /// runtime default just like an unknown reading does.
    static func configureNativeMemoryLimitFromSystem() {
        #if os(iOS) && !targetEnvironment(simulator) && canImport(LedgerCore)
        configureNativeMemoryLimit(availableBytes: Int64(os_proc_available_memory()))
        #endif
    }

    #if os(iOS)
    /// The app delegate forwards UIApplication.didReceiveMemoryWarning here:
    /// drop idle ledgers while the current one keeps working.
    static func handleMemoryPressure() {
        Task { await shared.releaseIdleModelsForMemoryPressure() }
    }
    #endif

    /// `model-release` needs the native core; without it there is no handle to
    /// release either. Releasing only drops a registry entry, so it stays a
    /// synchronous call and never suspends a bookkeeping loop.
    private func releaseHandle(_ handle: String, request: LocalLedgerEngineRequest) {
        #if canImport(LedgerCore)
        var command = request
        command.operation = "model-release"
        command.modelHandle = handle
        command.body = nil; command.importFile = nil; command.canonical = nil
        _ = try? Self.nativeResponseNow(command)
        #endif
    }

    #if canImport(LedgerCore)

    private func register(_ request: LocalLedgerEngineRequest) async throws -> (handle: String, version: String) {
        let interval = LocalLedgerPerformance.begin(.goRegister)
        defer { LocalLedgerPerformance.end(interval) }
        var command = request
        command.operation = "model-source"
        command.body = nil; command.importFile = nil; command.canonical = nil; command.modelHandle = nil
        struct Version: Decodable { let sourceVersion: String }
        let version = try await Self.nativeResponse(command).decode(Version.self).sourceVersion
        return (try await registerCanonicalModel(command, version: version), version)
    }

    /// Registers `version` from its cached snapshot when there is one, and
    /// otherwise from the canonical stream (cached or freshly exported). After a
    /// stream registration Go leaves an equivalent `<stem>.snap1` next to it;
    /// that is kept in the build-scoped cache so the next registration of the
    /// same source skips NDJSON parsing. A snapshot Go refuses is dropped and the
    /// stream path runs as before, so the snapshot can only ever save time.
    /// Caller holds the lane.
    private func registerCanonicalModel(_ request: LocalLedgerEngineRequest, version: String) async throws -> String {
        struct Registration: Decodable { let handle: String }
        var command = request
        command.operation = "model-register"
        command.sourceVersion = version
        command.body = nil; command.importFile = nil; command.canonical = nil; command.modelHandle = nil
        let cache = LocalCanonicalStreamCache(runtimeRoot: URL(fileURLWithPath: request.runtimeRoot))
        if let snapshot = try canonicalSnapshotScratch(runtimeRoot: request.runtimeRoot, version: version, cache: cache) {
            defer { try? FileManager.default.removeItem(at: snapshot.url) }
            try Task.checkCancellation()
            command.streamFile = snapshot.name
            if let handle = try? await Self.nativeResponse(command).decode(Registration.self).handle {
                return handle
            }
            cache.remove(version, format: .snapshot)
        }
        let scratch = try await canonicalStreamScratch(workspaceRoot: request.workspaceRoot,
            runtimeRoot: request.runtimeRoot, entrypoint: request.entrypoint, version: version)
        let written = scratch.url.deletingPathExtension().appendingPathExtension(LocalCanonicalStreamCache.Format.snapshot.rawValue)
        defer {
            try? FileManager.default.removeItem(at: scratch.url)
            try? FileManager.default.removeItem(at: written)
        }
        try Task.checkCancellation()
        command.streamFile = scratch.name
        let handle = try await Self.nativeResponse(command).decode(Registration.self).handle
        cache.storeSnapshot(written, sourceVersion: version)
        return handle
    }

    struct CanonicalStreamScratch {
        let name: String
        let url: URL
    }

    /// Links the cached snapshot for `version` into the owned scratch directory,
    /// or returns nil when there is none.
    private func canonicalSnapshotScratch(runtimeRoot: String, version: String,
                                          cache: LocalCanonicalStreamCache) throws -> CanonicalStreamScratch? {
        guard cache.contains(version, format: .snapshot) else { return nil }
        let directory = try canonicalScratchDirectory(runtimeRoot: runtimeRoot)
        let name = Self.scratchToken() + "." + LocalCanonicalStreamCache.Format.snapshot.rawValue
        let output = directory.appendingPathComponent(name)
        guard cache.restore(version, format: .snapshot, to: output) else { return nil }
        return CanonicalStreamScratch(name: name, url: output)
    }

    private static func scratchToken() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    /// The owned `canonical-stream` scratch directory, emptied of earlier
    /// scratch files. All exporter/ingestion work is serialized by the
    /// process-wide writer lane, so no other writer's file is in flight here.
    /// Only exact owned scratch names (`<32 hex>.records` and the `<32 hex>.snap1`
    /// Go writes beside them) are removed; imports/receipts stay untouched.
    private func canonicalScratchDirectory(runtimeRoot: String) throws -> URL {
        let runtime = URL(fileURLWithPath: runtimeRoot)
        let directory = runtime.appendingPathComponent("canonical-stream")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard directory.standardizedFileURL.path == directory.resolvingSymlinksInPath().standardizedFileURL.path else {
            throw LocalLedgerError.invalidConfiguration(String(localized: "模型导出目录不允许符号链接"))
        }
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) {
            let name = file.lastPathComponent
            let token = String(name.prefix(32))
            guard (name.count == 40 && name.hasSuffix(".records")) || (name.count == 38 && name.hasSuffix(".snap1")),
                  token.allSatisfy({ "0123456789abcdef".contains($0) }) else { continue }
            let attributes = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else {
                throw LocalLedgerError.invalidConfiguration(String(localized: "模型临时文件无效"))
            }
            try FileManager.default.removeItem(at: file)
        }
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: directory.path)
        #endif
        return directory
    }

    /// Links (or exports) the canonical stream for `version` into the owned
    /// scratch directory.
    private func canonicalStreamScratch(workspaceRoot: String, runtimeRoot: String, entrypoint: String,
                                        version: String) async throws -> CanonicalStreamScratch {
        let runtime = URL(fileURLWithPath: runtimeRoot)
        let directory = try canonicalScratchDirectory(runtimeRoot: runtimeRoot)
        let name = Self.scratchToken() + ".records"
        let output = directory.appendingPathComponent(name)
        // Same source bytes, same bundled runtime: reuse the earlier export
        // instead of re-running the Python loader over the whole ledger.
        let cache = LocalCanonicalStreamCache(runtimeRoot: runtime)
        if !cache.restore(version, to: output) {
            let descriptor = try await exportCanonical(URL(fileURLWithPath: workspaceRoot), entrypoint, output)
            cache.store(output, sourceVersion: version, descriptor: descriptor)
        }
        return CanonicalStreamScratch(name: name, url: output)
    }

    /// Adopts the committed parent generation's model as this staging request's
    /// one-shot model when both trees provably hold the same bytes. Any missing
    /// precondition returns nil and the caller registers from scratch.
    private func adoptStageModel(_ request: LocalLedgerEngineRequest) async -> String? {
        guard let committed = LocalModelHandleMatching.adoptionSource(in: canonicalHandles.handles,
            entrypoint: request.entrypoint, stagingRoot: request.workspaceRoot) else { return nil }
        var command = request
        command.operation = "model-adopt"
        command.modelHandle = committed.handle
        command.sourceVersion = committed.version
        command.staging = true
        command.canonical = nil; command.body = nil; command.importFile = nil
        struct Adoption: Decodable { let handle: String }
        guard let adopted = try? await Self.nativeResponse(command).decode(Adoption.self) else { return nil }
        return adopted.handle
    }

    /// Registers the publish candidate's final staged content and keeps it until
    /// publication promotes it. Only stage trees qualify: a generation tree is
    /// already committed, and a preview that is never confirmed discards it.
    /// Caller holds the lane; see `validateCanonical` for why the registration
    /// and the warm-up need not exclude committed reads.
    private func retainStageModel(workspaceRoot: String, runtimeRoot: String, entrypoint: String,
                                  version: String) async throws {
        let container = URL(fileURLWithPath: workspaceRoot)
            .deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
        guard container == "staging" else { return }
        // Same ledger root the repository passes to promotion/discard
        // (workspace.rootDirectory); retentionKey normalizes both sides.
        let ledgerRoot = LocalModelHandleMatching.ledgerRoot(workspaceRoot)
        let key = Self.retentionKey(ledgerRoot: ledgerRoot, entrypoint: entrypoint)
        if let existing = retainedStages.entry(for: key),
           existing.workspace == workspaceRoot, existing.sourceVersion == version {
            return
        }
        var command = LocalLedgerEngineRequest(workspaceRoot: workspaceRoot, runtimeRoot: runtimeRoot,
            entrypoint: entrypoint, method: "GET", path: "/api/ledger/version")
        command.staging = true
        let registerInterval = LocalLedgerPerformance.begin(.goModelRegister)
        let handle: String
        do {
            handle = try await registerCanonicalModel(command, version: version)
            LocalLedgerPerformance.end(registerInterval)
        } catch {
            LocalLedgerPerformance.end(registerInterval)
            throw error
        }
        // Build the stage's derived snapshot now, while reads keep running, so
        // promotion hands the generation a warm cache and the first read after
        // the save does not rebuild it. Best effort: without it the core starts
        // the same build when it promotes.
        var warm = command
        warm.operation = "model-warm"
        warm.modelHandle = handle
        _ = try? await Self.nativeResponse(warm)
        command.operation = "model-register"
        command.sourceVersion = version
        let entry = LocalStageRetention.Entry(handle: handle, workspace: workspaceRoot, sourceVersion: version)
        // Releasing a displaced stage changes the native handle table.
        await gate.acquireWrite()
        for released in retainedStages.retain(entry, for: key) {
            releaseHandle(released, request: command)
        }
        await gate.releaseWrite()
    }
    #endif

    /// Promotes the retained stage model into the just-published generation.
    /// Every failure releases the retained stage and leaves the generation to
    /// register through the full path; callers never observe an error.
    func promoteRetainedStageModel(ledgerRoot: URL, runtimeRoot: URL, entrypoint: String, generationRoot: URL) async {
        #if canImport(LedgerCore)
        await lane.acquire()
        await gate.acquireWrite()
        let key = Self.retentionKey(ledgerRoot: ledgerRoot.path, entrypoint: entrypoint)
        if let retained = retainedStages.take(key) {
            var command = LocalLedgerEngineRequest(workspaceRoot: generationRoot.path, runtimeRoot: runtimeRoot.path,
                entrypoint: entrypoint, method: "GET", path: "/api/ledger/version")
            command.operation = "model-promote"
            command.modelHandle = retained.handle
            command.sourceVersion = retained.sourceVersion
            struct Registration: Decodable { let handle: String }
            if let promoted = try? await Self.nativeResponse(command).decode(Registration.self) {
                remember(promoted.handle, version: retained.sourceVersion, request: command)
            } else {
                releaseHandle(retained.handle, request: command)
            }
        }
        await gate.releaseWrite()
        await lane.release()
        #endif
    }

    func discardRetainedStageModel(ledgerRoot: URL, entrypoint: String) async {
        #if canImport(LedgerCore)
        await lane.acquire()
        await gate.acquireWrite()
        let key = Self.retentionKey(ledgerRoot: ledgerRoot.path, entrypoint: entrypoint)
        if let retained = retainedStages.take(key) {
            let command = LocalLedgerEngineRequest(workspaceRoot: ledgerRoot.path,
                runtimeRoot: ledgerRoot.appendingPathComponent("runtime").path,
                entrypoint: entrypoint, method: "GET", path: "/api/ledger/version")
            releaseHandle(retained.handle, request: command)
        }
        await gate.releaseWrite()
        await lane.release()
        #endif
    }

    /// Test seam: whether a stage is retained for `ledgerRoot`/`entrypoint`.
    func hasRetainedStage(ledgerRoot: URL, entrypoint: String) -> Bool {
        retainedStages.entry(for: Self.retentionKey(ledgerRoot: ledgerRoot.path, entrypoint: entrypoint)) != nil
    }

}

/// Keep large bridge payloads in JSON form. BQLCell remains the typed value for
/// user queries; decoding every ledger field into it adds a full recursive pass.
enum LocalLedgerJSON {
    static func requestData(_ request: LocalLedgerEngineRequest, canonical: Data) throws -> Data {
        var request = request
        request.canonical = nil
        var encoded = try JSONEncoder().encode(request)
        // Both fragments are encoder-produced JSON objects. Splice the model
        // without decoding/re-encoding thousands of booked entries per page.
        encoded.removeLast()
        encoded.append(Data(",\"canonical\":".utf8))
        encoded.append(canonical)
        encoded.append(UInt8(ascii: "}"))
        return encoded
    }

    private struct TypedEnvelope<T: Decodable>: Decodable {
        let result: T
        private enum Keys: String, CodingKey { case ok, status, diagnostics, result }
        private struct Diagnostic: Decodable { let message: String }
        private struct Failure: Decodable { let error: String? }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            let ok = try container.decode(Bool.self, forKey: .ok)
            let status = try container.decode(Int.self, forKey: .status)
            // Preserve strict diagnostic types and result.error precedence.
            let diagnostics = try container.decodeIfPresent([Diagnostic].self, forKey: .diagnostics)
            guard ok, (200..<300).contains(status) else {
                let failure = try? container.decode(Failure.self, forKey: .result)
                throw LocalLedgerError.operationFailed(failure?.error
                    ?? diagnostics?.map(\.message).joined(separator: "\n")
                    ?? String(localized: "本地账本操作失败"))
            }
            // superDecoder supplies null for an absent result, matching the
            // legacy resultData path; Optional<T> can decode it, concrete T fails.
            let value = try container.superDecoder(forKey: .result).singleValueContainer()
            result = try value.decode(T.self)
        }
    }

    static func decodeResult<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try JSONDecoder().decode(TypedEnvelope<T>.self, from: data).result
    }

    static func resultData(_ data: Data) throws -> Data {
        struct Envelope: Decodable {
            struct Diagnostic: Decodable { let message: String }
            let ok: Bool
            let status: Int
            let diagnostics: [Diagnostic]?
        }
        // Decode only the small header with strict types; preserve result
        // integers and nested JSON without a BQLCell/Double round trip.
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard envelope.ok, (200..<300).contains(envelope.status) else {
            let result = object?["result"] as? [String: Any]
            let message = result?["error"] as? String
                ?? envelope.diagnostics?.map(\.message).joined(separator: "\n")
                ?? String(localized: "本地账本操作失败")
            throw LocalLedgerError.operationFailed(message)
        }
        return try JSONSerialization.data(withJSONObject: object?["result"] ?? NSNull(), options: [.fragmentsAllowed])
    }
}
