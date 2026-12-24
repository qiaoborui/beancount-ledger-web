import SwiftUI

/// 设置 › 汇率与价格: daily exchange rates, and prices typed in for the rest.
struct LedgerPricesView: View {
    @EnvironmentObject private var session: LedgerSession
    @State private var settings = LedgerExchangeRateSettings()
    @State private var target = ""
    @State private var currencies: [String] = []
    @State private var updating = false
    @State private var message: String?
    @State private var errorMessage: String?
    @State private var addingPrice = false

    var body: some View {
        List {
            if let errorMessage {
                Section { StatusBanner(message: errorMessage) { self.errorMessage = nil } }
            }
            ratesSection
            if !currencies.isEmpty { currenciesSection }
            manualSection
        }
        .terminalNativeChrome()
        .navigationTitle("汇率与价格")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: session.presentedLocalRevisionID) { await load() }
        .sheet(isPresented: $addingPrice) {
            LedgerPriceEntrySheet(currency: target).ledgerPrivacyProtectedSheet()
        }
        .accessibilityIdentifier("ledger-prices")
    }

    private var ratesSection: some View {
        Section {
            Toggle(isOn: Binding(get: { settings.automatic }, set: { enabled in
                change { $0.automatic = enabled }
                if enabled { Task { await update() } }
            })) {
                Text("每天更新汇率").balancedFont(size: LedgerType.body, weight: .text)
            }
            .disabled(currencies.isEmpty || !session.canEditPrices || updating)
            .accessibilityIdentifier("prices-automatic")
            .listRowBackground(BalancedPalette.page)
            Button { Task { await update() } } label: {
                HStack {
                    Text("立即更新").balancedFont(size: LedgerType.body, weight: .text).foregroundStyle(BalancedPalette.ink)
                    Spacer(minLength: 8)
                    if updating {
                        ProgressView()
                    } else if let message {
                        Text(message).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(updating || !session.canEditPrices || currencies.allSatisfy(settings.excluded.contains))
            .accessibilityIdentifier("prices-update")
            .listRowBackground(BalancedPalette.page)
        } header: {
            TerminalSectionLabel(text: String(localized: "汇率")).listRowBackground(BalancedPalette.page)
        } footer: {
            Text(currencies.isEmpty
                 ? "账本里还没有外币。"
                 : "打开 App 时从 Frankfurter 取各国央行的参考汇率，写进账本。只发送货币代码，不发送金额和账户。")
                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                .listRowBackground(BalancedPalette.page)
        }
    }

    private var currenciesSection: some View {
        Section {
            ForEach(currencies, id: \.self) { currency in
                Toggle(isOn: Binding(get: { !settings.excluded.contains(currency) }, set: { included in
                    change { if included { $0.excluded.remove(currency) } else { $0.excluded.insert(currency) } }
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: currency).balancedFont(size: LedgerType.body, weight: .text)
                        Text(rateText(currency)).balancedFont(size: LedgerType.note).monospacedDigit()
                            .foregroundStyle(BalancedPalette.meta)
                    }
                }
                .disabled(updating)
                .accessibilityIdentifier("prices-currency-\(currency)")
                .listRowBackground(BalancedPalette.page)
            }
        } header: {
            TerminalSectionLabel(text: String(localized: "要更新的货币")).listRowBackground(BalancedPalette.page)
        }
    }

    private var manualSection: some View {
        Section {
            Button { addingPrice = true } label: {
                Text("录入价格").balancedFont(size: LedgerType.body, weight: .text).foregroundStyle(BalancedPalette.ink)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!session.canEditPrices || target.isEmpty)
            .accessibilityIdentifier("prices-add")
            .listRowBackground(BalancedPalette.page)
        } header: {
            TerminalSectionLabel(text: String(localized: "股票和基金")).listRowBackground(BalancedPalette.page)
        } footer: {
            Text("股票、基金等价格需要自己录入。")
                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                .listRowBackground(BalancedPalette.page)
        }
    }

    private func rateText(_ currency: String) -> String {
        guard let info = CurrencyAnalysis.latestRate(currency: currency, targetCurrency: target, prices: session.ledger?.prices ?? []),
              let date = info.date else { return String(localized: "还没有汇率") }
        let rate = info.rate.formatted(.number.precision(.significantDigits(1...6)))
        return "1 \(currency) = \(rate) \(target) · \(date)"
    }

    private func load() async {
        guard let id = session.currentLocalLedgerDescriptor?.id else { return }
        settings = .load(id)
        do { (target, currencies) = try await session.exchangeRateCurrencies() } catch is CancellationError {} catch {
            errorMessage = error.localizedDescription
        }
    }

    private func change(_ edit: (inout LedgerExchangeRateSettings) -> Void) {
        guard let id = session.currentLocalLedgerDescriptor?.id else { return }
        // Read again: an update that just finished has written its day.
        var latest = LedgerExchangeRateSettings.load(id)
        edit(&latest)
        latest.save(id)
        settings = latest
    }

    private func update() async {
        guard !updating else { return }
        updating = true
        errorMessage = nil
        message = nil
        defer { updating = false }
        do {
            let written = try await session.updateExchangeRates()
            message = written > 0 ? String(localized: "已写入 \(written) 条") : String(localized: "已是最新")
        } catch is CancellationError {} catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// 录入价格: one `price` directive. `commodity` fills in what it is for.
struct LedgerPriceEntrySheet: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    @State private var commodity: String
    @State private var amount = ""
    @State private var currency: String
    @State private var date = Date()
    @State private var saving = false
    @State private var errorMessage: String?

    init(commodity: String = "", currency: String) {
        _commodity = State(initialValue: commodity)
        _currency = State(initialValue: currency)
    }

    private var entry: LedgerPriceEntry? {
        .validated(date: LedgerSession.exchangeRateDay(date), commodity: commodity, amount: amount, currency: currency)
    }

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage {
                    Section { StatusBanner(message: errorMessage) { self.errorMessage = nil } }
                }
                Section {
                    field("代码", prompt: "VOO", text: $commodity, identifier: "price-commodity")
                    field("单价", prompt: "0.00", text: $amount, identifier: "price-amount")
                        .keyboardType(.decimalPad)
                    field("计价货币", prompt: "CNY", text: $currency, identifier: "price-currency")
                    DatePicker(selection: $date, in: ...Date(), displayedComponents: .date) {
                        Text("日期").balancedFont(size: LedgerType.body, weight: .text)
                    }
                    .listRowBackground(BalancedPalette.page)
                } footer: {
                    Text(entry?.directive ?? String(localized: "代码要和账本里的一致。"))
                        .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        .listRowBackground(BalancedPalette.page)
                }
            }
            .terminalNativeChrome()
            .disabled(saving)
            .navigationTitle("录入价格")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { Task { await save() } }
                        .disabled(entry == nil || saving)
                        .accessibilityIdentifier("price-save")
                }
            }
        }
        .tint(BalancedPalette.ink)
        .interactiveDismissDisabled(saving)
    }

    private func field(_ title: LocalizedStringKey, prompt: String, text: Binding<String>, identifier: String) -> some View {
        HStack {
            Text(title).balancedFont(size: LedgerType.body, weight: .text)
            TextField(text: text, prompt: Text(verbatim: prompt)) { Text(title) }
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .accessibilityIdentifier(identifier)
        }
        .frame(minHeight: 44)
        .listRowBackground(BalancedPalette.page)
    }

    private func save() async {
        guard let entry else { errorMessage = LedgerExchangeRateError.invalidPrice.localizedDescription; return }
        saving = true
        defer { saving = false }
        do {
            try await session.savePrice(entry)
            dismiss()
        } catch is CancellationError {} catch {
            errorMessage = error.localizedDescription
        }
    }
}
