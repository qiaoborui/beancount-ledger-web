import SwiftUI

/// 让 Pilot 帮你改分类. Pilot moves the transactions a category change touches.
struct CategoryPilotSheet: View {
    let account: LedgerAccount?
    let kind: CategoryKind
    let onSend: (String) -> Void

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

    var body: some View {
        LedgerAskPilotSheet(title: account.map { String(localized: "怎么改「\($0.label)」？") } ?? String(localized: "想怎么改分类？"),
                            caption: String(localized: "Pilot 会先列出方案，你确认后再写入账本。"),
                            prompt: String(localized: "例如：把外卖和堂食合并成「吃饭」"),
                            examples: examples, identifier: "category-pilot",
                            onSend: { onSend(LedgerCategoryList.pilotQuestion($0, about: account)) }) {
            if let account {
                CategoryIconCircle(systemImage: LedgerCategoryList.icon(for: account, kind: kind))
            } else {
                LedgerMascotView(size: 50)
            }
        }
    }
}
