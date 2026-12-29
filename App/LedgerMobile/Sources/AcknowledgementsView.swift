import SwiftUI

/// 设置 → 开源许可与致谢: the projects the app is built on and the licence
/// texts the build bundles (scripts/build-beancount-ios.sh,
/// scripts/build-linux-ios.sh, Resources/Fonts and Resources/Terminal). A
/// component whose files are not in this build (the widget-only scheme, a
/// simulator without the built-in Linux) is left out rather than shown empty.
struct AcknowledgementsView: View {
    private let components = AcknowledgedComponent.bundled
    private let crates = RuntimeCrate.bundled

    @State private var opened: Page?

    private enum Page: Hashable {
        case license(title: String, files: [URL])
        case crates
    }

    var body: some View {
        LedgerUIFormPage(style: .plain, sections: sections)
        .terminalNativeChrome()
        .navigationTitle(String(localized: "开源许可与致谢"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $opened) { page in
            switch page {
            case let .license(title, files): LicenseTextView(title: title, files: files)
            case .crates: RuntimeCratesView(crates: crates)
            }
        }
    }

    private var sections: [LedgerUIFormSection] {
        func row(_ id: String, _ title: String, _ detail: String, _ page: Page) -> LedgerUIFormItem {
            .row(LedgerUIFormRow(id: id, title: title, detail: detail, end: .disclosure, tap: LedgerUIFormAction { opened = page }, least: 78))
        }
        var items = components.map { row("acknowledgement-\($0.id)", $0.name, $0.detail, .license(title: $0.name, files: $0.files)) }
        if !crates.isEmpty {
            items.append(row("acknowledgement-crates", String(localized: "账本引擎的 Rust 依赖"),
                             String(localized: "\(crates.count) 个 crate · MIT、Apache-2.0 等"), .crates))
        }
        if let notice = Bundle.main.url(forResource: "THIRD_PARTY", withExtension: "md",
                                        subdirectory: AcknowledgedComponent.runtimeFolder) {
            items.append(row("acknowledgement-third-party", String(localized: "第三方组件说明"), String(localized: "来源、版本与许可证说明"),
                             .license(title: String(localized: "第三方组件说明"), files: [notice])))
        }
        let thanks = String(localized: "这个 App 建立在 Beancount 的纯文本复式记账格式和它的社区之上。感谢 Martin Blais 设计了 Beancount，感谢 rustledger 的作者们把它用 Rust 重新实现，也感谢下面每个开源项目的维护者。")
        return [
            LedgerUIFormSection(id: "thanks", header: String(localized: "致谢"), items: [
                .content(id: "thanks-text", LedgerUIFormWords(
                    text: thanks, token: .secondary, insets: NSDirectionalEdgeInsets(top: 23, leading: 16, bottom: 23, trailing: 16)), ruled: true),
            ]),
            LedgerUIFormSection(id: "licenses", header: String(localized: "开源许可"),
                                footer: String(localized: "内置 Linux 的 Alpine 根文件系统在使用时才下载，不随 App 分发，其中的软件包遵循各自的许可证。"),
                                items: items),
        ]
    }
}

private struct RuntimeCratesView: View {
    let crates: [RuntimeCrate]
    @State private var query = ""
    @State private var opened: String?

    private var shown: [RuntimeCrate] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return crates }
        return crates.filter { $0.name.localizedCaseInsensitiveContains(needle)
            || $0.license.localizedCaseInsensitiveContains(needle) }
    }

    var body: some View {
        LedgerUIFormPage(style: .plain, sections: [
            LedgerUIFormSection(id: "crates", footer: String(localized: "账本引擎静态链接了这些 crate，每个 crate 自带的许可证原文都在 App 里。"),
                                items: shown.map { crate in
                .row(LedgerUIFormRow(id: crate.id, title: crate.name, aside: crate.version, detail: crate.license, end: .disclosure,
                                     tap: LedgerUIFormAction { opened = crate.id }))
            }),
        ])
        .navigationDestination(item: $opened) { id in
            if let crate = crates.first(where: { $0.id == id }) { LicenseTextView(title: crate.name, files: crate.files) }
        }
        .terminalNativeChrome()
        .searchable(text: $query, prompt: Text("搜索 crate 或许可证"))
        .navigationTitle(String(localized: "Rust 依赖"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The full text of one or more licence files, one after another.
private struct LicenseTextView: View {
    let title: String
    let files: [URL]
    @State private var parts: [LedgerUITextPageController.Part] = []
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        LedgerUIKitPage(make: { LedgerUITextPageController(identifier: "license-text") }, update: { controller in
            controller.show(parts, typeSize: dynamicTypeSize)
        })
        .background(BalancedPalette.page.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard parts.isEmpty else { return }
            parts = files.map { file in
                .init(heading: files.count > 1 ? file.lastPathComponent : nil,
                      text: (try? String(contentsOf: file, encoding: .utf8)) ?? String(localized: "无法读取这个文件"))
            }
        }
    }
}
