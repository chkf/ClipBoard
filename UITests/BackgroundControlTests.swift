#if canImport(AppIntentsTesting)
import AppIntentsTesting
import XCTest

@available(iOS 27.0, *)
@MainActor final class BackgroundControlTests: XCTestCase {
    private func invoke(_ intent: AppIntentDefinition, host: XCUIApplication, other: XCUIApplication) async throws {
        _ = try await intent.makeIntent().run()
        XCTAssertTrue(other.wait(for: .runningForeground, timeout: 3))
        XCTAssertNotEqual(host.state, .runningForeground)
    }

    private func verify(_ fixture: String, replies: [String]) async throws {
        let host = XCUIApplication()
        host.launchArguments = ["-AllowStartingMonitorFromShortcuts", fixture == "denied" ? "NO" : "YES",
                                "-AllowShortcutOnly", "NO"]
        host.launchEnvironment["CLIPBOARD_CONTROL_FIXTURE"] = fixture
        host.launch()
        XCTAssertTrue(host.buttons["monitorSettings"].waitForExistence(timeout: 15))
        let definitions = IntentDefinitions(bundleIdentifier: "net.chkf.Clipboard")
        let intent = definitions.intents["ToggleClipboardMonitor"]
        let other = XCUIApplication(bundleIdentifier: "net.chkf.ClipboardTestHost")
        other.launch()
        XCTAssertTrue(other.wait(for: .runningForeground, timeout: 15))
        XCTAssertNotEqual(host.state, .runningForeground)
        if fixture == "location" {
            // Let foreground grace expire. Only the simulator supplies a location.
            try await Task.sleep(for: .seconds(35))
        }
        for index in replies.indices {
            if fixture == "location", index == 1 { try await Task.sleep(for: .seconds(10)) }
            try await invoke(intent, host: host, other: other)
        }
        // Inspect the trace only after the other app has stayed in front throughout.
        host.activate()
        let label = host.staticTexts["controlTrace"]
        XCTAssertTrue(label.waitForExistence(timeout: 8), host.debugDescription)
        XCTAssertEqual(label.label, replies.map { "background/" + $0 + "|" }.joined())
    }

    func testSystemLocationAfterForegroundGrace() async throws {
        try await verify("location", replies: ["复制监听已开启。再次运行可停止。", "复制监听已停止。"])
    }

    func testNoForegroundWhenNotOptedIn() async throws {
        try await verify("denied", replies: ["请先在 Clipboard 允许快捷指令开启监听。"])
    }

    func testLiveActivityToggleKeepsOtherAppInFront() async throws {
        try await verify("activity", replies: ["复制监听已开启。再次运行可停止。", "复制监听已停止。"])
    }
}
#endif
