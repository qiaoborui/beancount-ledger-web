import SwiftUI
import UIKit
import XCTest
@testable import LedgerMobile

/// Draws Pilot's conversation column (iPad and Mac) to PNG files for a
/// person to look at: beside a stand-in conversation at iPad width in light
/// and dark, on its own, at a large text size, hidden by the privacy cover,
/// and its empty and no-result states. Every title is invented.
///
/// Skipped unless `SNAPSHOT_DIR` is set (an empty value writes to the
/// temporary directory). From xcodebuild, pass it as
/// `TEST_RUNNER_SNAPSHOT_DIR=/some/dir`. Files are named `history-*.png`.
/// Needs the app host (UIKit windows), so it is not in the SwiftPM target.
@MainActor
final class LedgerAgentHistoryColumnSnapshotTests: XCTestCase {
    private static let ipad = CGSize(width: 1180, height: 820)
    private static let column = CGSize(width: LedgerAgentHistoryColumnState.width, height: 820)

    func testWritesHistoryColumnSnapshots() throws {
        guard let value = ProcessInfo.processInfo.environment["SNAPSHOT_DIR"] else {
            throw XCTSkip("Set SNAPSHOT_DIR to write the history column's snapshots.")
        }
        let directory = URL(fileURLWithPath: value.isEmpty ? NSTemporaryDirectory() : value, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let full = Self.content
        for (style, name) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
            try write(Self.page(column(full)), size: Self.ipad, style: style, name: "ipad-\(name)", in: directory)
            try write(column(full), size: Self.column, style: style, name: "column-\(name)", in: directory)
            try write(column(.empty), size: Self.column, style: style, name: "empty-\(name)", in: directory)
            try write(column(.init(groups: [], total: full.total), query: "旅行"), size: Self.column, style: style,
                      name: "no-results-\(name)", in: directory)
        }
        try write(column(Self.searched, query: "房租"), size: Self.column, style: .light, name: "search-light",
                  in: directory)
        try write(column(full).environment(\.dynamicTypeSize, .xxxLarge), size: Self.column, style: .light,
                  name: "column-xxxlarge", in: directory)
        try write(column(full, redacted: true), size: Self.column, style: .light, name: "redacted-light", in: directory)
    }

    // MARK: Views

    private func column(_ content: LedgerAgentHistoryColumnContent, query: String = "",
                        redacted: Bool = false) -> LedgerAgentHistoryColumn {
        LedgerAgentHistoryColumn(content: content, query: .constant(query), redacted: redacted)
    }

    /// The column where it sits on an iPad: right of a stand-in conversation.
    private static func page(_ column: some View) -> some View {
        HStack(spacing: 0) {
            ZStack(alignment: .top) {
                BalancedPalette.page
                VStack(alignment: .leading, spacing: 14) {
                    Text("十一月房租和水电对一下")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 70)
                    RoundedRectangle(cornerRadius: 18).fill(BalancedPalette.sunken)
                        .frame(width: 300, height: 44)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    RoundedRectangle(cornerRadius: 6).fill(BalancedPalette.rule).frame(height: 12)
                    RoundedRectangle(cornerRadius: 6).fill(BalancedPalette.rule).frame(width: 420, height: 12)
                    RoundedRectangle(cornerRadius: 6).fill(BalancedPalette.rule).frame(width: 360, height: 12)
                }
                .frame(maxWidth: 640)
                .padding(.horizontal, 40)
            }
            column.frame(width: LedgerAgentHistoryColumnState.width)
        }
    }

    // MARK: Content

    private static func entry(_ title: String, _ preview: String, _ time: String, current: Bool = false,
                              pinned: Bool = false, running: Bool = false,
                              unwritten: Bool = false) -> LedgerAgentHistoryEntry {
        LedgerAgentHistoryEntry(id: UUID(), title: title, preview: preview, time: time, current: current,
                                pinned: pinned, running: running, unwritten: unwritten)
    }

    private static let content = LedgerAgentHistoryColumnContent(groups: [
        .init(section: .pinned, entries: [
            entry("年度预算", "按上月实际调了餐饮和交通两项。", "11月2日", pinned: true),
            entry("信用卡还款日", "两张卡的账单日和还款日已经列好。", "周一", pinned: true),
        ]),
        .init(section: .today, entries: [
            entry("十一月房租和水电对一下", "房租 3,200 已对上，电费比上月多 46。", "14:05", current: true),
            entry("把这张超市小票记一下", "正在读取小票里的 9 个商品…", "13:41", running: true),
            entry("午饭的分类改成工作餐", "已改好，等你确认写入账本。", "12:10", unwritten: true),
        ]),
        .init(section: .yesterday, entries: [
            entry("打车费用汇总", "十一月打车共 18 次，合计 412.60。", "21:37"),
            entry("周末去了趟宜家", "家居分类下新增了 3 笔。", "10:02"),
        ]),
        .init(section: .week, entries: [
            entry("咖啡是不是喝太多了", "本月咖啡 27 杯，比上月多 6 杯。", "周四"),
            entry("工资到账核对", "到账金额和工资条一致。", "周二"),
        ]),
        .init(section: .earlier, entries: [
            entry("十月账单导入", "导入了 126 笔，跳过 4 笔重复的。", "10月31日"),
            entry("旅行开销整理一下这次去海边的所有花费包括机票酒店", "共 5,860，最大的一笔是酒店。", "10月8日"),
            entry("去年年终复盘", "全年储蓄率 31%。", "2025/12/30"),
        ]),
    ], total: 12)

    private static let searched = LedgerAgentHistoryColumnContent(groups: [
        .init(section: .today, entries: [
            entry("十一月房租和水电对一下", "房租 3,200 已对上，电费比上月多 46。", "14:05", current: true),
        ]),
    ], total: 12)

    // MARK: Drawing

    private func write(_ view: some View, size: CGSize, style: UIUserInterfaceStyle, name: String,
                       in directory: URL) throws {
        let host = UIHostingController(rootView: view)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow()
        }
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = host
        window.isHidden = false
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        // Lazy stacks and fonts settle over a few turns of the run loop.
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        window.isHidden = true
        window.rootViewController = nil
        let data = try XCTUnwrap(image.pngData())
        let url = directory.appendingPathComponent("history-\(name).png")
        try data.write(to: url)
        XCTAssertEqual(image.size, size)
        add(XCTAttachment(image: image))
    }
}
