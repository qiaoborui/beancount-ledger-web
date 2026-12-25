import Foundation
import XCTest
@testable import LedgerMobile

final class LedgerPricesTests: XCTestCase {
    private func usd(_ date: String, _ amount: String = "7.0449") -> LedgerPriceEntry {
        LedgerPriceEntry(date: date, commodity: "USD", amount: amount, currency: "CNY")
    }

    func testPriceLinesAreReadAndOthersIgnored() {
        XCTAssertEqual(LedgerPriceEntry(line: "2026-12-24 price USD  7.044900 CNY ; note"), usd("2026-12-24", "7.044900"))
        for line in ["2026-12-24 commodity USD", "; 2026-12-24 price USD 7 CNY", "2026-12-24 price USD CNY", "  name: \"price\""] {
            XCTAssertNil(LedgerPriceEntry(line: line), line)
        }
    }

    func testTypedPricesAreCheckedAndTidied() {
        XCTAssertEqual(LedgerPriceEntry.validated(date: "2026-12-24", commodity: " voo ", amount: "1,648.43", currency: "usd"),
                       LedgerPriceEntry(date: "2026-12-24", commodity: "VOO", amount: "1648.43", currency: "USD"))
        for (commodity, amount, currency) in [("VOO", "0", "USD"), ("VOO", "-1", "USD"), ("VOO", "1e5", "USD"), ("VOO", "", "USD"),
                                              ("USD", "1", "USD"), ("沪深300", "4", "CNY"), ("V OO", "1", "USD")] {
            XCTAssertNil(LedgerPriceEntry.validated(date: "2026-12-24", commodity: commodity, amount: amount, currency: currency))
        }
        XCTAssertNil(LedgerPriceEntry.validated(date: "2026-02-30", commodity: "VOO", amount: "1", currency: "USD"))
    }

    func testFileIsSortedKeepsOnePriceADayAndRefusesHandEdits() throws {
        let file = LedgerPricesFile(entries: [usd("2026-12-24"), usd("2026-12-23", "7.05"), usd("2026-12-24", "7.06")])
        XCTAssertEqual(file.text, "; BeanPilot 写入的汇率和价格。\n2026-12-23 price USD 7.05 CNY\n2026-12-24 price USD 7.06 CNY\n")
        XCTAssertEqual(LedgerPricesFile(text: file.text), file)
        XCTAssertNil(LedgerPricesFile(text: file.text + "; my note\n"))
        XCTAssertNil(LedgerPricesFile(text: file.text + "2026-12-25 price USD 7 CNY ; mine\n"))
        XCTAssertTrue(LedgerPricesFile.owns("prices/2026.bean"))
        XCTAssertTrue(LedgerPricesFile.owns("beanpilot/prices/2026.bean"))
        XCTAssertFalse(LedgerPricesFile.owns("prices.bean"))
        XCTAssertFalse(LedgerPricesFile.owns("mine/prices/2026.bean"))
    }

    func testTwoDevicesMergePriceByPrice() {
        let base = LedgerPricesFile(entries: [usd("2026-12-01"), usd("2026-12-02"), usd("2026-12-03")])
        let ours = LedgerPricesFile(entries: [usd("2026-12-01", "7.1"), usd("2026-12-02"), usd("2026-12-03"), usd("2026-12-04")])
        let theirs = LedgerPricesFile(entries: [usd("2026-12-01"), usd("2026-12-02", "7.2"), usd("2026-12-05")])
        XCTAssertEqual(LedgerPricesFile.merged(base: base, ours: ours, theirs: theirs).entries,
                       [usd("2026-12-01", "7.1"), usd("2026-12-02", "7.2"), usd("2026-12-04"), usd("2026-12-05")])
    }

    func testOnlyForeignISOCurrenciesAreOffered() {
        XCTAssertEqual(LedgerExchangeRateSettings.currencies(in: ["CNY", "USD", "RC", "VOO", "HKD", "SZ159350"], target: "CNY"),
                       ["HKD", "USD"])
    }

    func testRateKeepsTheSourceDateAndPlainDecimals() throws {
        let data = Data(#"[{"date":"2026-12-23","base":"IDR","quote":"CNY","rate":0.00045}]"#.utf8)
        XCTAssertEqual(try LedgerExchangeRateClient.entry(from: data, currency: "IDR", target: "CNY").directive,
                       "2026-12-23 price IDR 0.00045 CNY")
        let tiny = Data(#"[{"date":"2026-12-23","base":"IDR","quote":"USD","rate":6.2e-05}]"#.utf8)
        XCTAssertEqual(try LedgerExchangeRateClient.entry(from: tiny, currency: "IDR", target: "USD").amount, "0.000062")
        XCTAssertThrowsError(try LedgerExchangeRateClient.entry(from: data, currency: "USD", target: "CNY"))
        XCTAssertThrowsError(try LedgerExchangeRateClient.entry(from: Data("{}".utf8), currency: "USD", target: "CNY"))
    }

    func testOneFailedCurrencyKeepsTheOthers() async throws {
        let client = LedgerExchangeRateClient { url in
            let query = url.query ?? ""
            guard query.contains("base=USD") else { throw URLError(.timedOut) }
            XCTAssertEqual(query, "base=USD&quotes=CNY")
            return Data(#"[{"date":"2026-12-24","base":"USD","quote":"CNY","rate":7.0449}]"#.utf8)
        }
        let result = try await client.rates(["HKD", "USD"], in: "CNY")
        XCTAssertEqual(result.entries, [usd("2026-12-24")])
        XCTAssertEqual(result.failed, ["HKD"])
    }
}
