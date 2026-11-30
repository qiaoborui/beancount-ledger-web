import SwiftUI
import UIKit

struct TransactionDetailView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss

    @State private var transaction: LedgerTransaction
    @State private var editorPresented = false
    @State private var deletionPresented = false
    @State private var duplicatePresented = false
    @State private var savedMessage: String?
    @State private var confirmationFeedback = 0
    @State private var confirmedEntry: LedgerTransactionEntry?
    @State private var confirmedSourceFile: String?
    @State private var sourceUnavailable = false
    @State private var sharePresented = false
    @State private var selectedEventTag: String?
    @State private var detailTask: Task<Void, Never>?
    @State private var detailRequestID: UUID?
    @State private var localAction: LedgerSession.LocalTransactionAction?
    @State private var detailError: String?
    @State private var localEditCompleted = false
    private let snapshotOnly: Bool

    init(transaction: LedgerTransaction, snapshotOnly: Bool = false) {
        _transaction = State(initialValue: transaction)
        self.snapshotOnly = snapshotOnly
    }

    private var presentation: TransactionPresentation {
        TransactionPresentation(transaction: transaction)
    }

    private var categoryVisual: TransactionVisualCategory {
        TransactionVisualCategory.resolve(
            transaction: transaction,
            presentation: presentation,
            accountLabels: TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let savedMessage {
                    StatusBanner(message: savedMessage, style: .confirmed) { self.savedMessage = nil }
                        .padding(.bottom, 12)
                }

                if transaction.isPendingReview {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.circle")
                            .font(.system(size: 13))
                            .foregroundStyle(BalancedPalette.expense)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("待核对交易").balancedFont(size: 13, weight: .medium).foregroundStyle(BalancedPalette.expense)
                            Text(transaction.pendingReasons.map(\.label).joined(separator: " · "))
                                .balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
                        }
                        Spacer()
                    }
                    .padding(.bottom, 16)
                }

                // Hero: kind + date, amount, title, money flow, info rows — one `.band`.
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(categoryVisual.categoryLabel).balancedFont(size: 15, weight: .text).foregroundStyle(BalancedPalette.ink)
                            Text(transaction.date).balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
                        }
                        Spacer()
                        BalancedTag(text: kindBadgeText(presentation), kind: {
                            switch presentation.kind {
                            case .expense: .pending
                            case .income: .ok
                            case .transfer: .neutral
                            }
                        }())
                    }
                    .padding(.bottom, 16)

                    VStack(spacing: 4) {
                        AmountLabel(
                            minorUnits: presentation.minorUnits,
                            currency: presentation.currency,
                            prefix: amountPrefix(presentation.kind),
                            font: BalancedWeight.medium.font(size: 28),
                            color: amountColor(presentation.kind)
                        )
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)

                        Text(presentation.title)
                            .balancedFont(size: 17, weight: .medium)
                            .foregroundStyle(BalancedPalette.ink)
                            .multilineTextAlignment(.center)

                        if !presentation.subtitle.isEmpty {
                            Text(presentation.subtitle)
                                .balancedFont(size: 14)
                                .foregroundStyle(BalancedPalette.meta)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .padding(.bottom, 10)

                    BalancedPalette.rule.frame(height: 1).padding(.bottom, 14)

                    // Money Flow
                    let moneyFlow = TransactionMoneyFlow.build(
                        transaction: transaction,
                        accountLabels: TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? []),
                        defaultCurrency: session.ledger?.valuationCurrency ?? "CNY"
                    )
                    TransactionMoneyFlowView(flow: moneyFlow)
                        .padding(.bottom, 14)

                    BalancedPalette.rule.frame(height: 1).padding(.bottom, 10)

                    // Info Rows
                    VStack(spacing: 10) {
                        receiptInfoRow(title: String(localized: "交易时间"), value: TransactionDateHeaderFormatter.format(transaction.date))

                        if let tags = transaction.tags, !tags.isEmpty {
                            HStack(alignment: .center) {
                                Text("交易标签").balancedFont(size: 13).foregroundStyle(BalancedPalette.meta)
                                Spacer()
                                HStack(spacing: 10) {
                                    ForEach(tags, id: \.self) { tag in
                                        Button {
                                            selectedEventTag = tag
                                        } label: {
                                            Text("#\(tag)")
                                                .balancedFont(size: 12.5)
                                                .foregroundStyle(BalancedPalette.ink)
                                                .padding(.bottom, 1)
                                                .overlay(alignment: .bottom) { BalancedPalette.ruleStrong.frame(height: 1) }
                                        }
                                        .buttonStyle(PressScaleButtonStyle(pressedScale: 0.96))
                                    }
                                }
                            }
                        }
                    }
                }
                .balancedBand(lead: true)
                .padding(.bottom, 18)

                // Double Entry Breakdown
                BalancedSectionLabel(text: String(localized: "复式分录"), aside: nil)
                HStack {
                    Spacer()
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                        Text("借贷平衡").balancedFont(size: 11.5)
                    }
                    .foregroundStyle(BalancedPalette.income)
                }
                .padding(.bottom, 4)
                VStack(spacing: 0) {
                    ForEach(Array(transaction.postings.enumerated()), id: \.offset) { index, posting in
                        NavigationLink {
                            AccountDetailView(account: posting.account, currency: posting.currency ?? presentation.currency)
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(accountLabel(posting.account))
                                        .balancedFont(size: 15, weight: .text)
                                        .foregroundStyle(BalancedPalette.ink)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text(posting.account).balancedMono(size: 11.5).foregroundStyle(BalancedPalette.meta).lineLimit(1)
                                }
                                Spacer()
                                AmountLabel(
                                    minorUnits: abs(posting.amount),
                                    currency: posting.currency ?? presentation.currency,
                                    prefix: posting.amount < 0 ? "−" : "",
                                    font: BalancedWeight.text.font(size: 15),
                                    color: posting.amount >= 0 ? BalancedPalette.ink : BalancedPalette.expense
                                )
                                .monospacedDigit()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(BalancedPalette.edge)
                            }
                            .frame(minHeight: 44)
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 1) }
                    }
                }
                .padding(.bottom, 18)

                // Ledger File Source
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(transaction.source.file):\(transaction.source.line)")
                            .balancedMono(size: 11.5).foregroundStyle(BalancedPalette.secondary)
                            .textSelection(.enabled)
                        if let h = transaction.source.hash, !h.isEmpty {
                            Text("哈希指纹 \(h.prefix(12))").balancedMono(size: 11.5).foregroundStyle(BalancedPalette.meta)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
                } label: {
                    Text("账本源码来源").balancedFont(size: 13).foregroundStyle(BalancedPalette.secondary)
                }
                .balancedBand()
                .padding(.bottom, 18)

                // Bottom Action Buttons
                if !snapshotOnly {
                    HStack(spacing: 10) {
                        Button {
                            LedgerFeedback.light()
                            sharePresented = true
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 16, weight: .medium))
                                .frame(width: 48, height: 48)
                        }
                        .buttonStyle(.balanced(.outline))
                        .accessibilityLabel("分享记账凭证")

                        Button("再记一笔") {
                            LedgerFeedback.light()
                            duplicatePresented = true
                        }
                        .buttonStyle(.balanced(.outline))

                        Button("编辑交易") {
                            LedgerFeedback.light()
                            prepareAction(.edit)
                        }
                        .buttonStyle(.balanced(.primary, disabled:
                            transaction.source.hash?.isEmpty != false
                                || (!session.isLocal && transaction.editableEntry == nil)
                                || sourceUnavailable || detailRequestID != nil
                                || session.transactionMutationPhase(for: transaction)?.blocksFurtherWrites == true
                        ))
                        .disabled(
                            transaction.source.hash?.isEmpty != false
                                || (!session.isLocal && transaction.editableEntry == nil)
                                || sourceUnavailable || detailRequestID != nil
                                || session.transactionMutationPhase(for: transaction)?.blocksFurtherWrites == true
                        )
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .ledgerAdaptivePageWidth()
        }
        .background(BalancedPalette.page)
        .accessibilityHidden(sourceUnavailable)
        .overlay {
            if sourceUnavailable {
                ContentUnavailableView {
                    Label("交易来源已变化", systemImage: "arrow.triangle.branch")
                } description: {
                    Text("交易版本已变化。账本原数据已保留，请返回流水列表重新打开。")
                } actions: {
                    Button("返回流水列表") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(LedgerPalette.canvas)
            }
        }
        .navigationTitle("交易详情")
        .terminalNativeChrome()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    LedgerFeedback.light()
                    sharePresented = true
                } label: {
                    Label("分享凭证", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("transaction-share")
            }
            if !snapshotOnly {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .destructive) { prepareAction(.delete) } label: {
                        Label("删除交易", systemImage: "trash")
                    }
                    .disabled(transaction.source.hash?.isEmpty != false || sourceUnavailable || detailRequestID != nil
                        || session.transactionMutationPhase(for: transaction)?.blocksFurtherWrites == true)
                    .accessibilityIdentifier("transaction-delete")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("编辑") { prepareAction(.edit) }
                        .fontWeight(.semibold)
                        .disabled(
                            transaction.source.hash?.isEmpty != false
                                || (!session.isLocal && transaction.editableEntry == nil)
                                || sourceUnavailable || detailRequestID != nil
                                || session.transactionMutationPhase(for: transaction)?.blocksFurtherWrites == true
                        )
                        .accessibilityIdentifier("transaction-edit")
                }
            }
        }
        .sheet(isPresented: $sharePresented) {
            TransactionShareSheet(
                transactions: [transaction],
                currency: session.ledger?.valuationCurrency ?? presentation.currency,
                accountLabels: TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
            )
            .environmentObject(session)
            .ledgerPrivacyProtectedSheet()
        }
        .sheet(isPresented: $deletionPresented, onDismiss: revokeAction) {
            TransactionDeleteSheet(transaction: transaction, localAction: localAction,
                onFailed: { error in if localAction != nil { finishFailedAction(error) } },
                onDeleted: { dismiss() })
                .ledgerPrivacyProtectedSheet()
        }
        .sheet(isPresented: $duplicatePresented) {
            TransactionEditorView(
                accounts: session.ledger?.accounts ?? [],
                commodities: session.ledger?.commodities ?? [],
                prefillPayee: transaction.payee,
                prefillNarration: transaction.narration,
                prefillTags: TransactionEditorView.duplicateTags(of: transaction),
                prefillPostings: TransactionEditorView.duplicatePostings(of: transaction),
                onSave: { entry in
                    try await session.addLocalTransaction(entry)
                }
            )
            .ledgerPrivacyProtectedSheet()
        }
        .sheet(isPresented: $editorPresented, onDismiss: revokeAction) {
            TransactionEditorView(
                transaction: transaction,
                accounts: session.ledger?.accounts ?? [],
                commodities: session.ledger?.commodities ?? [],
                onSave: { entry in
                    let sourceFile = transaction.source.file
                    if session.isLocal {
                        guard let localAction else { throw CancellationError() }
                        do { try await session.updateLocalTransaction(action: localAction, entry: entry) }
                        catch { finishFailedAction(error); throw error }
                        // The original source is consumed. Never hydrate or offer
                        // another action against its optimistic projection while
                        // range-independent replacement resolution is unavailable.
                        localEditCompleted = true
                        editorPresented = false
                        dismiss()
                        return
                    } else {
                        try await session.updateTransaction(source: transaction.source, entry: entry)
                    }
                    confirmedEntry = entry
                    confirmedSourceFile = sourceFile
                    transaction = transaction.projecting(entry: entry)
                    synchronizeTransaction(with: session.ledger)
                    confirmationFeedback &+= 1
                    savedMessage = String(localized: "已验证并保存，正在更新账本。")
                }
            )
            .ledgerPrivacyProtectedSheet()
        }
        .sheet(isPresented: Binding(
            get: { selectedEventTag != nil },
            set: { if !$0 { selectedEventTag = nil } }
        )) {
            if let tag = selectedEventTag {
                NavigationStack {
                    EventTagReportView(tag: tag)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("关闭") { selectedEventTag = nil }
                            }
                        }
                }
                .ledgerPrivacyProtectedSheet()
            }
        }
        // Resolution reads the session, so observe values after @Published's willSet emission.
        .onChange(of: session.ledger?.transactions, initial: true) { _, _ in
            synchronizeTransaction(with: session.ledger)
        }
        .onChange(of: session.transactionMutationStates) { _, _ in
            synchronizeTransaction(with: session.ledger)
        }
        .task { await hydrateDetail() }
        .onDisappear {
            if !editorPresented && !deletionPresented { cancelDetail(); revokeAction() }
        }
        .onChange(of: session.privacyShielded) { _, hidden in
            if hidden { editorPresented = false; deletionPresented = false; cancelDetail(); revokeAction() }
        }
        .onChange(of: session.phase) { _, phase in
            if phase != .ready { editorPresented = false; deletionPresented = false; cancelDetail(); revokeAction() }
        }
        .alert("交易操作未完成", isPresented: Binding(
            get: { detailError != nil }, set: { if !$0 { detailError = nil } }
        )) { Button("好", role: .cancel) { detailError = nil } }
        message: { Text(detailError ?? "") }
        .sensoryFeedback(.success, trigger: confirmationFeedback)
    }

    private func revokeAction() {
        if let localAction { session.cancelLocalTransactionAction(localAction) }
        localAction = nil
    }

    private func cancelDetail() {
        detailRequestID = nil
        detailTask?.cancel()
        detailTask = nil
    }

    private func finishFailedAction(_ error: Error) {
        editorPresented = false
        deletionPresented = false
        revokeAction()
        detailError = error.localizedDescription + String(localized: " 请重新打开交易操作，核对最新内容后再试。")
    }

    private func hydrateDetail() async {
        guard session.isLocal, !localEditCompleted, detailRequestID == nil,
              session.transactionMutationPhase(for: transaction)?.blocksFurtherWrites != true else { return }
        let id = UUID()
        detailRequestID = id
        defer { if detailRequestID == id { detailRequestID = nil } }
        do {
            let detail = try await session.localTransactionDetail(source: transaction.source)
            guard !Task.isCancelled, detailRequestID == id else { return }
            transaction = detail
            sourceUnavailable = false
        } catch {
            if !Task.isCancelled, detailRequestID == id {
                detailError = error.localizedDescription
            }
        }
    }

    private func prepareAction(_ kind: LedgerSession.LocalTransactionActionKind) {
        guard !snapshotOnly, detailRequestID == nil else { return }
        guard session.isLocal else {
            if kind == .edit { editorPresented = true } else { deletionPresented = true }
            return
        }
        revokeAction()
        let id = UUID()
        detailRequestID = id
        detailTask = Task { @MainActor in
            do {
                let prepared = try await session.prepareLocalTransactionAction(sources: [transaction.source], kind: kind)
                guard !Task.isCancelled, detailRequestID == id else {
                    session.cancelLocalTransactionAction(prepared)
                    return
                }
                let detail = prepared.originals[0]
                if kind == .edit, detail.editableEntry == nil {
                    session.cancelLocalTransactionAction(prepared)
                    throw LedgerTransactionMutationError.sourceUnavailable
                }
                transaction = detail
                localAction = prepared
                if kind == .edit { editorPresented = true } else { deletionPresented = true }
            } catch {
                if !Task.isCancelled, detailRequestID == id { detailError = error.localizedDescription }
            }
            if detailRequestID == id { detailRequestID = nil; detailTask = nil }
        }
    }

    private func receiptInfoRow(title: String, value: String) -> some View {
        HStack {
            Text(title).balancedFont(size: 13).foregroundStyle(BalancedPalette.meta)
            Spacer()
            Text(value).balancedFont(size: 13, weight: .medium).foregroundStyle(BalancedPalette.ink)
        }
    }

    private func kindBadgeText(_ presentation: TransactionPresentation) -> String {
        if presentation.isRefund {
            return String(localized: "退款")
        }
        switch presentation.kind {
        case .expense: return String(localized: "支出")
        case .income: return String(localized: "收入")
        case .transfer: return String(localized: "转账")
        }
    }

    private func accountLabel(_ path: String) -> String {
        session.ledger?.accounts.first(where: { $0.account == path })?.displayLabel ?? path
    }

    private func synchronizeTransaction(with ledger: LedgerBootstrap?) {
        guard !snapshotOnly, let ledger else { return }
        if case let .visible(resolved) = session.transactionResolution(for: transaction.source) {
            transaction = resolved
            sourceUnavailable = false
            return
        }
        if let confirmedEntry, let confirmedSourceFile {
            let matches = ledger.transactions.filter {
                $0.source.file == confirmedSourceFile && $0.represents(confirmedEntry)
            }
            if matches.count == 1 {
                transaction = matches[0]
                self.confirmedEntry = nil
                self.confirmedSourceFile = nil
                sourceUnavailable = false
                return
            }
        }
        // An evicted/not-yet-loaded local row needs explicit detail hydration,
        // not a false deletion conclusion from the session's current arrays.
        if case .unloaded = session.transactionResolution(for: transaction.source) { return }
        sourceUnavailable = true
    }
}

struct TransactionDeleteSheet: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    let transaction: LedgerTransaction
    var localAction: LedgerSession.LocalTransactionAction? = nil
    var onFailed: ((Error) -> Void)? = nil
    let onDeleted: () -> Void
    @State private var reason = ""
    @State private var isDeleting = false
    @State private var failureFeedback = 0
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TransactionRow(transaction: transaction)
                } header: {
                    TerminalSectionLabel(text: String(localized: "确认删除这笔交易")).listRowBackground(BalancedPalette.page)
                } footer: {
                    Text("确认后从流水和统计中移除，原交易会作为注释保留在账本文件中。")
                        .balancedFont(size: 12.5).foregroundStyle(BalancedPalette.meta)
                        .listRowBackground(BalancedPalette.page)
                }
                Section {
                    TextField("例如：重复导入", text: $reason, axis: .vertical)
                        .balancedFont(size: 15)
                        .lineLimit(2...4)
                } header: { TerminalSectionLabel(text: String(localized: "删除原因（可选）")).listRowBackground(BalancedPalette.page) }
                if let errorMessage {
                    Section { StatusBanner(message: errorMessage) { self.errorMessage = nil } }
                }
                Section {
                    Button {
                        isDeleting = true
                        errorMessage = nil
                        Task {
                            do {
                                let trimmedReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
                                if let localAction {
                                    try await session.deleteLocalTransaction(action: localAction, reason: trimmedReason)
                                } else {
                                    try await session.deleteTransaction(source: transaction.source, reason: trimmedReason)
                                }
                                dismiss()
                                onDeleted()
                            } catch {
                                errorMessage = error.localizedDescription
                                failureFeedback &+= 1
                                onFailed?(error)
                            }
                            isDeleting = false
                        }
                    } label: {
                        HStack {
                            Text("确认删除")
                            if isDeleting { Spacer(); ProgressView() }
                        }
                    }
                    .buttonStyle(.balanced(.risk))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .accessibilityIdentifier("transaction-delete-confirm")
                }
            }
            .scrollContentBackground(.hidden)
            .background(BalancedPalette.page)
            .disabled(isDeleting)
            .navigationTitle("删除交易")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(isDeleting)
                }
            }
        }
        .interactiveDismissDisabled(isDeleting)
        .sensoryFeedback(.error, trigger: failureFeedback)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct EditableTransactionPosting: Identifiable, Equatable {
    let id: UUID
    var account: String
    var amount: String
    var currency: String
    let flag: String?
    let costKind: String?
    let costAmount: String?
    let costCurrency: String?
    let costSpec: String?
    let priceKind: String?
    let priceAmount: String?
    let priceCurrency: String?

    init(
        id: UUID = UUID(),
        account: String,
        amount: String,
        currency: String,
        flag: String? = nil,
        costKind: String? = nil,
        costAmount: String? = nil,
        costCurrency: String? = nil,
        costSpec: String? = nil,
        priceKind: String? = nil,
        priceAmount: String? = nil,
        priceCurrency: String? = nil
    ) {
        self.id = id
        self.account = account
        self.amount = amount
        self.currency = currency
        self.flag = flag
        self.costKind = costKind
        self.costAmount = costAmount
        self.costCurrency = costCurrency
        self.costSpec = costSpec
        self.priceKind = priceKind
        self.priceAmount = priceAmount
        self.priceCurrency = priceCurrency
    }
}

// MARK: - Cookie Fast Bookkeeping Components
