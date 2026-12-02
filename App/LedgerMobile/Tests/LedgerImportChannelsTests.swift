import Foundation
import XCTest
@testable import LedgerMobile

/// The import channel registry: channels are data, a made-up channel is
/// added by data alone, and channels that go away degrade instead of
/// vanishing.
final class LedgerImportChannelsTests: XCTestCase {
    /// A channel that exists only as registry data: no LedgerCore parser,
    /// no view knows its id.
    static let demoRegistryJSON = Data("""
    {"channels": [
      {"id": "demo-bank", "label": "Demo Bank", "compactLabel": "Demo",
       "systemImage": "building.columns", "detail": "Demo statement CSV", "extensions": [".csv"],
       "csv": {"header": ["Posted", "Description", "Amount"], "date": "Posted", "dateFormats": ["MM/dd/yyyy"],
               "amount": "Amount", "payee": "Description", "accountRoot": "Assets:Bank", "accountMarks": ["DemoBank"]}},
      {"id": "alipay", "label": "Alipay", "capabilities": ["fundRounding"]},
      {"id": "old-wallet", "label": "Old Wallet", "enabled": false}
    ]}
    """.utf8)

    static let demoCSV = Data("""
    Demo Bank statement
    Account,****1234
    Posted,Description,Amount,Currency
    11/03/2026,"Coffee, Corner",-4.50,USD
    11/05/2026,Salary,"2,000.00",USD
    11/06/2026,Refund,(1.25),USD

    """.utf8)

    // MARK: - Registry

    func testBuiltInRegistryKeepsTheShippedChannelsAndTheirOrder() {
        let registry = LedgerImportChannelRegistry.builtIn
        XCTAssertEqual(Set(registry.channels.map(\.id)),
                       ["alipay", "alipay-small-purse", "wechat", "meituan", "cmb", "ccb-credit", "hsbchk-credit", "cmb-checking"])
        XCTAssertTrue(registry.channels.allSatisfy { $0.enabled && !$0.parsesOnDevice })
        // The new ledger's imports card keeps its order and its `manual` choice.
        XCTAssertEqual(registry.setupChannelIDs,
                       ["alipay", "wechat", "cmb-checking", "cmb", "ccb-credit", "hsbchk-credit", "meituan", "manual"])
        XCTAssertEqual(LedgerOnboardingDraft.channels, registry.setupChannelIDs)
        XCTAssertEqual(registry.defaultSetupChannelIDs, ["alipay", "wechat"])
        // Channel-specific behaviour is declared, not keyed off an id.
        XCTAssertEqual(registry.channels.filter { $0.has(.postDateBackfill) }.map(\.id), ["hsbchk-credit"])
        XCTAssertEqual(registry.channels.filter { $0.has(.fundRounding) }.map(\.id), ["alipay"])
    }

    func testACustomChannelIsAddedByDataAloneAndOfferedForImport() throws {
        let registry = try LedgerImportChannelRegistry.decode(Self.demoRegistryJSON)
        let demo = try XCTUnwrap(registry.enabledChannel("demo-bank"))
        XCTAssertTrue(demo.parsesOnDevice)
        XCTAssertEqual(demo.compactLabel, "Demo")
        XCTAssertEqual(demo.info.extensions, [".csv"])
        // Offered on a ledger on this device, not to a server ledger.
        XCTAssertEqual(registry.importableChannels(onDevice: true).map(\.id), ["demo-bank", "alipay"])
        XCTAssertEqual(registry.importableChannels(onDevice: false).map(\.id), ["alipay"])
        // The closed channel is listed but not offered.
        XCTAssertNotNil(registry.channel("old-wallet"))
        XCTAssertNil(registry.enabledChannel("old-wallet"))
        // A file is recognised by its header.
        XCTAssertEqual(registry.detectOnDevice(fileName: "november.CSV", data: Self.demoCSV)?.id, "demo-bank")
        XCTAssertNil(registry.detectOnDevice(fileName: "november.csv", data: Data("a,b,c\n1,2,3\n".utf8)))
        XCTAssertNil(registry.detectOnDevice(fileName: "november.xlsx", data: Self.demoCSV))
    }

    func testRepeatedChannelIDsKeepTheFirstEntry() throws {
        let registry = LedgerImportChannelRegistry(channels: [
            LedgerImportChannel(id: "x", label: "First"), LedgerImportChannel(id: "x", label: "Second"),
            LedgerImportChannel(id: "", label: "Blank"),
        ])
        XCTAssertEqual(registry.channels.map(\.label), ["First"])
    }

    // MARK: - Graceful degradation

    func testUnknownAndClosedChannelsKeepTheirHistoryMarkedRemoved() throws {
        let registry = try LedgerImportChannelRegistry.decode(Self.demoRegistryJSON)
        let documents = [
            LedgerImportDocument(provider: "alipay", dateStart: "2026-11-01", dateEnd: "2026-11-20",
                                 modTime: "2026-11-21T08:00:00Z"),
            // LedgerCore reports an id the app no longer lists.
            LedgerImportDocument(provider: "gone-bank", dateStart: "2026-09-01", dateEnd: "2026-09-30",
                                 modTime: "2026-10-01T08:00:00Z"),
            // A closed channel, named only by the archived file.
            LedgerImportDocument(name: "2026-08-01_2026-08-31-old-wallet-abc.csv", provider: nil,
                                 dateStart: "2026-08-01", dateEnd: "2026-08-31", modTime: "2026-09-01T08:00:00Z"),
            // A device import of a channel removed since.
            LedgerImportDocument(name: "2026-07-01_2026-07-31-side-bank-localcsv-0123abcd.csv", provider: nil,
                                 dateStart: "2026-07-01", dateEnd: "2026-07-31", modTime: "2026-08-01T08:00:00Z"),
        ]
        let reference = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-25T00:00:00Z"))
        let statuses = Dictionary(uniqueKeysWithValues: LedgerImportHistory.channelStatuses(
            documents: documents, registry: registry, referenceDate: reference).map { ($0.provider.id, $0) })

        XCTAssertEqual(statuses["alipay"]?.freshness, .current)
        XCTAssertEqual(statuses["demo-bank"]?.freshness, .missing)
        for id in ["gone-bank", "old-wallet", "side-bank"] {
            let status = try XCTUnwrap(statuses[id], id)
            XCTAssertEqual(status.freshness, .removed, id)
            XCTAssertEqual(status.provider.systemImage, LedgerImportChannel.genericImage, id)
            XCTAssertFalse(status.provider.enabled, id)
            XCTAssertNotNil(status.document, id)
        }
        XCTAssertEqual(statuses["old-wallet"]?.provider.label, "Old Wallet")
        XCTAssertEqual(statuses["gone-bank"]?.provider.label, "gone-bank")
        XCTAssertEqual(LedgerImportFreshness.removed.title, "渠道已移除")
        // Every archived bill stays in the history.
        XCTAssertEqual(LedgerImportHistory.latestDocumentsByProvider(documents, registry: registry).count, 4)
    }

    func testDocumentFileNamesResolveTheLongestListedChannel() throws {
        let registry = LedgerImportChannelRegistry.builtIn
        func id(_ name: String) -> String? {
            registry.providerID(of: LedgerImportDocument(name: name, provider: nil, dateStart: nil, dateEnd: nil,
                                                         modTime: "2026-01-01T00:00:00Z"))
        }
        XCTAssertEqual(id("2026-05-01_2026-05-31-alipay-small-purse-x1.xlsx"), "alipay-small-purse")
        XCTAssertEqual(id("2026-05-01_2026-05-31-alipay.csv"), "alipay")
        XCTAssertEqual(id("2026-05-01_2026-05-31-cmb-checking-ff.pdf"), "cmb-checking")
        XCTAssertNil(id("statement.csv"))
    }

    // MARK: - Device CSV parsing

    func testDeviceCSVPreviewMapsRowsOntoTheLedgersOwnAccount() throws {
        let registry = try LedgerImportChannelRegistry.decode(Self.demoRegistryJSON)
        let demo = try XCTUnwrap(registry.channel("demo-bank"))
        let ledger = LedgerCSVImportParser.LedgerContext(
            accounts: [("Assets:Bank:Other", "USD"), ("Assets:Bank:DemoBank:Checking", "USD"),
                       ("Expenses:Other", "USD"), ("Income:Other", "USD")],
            operatingCurrency: "EUR")
        let preview = try LedgerCSVImportParser.preview(channel: demo, fileName: "november.csv", data: Self.demoCSV,
                                                        ledger: ledger, detected: true)
        XCTAssertTrue(LedgerCSVImportParser.isDeviceImportID(preview.importID))
        XCTAssertEqual(preview.provider, "demo-bank")
        XCTAssertEqual(preview.providerDetection.confidence, "high")
        XCTAssertEqual(preview.entries.count, 3)
        XCTAssertEqual(preview.rawRowCount, 3)
        XCTAssertEqual(preview.dateStart, "2026-11-03")
        XCTAssertEqual(preview.dateEnd, "2026-11-06")

        let coffee = preview.entries[0]
        XCTAssertEqual(coffee.payee, "Coffee, Corner")
        XCTAssertEqual(coffee.fundingAccount, "Assets:Bank:DemoBank:Checking")
        XCTAssertEqual(coffee.categoryAccount, "Expenses:Other")
        XCTAssertEqual(coffee.currency, "USD")
        XCTAssertEqual(coffee.postings.map(\.amount), ["-4.50", "4.50"])
        let salary = preview.entries[1]
        XCTAssertEqual(salary.categoryAccount, "Income:Other")
        XCTAssertEqual(salary.postings.map(\.amount), ["2000.00", "-2000.00"])
        XCTAssertEqual(preview.entries[2].postings.map(\.amount), ["-1.25", "1.25"])
        // Entries are importable as they stand.
        XCTAssertNoThrow(try BookkeepingDraft.imported(preview.entries).validate())
        XCTAssertEqual(LedgerCSVImportParser.documentPath(preview: preview),
                       "transactions/2026/documents/imports/2026-11-03_2026-11-06-demo-bank-\(preview.importID).csv")
    }

    func testDeviceCSVWithoutAMatchingAccountLeavesTheMappingToTheReview() throws {
        let registry = try LedgerImportChannelRegistry.decode(Self.demoRegistryJSON)
        let demo = try XCTUnwrap(registry.channel("demo-bank"))
        // An empty ledger: nothing to fall back on, nothing invented.
        let preview = try LedgerCSVImportParser.preview(
            channel: demo, fileName: "november.csv", data: Self.demoCSV,
            ledger: .init(accounts: [], operatingCurrency: "EUR"), detected: false)
        XCTAssertEqual(preview.providerDetection.confidence, "medium")
        XCTAssertTrue(preview.entries.allSatisfy { $0.fundingAccount.isEmpty })
        XCTAssertTrue(preview.warnings.contains { $0.contains("统一设置资金账户") })
        XCTAssertThrowsError(try BookkeepingDraft.imported(preview.entries).validate())
        // The review maps every entry onto an account the person created.
        let mapped = try preview.entries.map { entry in
            try XCTUnwrap(ImportEntryAccounts.applying(category: entry.categoryAccount, funding: "Assets:Bank:Mine",
                                                       to: entry, allowed: ["Assets:Bank:Mine"]))
        }
        XCTAssertTrue(mapped.allSatisfy { $0.postings.contains { $0.account == "Assets:Bank:Mine" } })
        XCTAssertNoThrow(try BookkeepingDraft.imported(mapped).validate())
    }

    func testDeviceCSVReadsOutflowAndInflowColumnsAndReportsBadRows() throws {
        let channel = LedgerImportChannel(id: "split-bank", label: "Split Bank", csv: LedgerCSVImportFormat(
            header: ["Date", "Paid out", "Paid in"], date: "Date", outflow: "Paid out", inflow: "Paid in",
            narration: "Memo", currency: nil))
        let csv = Data("\u{FEFF}Date,Memo,Paid out,Paid in\r\n2026-02-01,Rent,950.00,\r\n2026-02-02,Interest,,0.12\r\nsoon,Typo,1,\r\n".utf8)
        let preview = try LedgerCSVImportParser.preview(
            channel: channel, fileName: "feb.csv", data: csv,
            ledger: .init(accounts: [("Expenses:Home", "GBP")], operatingCurrency: "GBP"), detected: true)
        XCTAssertEqual(preview.entries.map(\.narration), ["Rent", "Interest"])
        XCTAssertEqual(preview.entries.map(\.currency), ["GBP", "GBP"])
        // No Expenses:Other: the ledger's own expense account is used.
        XCTAssertEqual(preview.entries[0].categoryAccount, "Expenses:Home")
        XCTAssertEqual(preview.entries[0].postings.last?.amount, "950.00")
        XCTAssertEqual(preview.entries[1].postings.first?.amount, "0.12")
        XCTAssertEqual(preview.excludedRowCount, 1)
        XCTAssertTrue(preview.warnings.contains { $0.contains("第 4 行") })
    }

    func testDeviceCSVErrorsNameWhatIsMissing() throws {
        let registry = try LedgerImportChannelRegistry.decode(Self.demoRegistryJSON)
        let demo = try XCTUnwrap(registry.channel("demo-bank"))
        let ledger = LedgerCSVImportParser.LedgerContext(accounts: [], operatingCurrency: "USD")
        XCTAssertThrowsError(try LedgerCSVImportParser.preview(channel: demo, fileName: "x.csv",
            data: Data("a,b\n1,2\n".utf8), ledger: ledger, detected: false)) { error in
            XCTAssertEqual(error as? LedgerCSVImportParser.ParseError, .headerNotFound(["Posted", "Description", "Amount"]))
        }
        XCTAssertThrowsError(try LedgerCSVImportParser.preview(channel: demo, fileName: "x.csv",
            data: Data("Posted,Description,Amount\n".utf8), ledger: ledger, detected: false)) { error in
            XCTAssertEqual(error as? LedgerCSVImportParser.ParseError, .noRows)
        }
    }

    func testDecimalParsingStaysExact() {
        XCTAssertEqual(LedgerCSVImportParser.parseDecimal("-1,234.50"), Decimal(string: "-1234.50"))
        XCTAssertEqual(LedgerCSVImportParser.parseDecimal("(12.00)"), Decimal(string: "-12"))
        XCTAssertEqual(LedgerCSVImportParser.parseDecimal("¥ 8.10"), Decimal(string: "8.10"))
        XCTAssertEqual(LedgerCSVImportParser.parseDecimal("+3"), Decimal(3))
        XCTAssertNil(LedgerCSVImportParser.parseDecimal("1.2.3"))
        XCTAssertNil(LedgerCSVImportParser.parseDecimal("n/a"))
    }

    // MARK: - Setup templates

    func testSetupTemplatesComeFromTheRegistry() {
        let registry = LedgerImportChannelRegistry(channels: [
            LedgerImportChannel(id: "card", label: "Card", setup: .init(order: 1, isDefault: true, template: .init(
                kind: .statement, path: "imports/card-config.yaml", title: "Card import",
                accountRoot: "Liabilities:CreditCard", accountMarks: ["Demo"], fallbackCurrency: "SGD"))),
            LedgerImportChannel(id: "closed", label: "Closed", enabled: false,
                                setup: .init(order: 2, template: .init(kind: .wechat, path: "imports/closed.yaml"))),
        ])
        let configs = LedgerImportTemplates.configs(channels: [], currency: "USD", accounts: [], categories: [],
                                                    registry: registry)
        XCTAssertEqual(configs.map(\.path), ["imports/card-config.yaml"])
        XCTAssertTrue(configs[0].content.contains("defaultCurrency: SGD"))
        XCTAssertFalse(configs[0].content.contains("defaultCashAccount"))
        XCTAssertTrue(LedgerImportTemplates.configs(channels: ["closed", "manual"], currency: "USD", accounts: [],
                                                    categories: [], registry: registry).isEmpty)
        XCTAssertEqual(registry.setupChannelIDs, ["card", "manual"])
    }

    // MARK: - Custom institutions and accounts

    func testCustomAccountsNameAnyInstitution() {
        var spec = CustomAccountSpec(category: .bank, institution: "Demo Bank", detail: "", code: "DemoBank")
        XCTAssertEqual(spec.accountPath, "Assets:Bank:DemoBank")
        XCTAssertEqual(spec.alias, "Demo Bank")
        XCTAssertTrue(spec.isValid)
        spec.code = "demo bank:checking!"
        XCTAssertEqual(spec.institutionCode, "Demobank:Checking")
        spec.category = .credit
        spec.code = "Chase"
        spec.detail = "Sapphire"
        XCTAssertEqual(spec.accountPath, "Liabilities:CreditCard:Chase:Sapphire")
        XCTAssertEqual(spec.alias, "Demo Bank (Sapphire)")
        XCTAssertFalse(CustomAccountSpec(category: .wallet, institution: "  ", code: "X").isValid)
    }
}

#if os(iOS)
/// The whole path on a real local ledger, offline: a channel that exists only
/// as data imports into an account the person created, and both survive a
/// relaunch. Needs the app-linked LedgerCore and Beancount runtime.
final class LedgerImportChannelsLocalLedgerTests: XCTestCase {
    func testCustomChannelImportsIntoACustomAccountAndSurvivesRelaunch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CustomChannel-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let catalog = LocalLedgerCatalog(rootDirectory: root)
        let descriptor = try await catalog.create(name: "Custom channel", currency: "USD")
        let repository = catalog.repository(for: descriptor)

        // The app reads the ledger before it writes; a write is authorized
        // against the revision it read.
        _ = try await repository.importDocuments()
        // An institution no preset lists.
        let spec = CustomAccountSpec(category: .bank, institution: "Demo Bank", detail: "Checking", code: "DemoBank")
        try await repository.addAccount(input: LedgerAccountInput(date: "1970-01-01", account: spec.accountPath,
                                                                  alias: spec.alias, currency: "USD"))
        XCTAssertEqual(spec.accountPath, "Assets:Bank:DemoBank:Checking")

        let registry = try LedgerImportChannelRegistry.decode(LedgerImportChannelsTests.demoRegistryJSON)
        let demo = try XCTUnwrap(registry.detectOnDevice(fileName: "november.csv", data: LedgerImportChannelsTests.demoCSV))
        let file = LedgerImportSelectedFile(name: "november.csv", data: LedgerImportChannelsTests.demoCSV)
        let before = try await repository.workspace.currentRevision()
        let preview = try await repository.previewDeviceImport(
            channel: demo, file: file,
            ledger: .init(accounts: [(spec.accountPath, "USD"), ("Expenses:Other", "USD"), ("Income:Other", "USD")],
                          operatingCurrency: "USD"),
            detected: true)
        // A preview writes nothing.
        let afterPreview = try await repository.workspace.currentRevision()
        XCTAssertEqual(before?.id, afterPreview?.id)
        XCTAssertTrue(preview.entries.allSatisfy { $0.fundingAccount == spec.accountPath })

        let prepared = try await repository.prepareImport(.init(importID: preview.importID, provider: preview.provider,
                                                                entries: preview.entries))
        let result = try await repository.commitPrepared(prepared)
        XCTAssertEqual(result?.ok, true)
        XCTAssertEqual(result?.count, 3)
        let documentPath = try XCTUnwrap(result?.documentFile)

        // A second commit of the same preview is refused.
        do {
            _ = try await repository.prepareImport(.init(importID: preview.importID, provider: preview.provider,
                                                         entries: preview.entries))
            XCTFail("A committed device preview must not be reused")
        } catch {}

        let relaunched = LocalLedgerCatalog(rootDirectory: root).repository(for: descriptor)
        let transactions = try await relaunched.globalTransactions().transactions
        XCTAssertEqual(transactions.count, 3)
        XCTAssertTrue(transactions.allSatisfy { $0.postings.contains { $0.account == spec.accountPath } })
        let documents = try await relaunched.importDocuments()
        let archived = try XCTUnwrap(documents.first { $0.path == documentPath })
        XCTAssertEqual(registry.providerID(of: archived), "demo-bank")
        let opened = try await relaunched.workspace.withCurrentSnapshot { _, snapshot in
            try String(contentsOf: snapshot.appendingPathComponent(documentPath), encoding: .utf8)
        }
        XCTAssertEqual(opened, String(decoding: LedgerImportChannelsTests.demoCSV, as: UTF8.self))
        let ledgerText = try await relaunched.workspace.withCurrentSnapshot { _, snapshot in
            let files = FileManager.default.enumerator(at: snapshot.resolvingSymlinksInPath(), includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "bean" } ?? []
            return try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        }
        XCTAssertTrue(ledgerText.contains("open \(spec.accountPath) USD"))
    }
}
#endif
