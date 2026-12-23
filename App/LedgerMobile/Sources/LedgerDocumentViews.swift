import SwiftUI

/// 更多 › 附件: every document by month or by account.
struct LedgerDocumentsView: View {
    var body: some View { EmptyView() }
}

/// One document as a row: thumbnail, name, account and relation, date.
/// Tapping opens its page.
struct LedgerDocumentRow: View {
    let document: LedgerDocument
    var body: some View { EmptyView() }
}

/// The 附件 section of an event or a transaction: a heading with the count,
/// thumbnails in a strip, and 添加. It takes the documents from its caller, so
/// a page reads the snapshot once.
struct LedgerDocumentStrip: View {
    let documents: [LedgerDocument]
    /// What 添加 starts from (its tags, account, transaction); nil hides 添加.
    var draft: LedgerDocumentDraft?
    var onChange: () -> Void = {}
    var body: some View { EmptyView() }
}
