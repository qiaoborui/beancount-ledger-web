import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Watches a linked Beancount folder and calls `onChange` once per settled
/// burst of external changes (`DiskChangeDebouncer`).
///
/// Kernel vnode sources on every directory and tracked file give quick
/// notice of saves, atomic replaces, additions, removals and renames; a poll
/// of the folder's file stamps every few seconds catches anything they miss
/// (a file system without vnode events, a source lost to a replace). An event
/// only counts once the tracked files' stamps really changed, so reading the
/// folder never wakes itself. All state lives on one serial queue.
final class DiskFolderWatcher: @unchecked Sendable {
    private let folder: URL
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "ledger.disk-folder-watcher", qos: .utility)
    private let pollInterval: TimeInterval
    private let maximumSources: Int
    private var sources: [DispatchSourceFileSystemObject] = []
    private var pollTimer: DispatchSourceTimer?
    private var pendingFire: DispatchWorkItem?
    private var debouncer = DiskChangeDebouncer()
    private var stamps: [String: DiskFolderDigest.Stamp]?
    private var accessing = false
    private var running = false
    private var observer: NSObjectProtocol?
    private let configurationID: UUID?

    init(folder: URL, configurationID: UUID? = nil, pollInterval: TimeInterval = 3, maximumSources: Int = 512,
         onChange: @escaping @Sendable () -> Void) {
        self.folder = folder
        self.configurationID = configurationID
        self.pollInterval = pollInterval
        self.maximumSources = maximumSources
        self.onChange = onChange
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func start() {
        if let configurationID {
            // The app's own writes into the folder wait out a short window, so
            // they cost one quiet check rather than one per file event.
            observer = NotificationCenter.default.addObserver(forName: DiskFolderLocalStorage.willWriteNotification,
                                                              object: nil, queue: nil) { [weak self] note in
                guard let id = note.object as? UUID, id == configurationID else { return }
                self?.suppress(for: 1)
            }
        }
        queue.async { [self] in
            guard !running else { return }
            running = true
            accessing = folder.startAccessingSecurityScopedResource()
            stamps = try? DiskFolderDigest.stamps(in: folder)
            rebuildSources()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + pollInterval, repeating: pollInterval, leeway: .milliseconds(500))
            timer.setEventHandler { [weak self] in self?.checkStamps() }
            timer.resume()
            pollTimer = timer
        }
    }

    func stop() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
        queue.async { [self] in
            guard running else { return }
            running = false
            pollTimer?.cancel()
            pollTimer = nil
            pendingFire?.cancel()
            pendingFire = nil
            cancelSources()
            if accessing { folder.stopAccessingSecurityScopedResource() }
            accessing = false
        }
    }

    /// Treats the folder as changed now, e.g. when the app returns to the front.
    func poke() {
        queue.async { [self] in
            guard running else { return }
            stamps = try? DiskFolderDigest.stamps(in: folder)
            record()
        }
    }

    func suppress(for interval: TimeInterval) {
        queue.async { [self] in
            debouncer.suppress(until: Date().addingTimeInterval(interval))
            schedule()
        }
    }

    // MARK: Queue-confined

    private func checkStamps() {
        guard running else { return }
        let current = try? DiskFolderDigest.stamps(in: folder)
        guard current != stamps else { return }
        // A new or atomically replaced file needs a source on its new inode.
        let previous = stamps ?? [:]
        let replaced = current.map { $0.contains { path, stamp in previous[path]?.inode != stamp.inode } } ?? true
        let removed = previous.keys.contains { current?[$0] == nil }
        stamps = current
        if replaced || removed { rebuildSources() }
        record()
    }

    private func record() {
        debouncer.record(at: Date())
        schedule()
    }

    private func schedule() {
        pendingFire?.cancel()
        guard let deadline = debouncer.deadline else { return }
        let work = DispatchWorkItem { [weak self] in self?.fireIfDue() }
        pendingFire = work
        queue.asyncAfter(deadline: .now() + max(0, deadline.timeIntervalSinceNow), execute: work)
    }

    private func fireIfDue() {
        guard running else { return }
        if debouncer.fire(at: Date()) {
            onChange()
        } else {
            schedule()
        }
    }

    private func cancelSources() {
        for source in sources { source.cancel() }
        sources = []
    }

    /// One source per directory (entries added, removed, renamed) and per
    /// tracked file (written, replaced, deleted), up to `maximumSources`.
    private func rebuildSources() {
        cancelSources()
        #if canImport(Darwin)
        var paths: [String] = [folder.path]
        if let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                           options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            while let url = enumerator.nextObject() as? URL, paths.count < maximumSources {
                if DiskFolderPaths.ignoredDirectories.contains(url.lastPathComponent) {
                    enumerator.skipDescendants()
                    continue
                }
                paths.append(url.path)
            }
        }
        for path in paths {
            let descriptor = open(path, O_EVTONLY)
            guard descriptor >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                eventMask: [.write, .extend, .delete, .rename, .link, .revoke, .attrib], queue: queue)
            source.setEventHandler { [weak self] in self?.checkStamps() }
            source.setCancelHandler { close(descriptor) }
            source.resume()
            sources.append(source)
        }
        #endif
    }
}
