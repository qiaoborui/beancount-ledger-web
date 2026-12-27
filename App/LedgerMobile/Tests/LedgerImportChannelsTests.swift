import Foundation
import XCTest
@testable import LedgerMobile

/// The import channel registry: channels are data, a made-up channel is
/// added by data alone, and channels that go away degrade instead of
/// vanishing.
final class LedgerImportChannelsTests: XCTestCase {
    /// A channel that exists only as registry data: no view knows its id.
    static let demoRegistryJSON = Data("""
    {"channels": [
      {"id": "demo-bank", "label": "Demo Bank", "compactLabel": "Demo",
       "systemImage": "building.columns", "detail": "Demo statement CSV", "extensions": [".csv"]},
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
                       ["alipay", "alipay-small-purse", "wechat", "meituan", "cmb", "ccb-credit", "hsbchk-credit", "cmb-checking",
                        "jd", "table", "bank-file", "pdf"])
        XCTAssertTrue(registry.channels.allSatisfy(\.enabled))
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
        XCTAssertEqual(demo.compactLabel, "Demo")
        XCTAssertEqual(demo.info.extensions, [".csv"])
        XCTAssertEqual(registry.enabledChannels.map(\.id), ["demo-bank", "alipay"])
        // The closed channel is listed but not offered.
        XCTAssertNotNil(registry.channel("old-wallet"))
        XCTAssertNil(registry.enabledChannel("old-wallet"))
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
            // Parsed on the device by an older version, the channel removed since.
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

    // MARK: - Tables with no channel

    func testTableChoiceDecodesAndTellsColumnsApart() throws {
        let choice = try JSONDecoder().decode(LedgerImportTableChoice.self, from: Data("""
        {"header": ["Posted", "Text", "Amount", "Balance"],
         "rows": [["11/03/2026", "", "-4.50", "95.50"], ["11/05/2026", "Salary", "2000.00", "2095.50"]],
         "columns": {"name": "november", "date": 0, "amount": 2, "description": 1, "balance": 3,
                     "sign": "negativeOut", "dateOrder": "mdy"},
         "sample": [{"date": "2026-11-03", "amount": "-4.50", "currency": "USD", "payee": "", "description": "Coffee"}],
         "rowCount": 2, "unreadCount": 0, "balance": {"checked": 1, "matched": 1}, "recognized": false}
        """.utf8))
        XCTAssertEqual(choice.example(1), "Salary")
        XCTAssertEqual(choice.example(9), "")
        XCTAssertTrue(choice.balance.holds)
        XCTAssertTrue(choice.sample[0].isOutflow)
        XCTAssertEqual(choice.sample[0].title, "Coffee")
        XCTAssertEqual(choice.sample[0].detail, "2026-11-03")

        var columns = choice.columns
        XCTAssertFalse(columns.usesTwoAmounts)
        columns.useTwoAmounts(true)
        XCTAssertEqual([columns.amount, columns.outflow, columns.inflow], [nil, 2, nil])
        XCTAssertTrue(columns.usesTwoAmounts)
        columns.useTwoAmounts(false)
        XCTAssertEqual(columns, choice.columns)
        // What the person confirms goes back in the shape it came.
        XCTAssertEqual(try JSONDecoder().decode(LedgerImportTableColumns.self, from: JSONEncoder().encode(columns)), columns)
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
/// The whole path on a real local ledger, offline: a table no channel knows is
/// imported with the columns the person confirms into an account they created,
/// and the next one needs neither. Needs the app-linked LedgerCore and
/// Beancount runtime.
final class LedgerImportTableLocalLedgerTests: XCTestCase {
    func testAnUnknownTableIsConfirmedOnceAndSurvivesRelaunch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UnknownTable-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let catalog = LocalLedgerCatalog(rootDirectory: root)
        let descriptor = try await catalog.create(name: "Unknown table", currency: "USD")
        let repository = catalog.repository(for: descriptor)

        // The app reads the ledger before it writes; a write is authorized
        // against the revision it read.
        _ = try await repository.importDocuments()
        // An institution no preset lists.
        let spec = CustomAccountSpec(category: .bank, institution: "Demo Bank", detail: "Checking", code: "DemoBank")
        try await repository.addAccount(input: LedgerAccountInput(date: "1970-01-01", account: spec.accountPath,
                                                                  alias: spec.alias, currency: "USD"))

        let file = LedgerImportSelectedFile(name: "november.csv", data: LedgerImportChannelsTests.demoCSV)
        let before = try await repository.workspace.currentRevision()
        do {
            _ = try await repository.previewImport(file: file, provider: nil, alipayFundRounding: false, archivePassword: "")
            XCTFail("A table seen for the first time must ask for its columns")
        } catch {}
        let choice = try await repository.importTableChoice(file: file, columns: nil)
        XCTAssertFalse(choice.recognized)
        XCTAssertNil(choice.problem)
        XCTAssertEqual(choice.sample.map(\.amount), ["-4.50", "2000.00", "-1.25"])
        var columns = choice.columns
        columns.name = "Demo Bank"
        let preview = try await repository.previewImport(file: file, provider: nil, alipayFundRounding: false,
                                                         archivePassword: "", columns: columns)
        XCTAssertEqual(preview.provider, LedgerImportChannel.tableID)
        XCTAssertEqual(preview.entries.count, 3)
        // A preview writes nothing.
        let afterPreview = try await repository.workspace.currentRevision()
        XCTAssertEqual(before?.id, afterPreview?.id)

        let allowed = [spec.accountPath, "Expenses:Unknown", "Income:Unknown"]
        let entries = try preview.entries.map { entry in
            try XCTUnwrap(ImportEntryAccounts.applying(category: entry.categoryAccount, funding: spec.accountPath,
                                                       to: entry, allowed: allowed))
        }
        let prepared = try await repository.prepareImport(
            .init(importID: preview.importID, provider: preview.provider, entries: entries),
            additions: .init(rules: [.init(method: "Demo Bank", account: spec.accountPath)]))
        let result = try await repository.commitPrepared(prepared)
        XCTAssertEqual(result?.count, 3)
        let documentPath = try XCTUnwrap(result?.documentFile)

        // A second commit of the same preview is refused.
        do {
            _ = try await repository.prepareImport(.init(importID: preview.importID, provider: preview.provider,
                                                         entries: entries))
            XCTFail("A committed preview must not be reused")
        } catch {}

        let relaunched = LocalLedgerCatalog(rootDirectory: root).repository(for: descriptor)
        let transactions = try await relaunched.globalTransactions().transactions
        XCTAssertEqual(transactions.count, 3)
        XCTAssertTrue(transactions.allSatisfy { $0.postings.contains { $0.account == spec.accountPath } })
        let documents = try await relaunched.importDocuments()
        // The commit names the file where it was staged; the list, inside the ledger.
        let archived = try XCTUnwrap(documents.first { $0.path.map { documentPath.hasSuffix("/" + $0) } == true })
        XCTAssertEqual(LedgerImportChannelRegistry.builtIn.providerID(of: archived), LedgerImportChannel.tableID)

        // The next bill of the same shape imports on its own.
        let next = Data("Posted,Description,Amount,Currency\n12/01/2026,Tea,-3.00,USD\n".utf8)
        let again = try await relaunched.previewImport(file: .init(name: "december.csv", data: next), provider: nil,
                                                       alipayFundRounding: false, archivePassword: "")
        XCTAssertEqual(again.entries.map(\.fundingAccount), [spec.accountPath])
    }
}
#endif
