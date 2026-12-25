import SwiftUI

struct AddCategoryView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss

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
    private static let nameField = "category-add-name"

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
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        // ── 1. 支出 / 收入 ──
                        LedgerCardSegments(options: CategoryKind.allCases, selection: $selectedKind, title: \.title,
                                           identifier: { "category-add-kind-\($0.rawValue)" })
                        .padding(.top, 6)

                        // ── 2. 一级大类 ──
                        LedgerCardLabel(text: String(localized: "上级科目"))
                        LedgerCard {
                            Menu {
                                ForEach(availableSections) { sec in
                                    Button(sec.name) {
                                        select(sec)
                                    }
                                }
                            } label: {
                                LedgerCardRow(systemImage: selectedSection.icon, title: selectedSection.name,
                                              detail: selectedSection.rootAccount)
                            }
                            .buttonStyle(LedgerCardPressStyle())
                            .accessibilityIdentifier("category-add-parent")
                        }

                        // ── 3. 二级子分类选择 / 自定义 ──
                        LedgerCardLabel(text: String(localized: "子分类"))
                        CategoryGridCard {
                            ForEach(availableItems) { item in
                                let isSelected = !isCustom && selectedItem?.id == item.id
                                Button {
                                    LedgerFeedback.selection()
                                    selectedItem = item
                                    isCustom = false
                                    isCustomPathEdited = false
                                } label: {
                                    CategoryTile(systemImage: item.icon, title: item.name, style: isSelected ? .selected : .plain)
                                }
                                .buttonStyle(CategoryTilePressStyle())
                                .accessibilityAddTraits(isSelected ? .isSelected : [])
                                .accessibilityIdentifier("category-add-item-\(item.id)")
                            }
                            Button {
                                LedgerFeedback.selection()
                                isCustom = true
                                selectedItem = nil
                                isCustomPathEdited = false
                            } label: {
                                CategoryTile(systemImage: "square.and.pencil", title: String(localized: "自定义"),
                                             style: isCustom ? .selected : .outline)
                            }
                            .buttonStyle(CategoryTilePressStyle())
                            .accessibilityAddTraits(isCustom ? .isSelected : [])
                            .accessibilityIdentifier("category-add-custom")
                        }
                        if isCustom {
                            TextField("输入自定义分类名称（例如：私教课）", text: $customName)
                                .balancedFont(size: LedgerType.body)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .onChange(of: customName) { _, _ in
                                    isCustomPathEdited = false
                                }
                                .padding(.horizontal, 16)
                                .frame(minHeight: 48)
                                .background(LedgerCardPalette.surface, in: RoundedRectangle(cornerRadius: LedgerRound.inset, style: .continuous))
                                .padding(.top, 10)
                                .id(Self.nameField)
                                .accessibilityIdentifier("category-add-name")
                        }

                        if !effectiveName.isEmpty, !isPathValid {
                            Text("路径无效").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.expense)
                                .padding(.horizontal, 16).padding(.top, 8)
                        }

                        // ── 4. 高级设置 ──
                        LedgerCard(padding: 14) {
                            DisclosureGroup("高级：Beancount 路径规范", isExpanded: $showAdvanced) {
                                VStack(alignment: .leading, spacing: 10) {
                                    TextField("Beancount 路径", text: Binding(
                                        get: { calculatedPath },
                                        set: { newValue in
                                            manualCategoryPath = newValue
                                            isCustomPathEdited = true
                                        }
                                    ))
                                    .balancedMono(size: LedgerType.note)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 44)
                                    .background(LedgerCardPalette.well, in: RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous))

                                    Text(verbatim: openDirectivePreview)
                                        .balancedMono(size: LedgerType.note)
                                        .foregroundStyle(BalancedPalette.secondary)
                                        .accessibilityIdentifier("category-add-preview")

                                    HStack {
                                        Text("分类中文名 (alias):")
                                            .balancedFont(size: LedgerType.note)
                                            .foregroundStyle(BalancedPalette.meta)
                                        Text(effectiveName.isEmpty ? String(localized: "（空）") : effectiveName)
                                            .balancedFont(size: LedgerType.note, weight: .medium)
                                            .foregroundStyle(BalancedPalette.ink)
                                    }

                                    if isCustomPathEdited {
                                        Button("恢复自动生成路径") {
                                            isCustomPathEdited = false
                                            manualCategoryPath = ""
                                        }
                                        .balancedFont(size: LedgerType.note)
                                        .foregroundStyle(BalancedPalette.ink)
                                        .frame(minHeight: 44)
                                    }
                                }
                                .padding(.top, 10)
                            }
                            .balancedFont(size: LedgerType.note)
                            .foregroundStyle(BalancedPalette.secondary)
                        }
                        .padding(.top, 14)
                    }
                    .padding(.horizontal, 20)
                    // Room for the name to stand clear of the toast below.
                    .padding(.bottom, errorMessage == nil ? 24 : 160)
                }
                .ledgerToast($errorMessage)
                // The name is what a refused save asks to change.
                .onChange(of: errorMessage) { _, message in
                    guard message != nil, isCustom else { return }
                    Task { withLedgerAnimation(LedgerMotion.toggle) { scroll.scrollTo(Self.nameField, anchor: .top) } }
                }
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(BalancedPalette.page)
            .tint(BalancedPalette.fill)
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
