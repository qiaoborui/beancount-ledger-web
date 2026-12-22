import SwiftUI

struct AddCategoryView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss

    var initialKind: CategoryKind = .expense

    @State private var selectedKind: CategoryKind = .expense
    @State private var selectedSection: CategorySectionPreset = CategoryPresets.sections(for: .expense)[0]
    @State private var selectedItem: CategoryItemPreset? = nil
    @State private var isCustom = false
    @State private var customName: String = ""

    // 高级选项
    @State private var showAdvanced: Bool = false
    @State private var isCustomPathEdited: Bool = false
    @State private var manualCategoryPath: String = ""

    @State private var isSubmitting: Bool = false
    @State private var errorMessage: String? = nil

    private var availableSections: [CategorySectionPreset] {
        CategoryPresets.sections(for: selectedKind)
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
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let errorMessage {
                        StatusBanner(message: errorMessage) {
                            self.errorMessage = nil
                        }
                        .padding(.bottom, 8)
                    }

                    // ── 1. 支出 / 收入 ──
                    LedgerCard(padding: 12) {
                        LedgerCardSegments(options: CategoryKind.allCases, selection: $selectedKind, title: \.title,
                                           identifier: { "category-add-kind-\($0.rawValue)" })
                    }
                    .padding(.top, 6)

                    // ── 2. 一级大类 ──
                    LedgerCardLabel(text: String(localized: "上级科目"))
                    LedgerCard {
                        Menu {
                            ForEach(availableSections) { sec in
                                Button(sec.name) {
                                    selectedSection = sec
                                    selectedItem = sec.items.first
                                    isCustom = false
                                    isCustomPathEdited = false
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
                    LedgerCard {
                        ForEach(selectedSection.items) { item in
                            let isSelected = !isCustom && selectedItem?.id == item.id
                            Button {
                                LedgerFeedback.selection()
                                selectedItem = item
                                isCustom = false
                                isCustomPathEdited = false
                            } label: {
                                LedgerCardRow(systemImage: item.icon, title: item.name) { selectionMark(isSelected) }
                            }
                            .buttonStyle(LedgerCardPressStyle())
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                            .accessibilityIdentifier("category-add-item-\(item.id)")
                        }

                        Button {
                            LedgerFeedback.selection()
                            isCustom = true
                            selectedItem = nil
                            isCustomPathEdited = false
                        } label: {
                            LedgerCardRow(systemImage: "square.and.pencil", title: String(localized: "自定义")) { selectionMark(isCustom) }
                        }
                        .buttonStyle(LedgerCardPressStyle())
                        .accessibilityAddTraits(isCustom ? .isSelected : [])
                        .accessibilityIdentifier("category-add-custom")

                        if isCustom {
                            TextField("输入自定义分类名称（例如：私教课）", text: $customName)
                                .balancedFont(size: LedgerType.body)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .onChange(of: customName) { _, _ in
                                    isCustomPathEdited = false
                                }
                                .padding(.horizontal, 12)
                                .frame(minHeight: 44)
                                .background(LedgerCardPalette.well, in: RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 4)
                                .accessibilityIdentifier("category-add-name")
                        }
                    }

                    // ── 4. 将创建 ──
                    LedgerCardLabel(text: String(localized: "将创建"))
                    LedgerCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(verbatim: openDirectivePreview)
                                .balancedMono(size: LedgerType.note)
                                .foregroundStyle(BalancedPalette.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityIdentifier("category-add-preview")
                            HStack(spacing: 6) {
                                Image(systemName: isPathValid ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(isPathValid ? BalancedPalette.income : BalancedPalette.expense)
                                    .accessibilityHidden(true)
                                Text(isPathValid ? "路径合规" : "路径无效")
                                    .balancedFont(size: LedgerType.note)
                                    .foregroundStyle(BalancedPalette.meta)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    // ── 5. 高级设置 ──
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
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(BalancedPalette.page)
            .tint(BalancedPalette.fill)
            .onChange(of: selectedKind) { _, newKind in
                if let firstSection = CategoryPresets.sections(for: newKind).first {
                    selectedSection = firstSection
                    selectedItem = firstSection.items.first
                    isCustom = false
                    isCustomPathEdited = false
                }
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
            .onAppear {
                selectedKind = initialKind
                if let firstSec = CategoryPresets.sections(for: initialKind).first {
                    selectedSection = firstSec
                    selectedItem = firstSec.items.first
                }
            }
        }
    }

    /// A row's trailing check, shown on the chosen one.
    @ViewBuilder private func selectionMark(_ selected: Bool) -> some View {
        if selected {
            Image(systemName: "checkmark")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(BalancedPalette.ink)
                .accessibilityHidden(true)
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
