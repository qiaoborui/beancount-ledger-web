import CryptoKit
import Foundation

/// One version of a file in a ledger. A replaced file has another size or date.
struct LedgerDocumentFileVersion: Hashable, Sendable {
    let path: String
    let bytes: Int?
    let modified: Date?

    /// A digest, since a document's name can say what it is.
    fileprivate var digest: String {
        let date = modified.map { String($0.timeIntervalSinceReferenceDate) } ?? ""
        let text = [path, bytes.map(String.init) ?? "", date].joined(separator: "\0")
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// One drawing of a file.
struct LedgerDocumentThumbnailKey: Hashable, Sendable {
    let ledgerID: UUID
    let file: LedgerDocumentFileVersion
    /// In pixels.
    let width: Int
    let height: Int
}

/// Drawn thumbnails on disk, one folder for each ledger. They show what the
/// documents say, so they stay in the app's own Library/Caches, which is in no
/// backup and no synced folder, and cannot be read while the device is locked.
/// Losing one only means drawing it again.
actor LedgerDocumentThumbnailStore {
    static let shared = LedgerDocumentThumbnailStore(root: defaultRoot)
    private static let defaultRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LedgerDocumentThumbnails", isDirectory: true)

    private let root: URL
    private let maximumBytes: Int
    private let savesPerTrim: Int
    private var savesUntilTrim = 0

    init(root: URL, maximumBytes: Int = 64 * 1024 * 1024, savesPerTrim: Int = 50) {
        self.root = root
        self.maximumBytes = maximumBytes
        self.savesPerTrim = savesPerTrim
    }

    func data(for key: LedgerDocumentThumbnailKey) -> Data? {
        let file = url(for: key)
        guard let data = try? Data(contentsOf: file) else { return nil }
        // `trim` drops the ones unused for longest.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return data
    }

    func save(_ data: Data, for key: LedgerDocumentThumbnailKey) {
        let file = url(for: key)
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .ledgerProtected)
        } catch { return }
        if savesUntilTrim == 0 {
            trim()
            savesUntilTrim = savesPerTrim
        }
        savesUntilTrim -= 1
    }

    /// Drops the drawings of files that were deleted or replaced, whether here
    /// or by a sync.
    func prune(ledgerID: UUID, keeping files: [LedgerDocumentFileVersion]) {
        let folder = folder(ledgerID)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path), !names.isEmpty else { return }
        let kept = Set(files.map(\.digest))
        for name in names where !kept.contains(String(name.prefix(while: { $0 != "-" }))) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    func remove(ledgerID: UUID) {
        try? FileManager.default.removeItem(at: folder(ledgerID))
    }

    private func folder(_ ledgerID: UUID) -> URL {
        root.appendingPathComponent(ledgerID.uuidString, isDirectory: true)
    }

    private func url(for key: LedgerDocumentThumbnailKey) -> URL {
        folder(key.ledgerID).appendingPathComponent("\(key.file.digest)-\(key.width)x\(key.height)")
    }

    private func trim() {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys)) else { return }
        let files = enumerator.compactMap { item -> (url: URL, bytes: Int, used: Date)? in
            guard let url = item as? URL, let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
        var total = 0
        for file in files.sorted(by: { $0.used > $1.used }) {
            total += file.bytes
            if total > maximumBytes { try? FileManager.default.removeItem(at: file.url) }
        }
    }
}
