import SwiftUI

/// 让 Pilot 帮你改分类: one sentence, with examples to start from, that goes to
/// Pilot as a question. Pilot moves the transactions a category change touches.
struct CategoryPilotSheet: View {
    let account: LedgerAccount?
    let kind: CategoryKind
    let onSend: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var request = ""
    @FocusState private var focused: Bool

    private var examples: [(icon: String, text: String)] {
        if account != nil {
            return [("arrow.triangle.merge", String(localized: "合并到另一个分类，交易一起移过去")),
                    ("folder", String(localized: "移到别的大类下面")),
                    ("arrow.triangle.branch", String(localized: "拆成更细的分类，按商户归类"))]
        }
        return [("arrow.triangle.merge", String(localized: "找出意思相近的分类，合并起来")),
                ("folder", String(localized: "重新分组，让大类更清楚")),
                ("archivebox", String(localized: "停用一年没用过的分类"))]
    }

    private var isEmpty: Bool { request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 14) {
                        if let account {
                            CategoryIconCircle(systemImage: LedgerCategoryList.icon(for: account, kind: kind))
                        } else {
                            LedgerMascotView(size: 50)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(account.map { String(localized: "怎么改「\($0.label)」？") } ?? String(localized: "想怎么改分类？"))
                                .balancedFont(size: LedgerType.title, weight: .semibold).foregroundStyle(BalancedPalette.ink)
                            Text("Pilot 会先列出方案，你确认后再写入账本。")
                                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        }
                    }
                    .padding(.top, 8)

                    TextField("例如：把外卖和堂食合并成「吃饭」", text: $request, axis: .vertical)
                        .balancedFont(size: LedgerType.body)
                        .lineLimit(3...6)
                        .focused($focused)
                        .padding(14)
                        .background(LedgerCardPalette.surface, in: RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous))
                        .padding(.top, 18)
                        .accessibilityIdentifier("category-pilot-request")

                    LedgerCardLabel(text: String(localized: "试试这些"))
                    LedgerCard {
                        ForEach(examples, id: \.text) { example in
                            Button {
                                LedgerFeedback.selection()
                                request = example.text
                            } label: {
                                LedgerCardRow(systemImage: example.icon, title: example.text) {}
                            }
                            .buttonStyle(LedgerCardPressStyle())
                        }
                    }
                    .accessibilityIdentifier("category-pilot-examples")
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(BalancedPalette.page)
            .tint(BalancedPalette.fill)
            .safeAreaInset(edge: .bottom) {
                Button {
                    onSend(LedgerCategoryList.pilotQuestion(request, about: account))
                } label: { CategoryCapsuleLabel(text: String(localized: "交给 Pilot"), wide: true) }
                    .buttonStyle(.plain)
                    .disabled(isEmpty)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(BalancedPalette.page)
                    .accessibilityIdentifier("category-pilot-send")
            }
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
        .presentationDetents([.fraction(0.7), .large])
        .presentationDragIndicator(.visible)
    }
}
