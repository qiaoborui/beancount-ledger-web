import Foundation

/// One project with the licence files the build bundles for it.
struct AcknowledgedComponent: Identifiable {
    let id: String
    let name: String
    let detail: String
    let files: [URL]

    /// The folder scripts/build-beancount-ios.sh fills with the runtime's
    /// crate licences, CRATES.md and THIRD_PARTY.md.
    static let runtimeFolder = "BeancountRuntime-licenses"

    static var bundled: [AcknowledgedComponent] {
        let rustledger = RuntimeCrate.bundled.first { $0.name == "rustledger-core" }?.files ?? []
        let candidates: [AcknowledgedComponent] = [
            .init(id: "rustledger", name: "rustledger",
                  detail: String(localized: "账本解析、记账与校验 · GPL-3.0"), files: rustledger),
            .init(id: "ish", name: "iSH / ShellBox",
                  detail: String(localized: "内置 Linux 的运行环境 · GPL"),
                  files: urls(["ShellBox-LICENSE.md", "ShellBox-LICENSE.IOS"], in: "licenses")),
            .init(id: "swipterm", name: "SwiptermKit",
                  detail: String(localized: "内置 Linux 的运行环境 · GPL"),
                  files: urls(["SwiptermKit-LICENSE"], in: "licenses")),
            .init(id: "xterm", name: "xterm.js",
                  detail: String(localized: "终端显示 · MIT"), files: urls(["xterm-LICENSE.txt"])),
            .init(id: "plex-sans", name: "IBM Plex Sans",
                  detail: String(localized: "界面字体 · SIL Open Font License"), files: urls(["OFL-IBMPlexSans.txt"])),
            .init(id: "plex-mono", name: "IBM Plex Mono",
                  detail: String(localized: "等宽字体 · SIL Open Font License"), files: urls(["OFL-IBMPlexMono.txt"])),
            .init(id: "source-serif", name: "Source Serif 4",
                  detail: String(localized: "衬线字体 · SIL Open Font License"), files: urls(["OFL-SourceSerif4.txt"])),
        ]
        return candidates.filter { !$0.files.isEmpty }
    }

    private static func urls(_ names: [String], in folder: String? = nil) -> [URL] {
        names.compactMap { name in
            let file = name as NSString
            let ext = file.pathExtension
            return Bundle.main.url(forResource: ext.isEmpty ? name : file.deletingPathExtension,
                                   withExtension: ext.isEmpty ? nil : ext, subdirectory: folder)
        }
    }
}

/// A crate linked into the Beancount runtime, as listed in CRATES.md, with
/// the licence files copied from it.
struct RuntimeCrate: Identifiable {
    let name: String
    let version: String
    let license: String
    let files: [URL]
    var id: String { "\(name)-\(version)" }

    static var bundled: [RuntimeCrate] {
        guard let index = Bundle.main.url(forResource: "CRATES", withExtension: "md",
                                          subdirectory: AcknowledgedComponent.runtimeFolder),
              let text = try? String(contentsOf: index, encoding: .utf8) else { return [] }
        return parse(index: text, folder: index.deletingLastPathComponent())
    }

    /// Rows of CRATES.md's table: `| name | version | licence | source |`.
    static func parse(index text: String, folder: URL) -> [RuntimeCrate] {
        text.split(separator: "\n").compactMap { line -> RuntimeCrate? in
            let cells = line.split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count >= 5, !cells[1].isEmpty, cells[1] != "Crate",
                  !cells[1].hasPrefix("---") else { return nil }
            let directory = folder.appendingPathComponent("\(cells[1])-\(cells[2])", isDirectory: true)
            let files = ((try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil)) ?? [])
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            return RuntimeCrate(name: cells[1], version: cells[2], license: cells[3], files: files)
        }
    }
}
