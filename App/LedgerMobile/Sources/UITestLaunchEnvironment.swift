import Foundation

/// Launch environment for UI test runners that can only pass arguments.
///
/// XCUITest sets `launchEnvironment`; the e2e suite (`e2e/`) launches the app
/// through the simulator with arguments only. Each `--env KEY=VALUE` pair is
/// set as an environment variable before anything reads one, so both kinds of
/// test configure the app the same way (`LEDGER_LOCAL_TEST_ID`,
/// `LEDGER_TEST_UNLOCK_DELAY`, ...). Debug simulator builds only.
enum UITestLaunchEnvironment {
    static func apply(arguments: [String] = ProcessInfo.processInfo.arguments) {
        #if DEBUG && targetEnvironment(simulator)
        var index = arguments.startIndex
        while let flag = arguments[index...].firstIndex(of: "--env"), flag + 1 < arguments.endIndex {
            let pair = arguments[flag + 1]
            if let equals = pair.firstIndex(of: "="), equals != pair.startIndex {
                setenv(String(pair[..<equals]), String(pair[pair.index(after: equals)...]), 1)
            }
            index = flag + 2
        }
        #endif
    }
}
