import SwiftUI

/// 设置 → 开源许可与致谢: the projects the app is built on and the licence
/// texts the build bundles (scripts/build-beancount-ios.sh,
/// scripts/build-linux-ios.sh, Resources/Fonts and Resources/Terminal). A
/// component whose files are not in this build (the widget-only scheme, a
/// simulator without the built-in Linux) is left out rather than shown empty.
struct AcknowledgementsView: View {
    private let components = AcknowledgedComponent.bundled
    private let crates = RuntimeCrate.bundled

    var body: some View {
        List {
            Section {
                Text("这个 App 建立在 Beancount 的纯文本复式记账格式和它的社区之上。感谢 Martin Blais 设计了 Beancount，感谢 rustledger 的作者们把它用 Rust 重新实现，也感谢下面每个开源项目的维护者。")
                    .balancedFont(size: LedgerType.note)
                    .foregroundStyle(BalancedPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 8)
                    .listRowBackground(BalancedPalette.page)
            } header: {
                TerminalSectionLabel(text: String(localized: "致谢"))
                    .listRowBackground(BalancedPalette.page)
            }

            Section {
                ForEach(components) { component in
                    NavigationLink {
                        LicenseTextView(title: component.name, files: component.files)
                    } label: {
                        row(title: component.name, detail: component.detail)
                    }
                    .listRowBackground(BalancedPalette.page)
                    .accessibilityIdentifier("acknowledgement-\(component.id)")
                }
                if !crates.isEmpty {
                    NavigationLink {
                        RuntimeCratesView(crates: crates)
                    } label: {
                        row(title: String(localized: "账本引擎的 Rust 依赖"),
                            detail: String(localized: "\(crates.count) 个 crate · MIT、Apache-2.0 等"))
                    }
                    .listRowBackground(BalancedPalette.page)
                    .accessibilityIdentifier("acknowledgement-crates")
                }
                if let notice = Bundle.main.url(forResource: "THIRD_PARTY", withExtension: "md",
                                                subdirectory: AcknowledgedComponent.runtimeFolder) {
                    NavigationLink {
                        LicenseTextView(title: String(localized: "第三方组件说明"), files: [notice])
                    } label: {
                        row(title: String(localized: "第三方组件说明"),
                            detail: String(localized: "来源、版本与许可证说明"))
                    }
                    .listRowBackground(BalancedPalette.page)
                    .accessibilityIdentifier("acknowledgement-third-party")
                }
            } header: {
                TerminalSectionLabel(text: String(localized: "开源许可"))
                    .listRowBackground(BalancedPalette.page)
            } footer: {
                Text("内置 Linux 的 Alpine 根文件系统在使用时才下载，不随 App 分发，其中的软件包遵循各自的许可证。")
                    .balancedFont(size: LedgerType.note)
                    .foregroundStyle(BalancedPalette.meta)
                    .listRowBackground(BalancedPalette.page)
            }
        }
        .terminalNativeChrome()
        .navigationTitle(String(localized: "开源许可与致谢"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.ink)
            Text(detail).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
        }
        .frame(minHeight: 48, alignment: .leading)
    }
}

private struct RuntimeCratesView: View {
    let crates: [RuntimeCrate]
    @State private var query = ""

    private var shown: [RuntimeCrate] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return crates }
        return crates.filter { $0.name.localizedCaseInsensitiveContains(needle)
            || $0.license.localizedCaseInsensitiveContains(needle) }
    }

    var body: some View {
        List {
            Section {
                ForEach(shown) { crate in
                    NavigationLink {
                        LicenseTextView(title: crate.name, files: crate.files)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(crate.name).balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.ink)
                                Text(crate.version).balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                            }
                            Text(crate.license).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        }
                        .frame(minHeight: 44, alignment: .leading)
                    }
                    .listRowBackground(BalancedPalette.page)
                }
            } footer: {
                Text("账本引擎静态链接了这些 crate，每个 crate 自带的许可证原文都在 App 里。")
                    .balancedFont(size: LedgerType.note)
                    .foregroundStyle(BalancedPalette.meta)
                    .listRowBackground(BalancedPalette.page)
            }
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

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                ForEach(files, id: \.self) { file in
                    VStack(alignment: .leading, spacing: 8) {
                        if files.count > 1 {
                            Text(file.lastPathComponent)
                                .balancedMono(size: LedgerType.note)
                                .foregroundStyle(BalancedPalette.ink)
                        }
                        Text(verbatim: (try? String(contentsOf: file, encoding: .utf8))
                             ?? String(localized: "无法读取这个文件"))
                            .balancedMono(size: LedgerType.note)
                            .foregroundStyle(BalancedPalette.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(16)
        }
        .background(BalancedPalette.page)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("license-text")
    }
}
