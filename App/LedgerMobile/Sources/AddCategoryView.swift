import SwiftUI
import UIKit

struct AddCategoryView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var selectedKind: CategoryKind
    @State private var selectedSection: CategorySectionPreset
    @State private var selectedItem: CategoryItemPreset?
    @State private var isCustom: Bool
    /// The subject the page asked for when it is one of the ledger's own.
    private let ledgerSection: CategorySectionPreset?

    /// - Parameter initialSection: the subject to add to; the kind's first when nil.
    init(initialKind: CategoryKind = .expense, initialSection: CategorySectionPreset? = nil) {
        let presets = CategoryPresets.sections(for: initialKind)
        let section = initialSection ?? presets[0]
        ledgerSection = presets.contains(section) ? nil : section
        _selectedKind = State(initialValue: initialKind)
        _selectedSection = State(initialValue: section)
        _selectedItem = State(initialValue: nil)
        _isCustom = State(initialValue: section.items.isEmpty)
    }

    @State private var customName: String = ""

    // 高级选项
    @State private var showAdvanced: Bool = false
    @State private var isCustomPathEdited: Bool = false
    @State private var manualCategoryPath: String = ""

    @State private var isSubmitting: Bool = false
    @State private var errorMessage: String? = nil

    private var availableSections: [CategorySectionPreset] {
        let presets = CategoryPresets.sections(for: selectedKind)
        guard let ledgerSection, ledgerSection.kind == selectedKind else { return presets }
        return [ledgerSection] + presets
    }

    /// The subject's presets the ledger has not opened yet.
    private var availableItems: [CategoryItemPreset] {
        let opened = Set((session.ledger?.accounts ?? []).map(\.account))
        return selectedSection.items.filter { !opened.contains("\(selectedSection.rootAccount):\($0.code)") }
    }

    private func select(_ section: CategorySectionPreset) {
        selectedSection = section
        selectedItem = nil
        isCustom = availableItems.isEmpty
        isCustomPathEdited = false
    }

    private var effectiveName: String {
        if isCustom {
            return customName.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let item = selectedItem {
            return item.name
        }
        return customName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var calculatedPath: String {
        if isCustomPathEdited && !manualCategoryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return manualCategoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return BeancountNaming.buildCategoryPath(
            kind: selectedKind,
            sectionCode: selectedSection.code,
            itemCode: isCustom ? nil : selectedItem?.code,
            customName: customName
        )
    }

    private var isPathValid: Bool {
        BeancountNaming.isValidAccountPath(calculatedPath)
    }

    private var canSubmit: Bool {
        !effectiveName.isEmpty && isPathValid && !isSubmitting
    }

    /// Ledger-inception date, matching AddAccountView: a category opened today
    /// would make bean-check reject any backdated entry booked to it.
    private static let openDate = "1970-01-01"
    /// Categories carry no currency constraint; the server only defaults
    /// Assets/Liabilities to CNY.
    private static let openCurrency = ""

    /// Built from the exact values `submit()` sends, so the preview cannot drift.
    private var openDirectivePreview: String {
        let currency = Self.openCurrency.trimmingCharacters(in: .whitespacesAndNewlines)
        let line = "\(Self.openDate) open \(calculatedPath)"
        return currency.isEmpty ? line : "\(line) \(currency)"
    }

    var body: some View {
        NavigationStack {
            LedgerUICardFormPage(margin: 20, top: 6, parts: parts,
                                 // The name is what a refused save asks to change; it stands clear of the toast.
                                 reveal: errorMessage != nil && isCustom ? "name" : nil, room: errorMessage == nil ? 0 : 136)
            .ledgerToast($errorMessage)
            .onChange(of: selectedKind) { _, newKind in
                if let first = CategoryPresets.sections(for: newKind).first { select(first) }
            }
            .navigationTitle("新建分类")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSubmitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSubmitting ? "正在保存..." : "保存") {
                        Task { await submit() }
                    }
                    .disabled(!canSubmit)
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("category-add-save")
                }
            }
            .onAppear { if availableItems.isEmpty { isCustom = true } }
        }
    }

    // MARK: The page's parts

    private var parts: [LedgerUICardPart] {
        let sections = availableSections
        var parts: [LedgerUICardPart] = [
            .content(id: "kind", LedgerUISegmentsBar.kinds($selectedKind, identifier: "category-add-kind-")),
            .label(String(localized: "上级科目")),
            .card(id: "parent", [.entry(LedgerUICardEntry(
                id: "category-add-parent", symbol: selectedSection.icon, title: selectedSection.name, detail: selectedSection.rootAccount, chevron: true,
                menu: sections.map(\.name), choose: LedgerUIFormAction { select(sections[$0]) }))]),
            .label(String(localized: "子分类")),
            .content(id: "items", LedgerUITileGrid(tiles: availableItems.map(tile) + [customTile], large: dynamicTypeSize.isAccessibilitySize)),
        ]
        if isCustom {
            parts.append(.content(id: "name", LedgerUIInputBox(
                id: "category-add-name", placeholder: String(localized: "输入自定义分类名称（例如：私教课）"), text: customName,
                change: LedgerUIFormAction {
                    customName = $0
                    isCustomPathEdited = false
                }), gap: 10))
        }
        if !effectiveName.isEmpty, !isPathValid {
            parts.append(.content(id: "invalid", LedgerUILine(text: String(localized: "路径无效"), token: .expense, side: 16), gap: 8))
        }
        parts.append(.content(id: "path", CategoryPathCard(
            open: showAdvanced, path: calculatedPath, preview: openDirectivePreview,
            name: effectiveName.isEmpty ? String(localized: "（空）") : effectiveName, edited: isCustomPathEdited,
            fold: LedgerUIFormAction { showAdvanced.toggle() },
            write: LedgerUIFormAction {
                manualCategoryPath = $0
                isCustomPathEdited = true
            },
            restore: LedgerUIFormAction {
                isCustomPathEdited = false
                manualCategoryPath = ""
            }), gap: 14))
        return parts
    }

    private func tile(_ item: CategoryItemPreset) -> LedgerUITile {
        LedgerUITile(id: "category-add-item-\(item.id)", symbol: item.icon, title: item.name,
                     style: !isCustom && selectedItem?.id == item.id ? .selected : .plain, tap: LedgerUIFormAction {
                         LedgerFeedback.selection()
                         selectedItem = item
                         isCustom = false
                         isCustomPathEdited = false
                     })
    }

    private var customTile: LedgerUITile {
        LedgerUITile(id: "category-add-custom", symbol: "square.and.pencil", title: String(localized: "自定义"),
                     style: isCustom ? .selected : .outline, tap: LedgerUIFormAction {
                         LedgerFeedback.selection()
                         isCustom = true
                         selectedItem = nil
                         isCustomPathEdited = false
                     })
    }

    private func submit() async {
        guard canSubmit else { return }
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }

        do {
            try await session.addAccount(
                account: calculatedPath,
                alias: effectiveName,
                currency: Self.openCurrency,
                date: Self.openDate
            )
            LedgerFeedback.selection()
            dismiss()
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }
}

/// The account the category becomes, folded away: its path, which can be
/// written over, and the line the ledger gets.
private struct CategoryPathCard: LedgerUIFormContent {
    var open: Bool
    var path: String
    var preview: String
    var name: String
    var edited: Bool
    var fold: LedgerUIFormAction<Void>
    var write: LedgerUIFormAction<String>
    var restore: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { CardView(self) }

    private final class CardView: LedgerUIFormContentView<CategoryPathCard>, LedgerUIFormWriting {
        private let head = LedgerUIPressable()
        /// As `DisclosureGroup` draws it: it grows with the words, and so does its line.
        private let arrow = LedgerUI.symbol("chevron.right", size: LedgerUI.font(LedgerType.note).pointSize * 1.25, weight: .semibold, color: .ledgerThemed(.fill))
        private lazy var box: any UIView & UIContentView = field.makeContentView()
        private let preview = UILabel()
        private let name = UILabel()
        private let back = LedgerUIPressable()
        private let inside = UIStackView()

        var writing: UIView? { (box as? any LedgerUIFormWriting)?.writing }

        private var field: LedgerUIInputBox {
            LedgerUIInputBox(id: "category-add-path", placeholder: String(localized: "Beancount 路径"), text: content.path, size: LedgerType.note,
                             mono: true, sunken: true, change: LedgerUIFormAction { [weak self] in self?.content.write.run($0) })
        }

        override func build() {
            let title = String(localized: "高级：Beancount 路径规范")
            let label = LedgerUI.label(title, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.secondary))
            head.pressedFill = .clear
            head.hold(LedgerUI.stack([label, LedgerUI.spacer(), arrow], axis: .horizontal, spacing: 8, alignment: .center))
            head.heightAnchor.constraint(greaterThanOrEqualToConstant: (5 + LedgerUI.font(LedgerType.note).pointSize * 1.55).rounded()).isActive = true
            head.accessibilityLabel = title
            head.onTap = { [weak self] in self?.content.fold.run(()) }
            preview.numberOfLines = 0
            preview.accessibilityIdentifier = "category-add-preview"
            name.numberOfLines = 0
            let restore = String(localized: "恢复自动生成路径")
            back.pressedFill = .clear
            back.hold(LedgerUI.label(restore, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.ink)))
            back.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            back.accessibilityLabel = restore
            back.onTap = { [weak self] in self?.content.restore.run(()) }
            inside.axis = .vertical
            inside.spacing = 10
            for view in [box, preview, name, back] as [UIView] { inside.addArrangedSubview(view) }
            pin(LedgerAgentCardSurface(), .zero)
            pin(LedgerUI.stack([head, inside], spacing: 10), NSDirectionalEdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14))
        }

        override func fill() {
            arrow.transform = content.open ? CGAffineTransform(rotationAngle: .pi / 2) : .identity
            head.accessibilityValue = content.open ? String(localized: "已展开") : String(localized: "已收起")
            inside.isHidden = !content.open
            back.isHidden = !content.edited
            LedgerUI.set(preview, content.preview, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.secondary))
            let words = NSMutableAttributedString(string: String(localized: "分类中文名 (alias):") + " ", attributes: [
                .font: LedgerUI.font(LedgerType.note), .foregroundColor: UIColor.ledgerThemed(.meta),
            ])
            // 8pt between the two.
            words.addAttribute(.kern, value: 8 - (" " as NSString).size(withAttributes: [.font: LedgerUI.font(LedgerType.note)]).width,
                               range: NSRange(location: words.length - 1, length: 1))
            words.append(NSAttributedString(string: content.name, attributes: [
                .font: LedgerUI.font(LedgerType.note, .medium), .foregroundColor: UIColor.ledgerThemed(.ink),
            ]))
            name.attributedText = words
            rebind()
        }

        override func rebind() { box.configuration = field }
    }
}
