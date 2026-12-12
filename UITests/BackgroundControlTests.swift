#if canImport(AppIntentsTesting)
import AppIntentsTesting
import XCTest

@available(iOS 27.0, *)
@MainActor final class BackgroundControlTests: XCTestCase {
    private let host = XCUIApplication()
    private let other = XCUIApplication(bundleIdentifier: "net.chkf.ClipboardTestHost")

    private func enterOtherApp() async throws {
        other.activate()
        XCTAssertTrue(other.wait(for: .runningForeground, timeout: 20))
        for _ in 0..<30 {
            if host.state != .runningForeground { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertNotEqual(host.state, .runningForeground)
    }

    private func invoke() async throws {
        for attempt in 0...10 {
            do {
                let definitions = IntentDefinitions(bundleIdentifier: "net.chkf.Clipboard")
                _ = try await definitions.intents["ToggleClipboardMonitor"].makeIntent().run()
                break
            } catch {
                let e = error as NSError
                // Only retry a metadata lookup that failed *before* dispatch.
                guard e.domain == "AppIntentsServicesMetadataErrorDomain", e.code == 400,
                      e.localizedDescription.contains("is not present"), attempt < 10 else { throw error }
                try await Task.sleep(for: .seconds(5))
            }
        }
        XCTAssertTrue(other.wait(for: .runningForeground, timeout: 5))
        XCTAssertNotEqual(host.state, .runningForeground)
    }

    // Keep both apps alive for the whole sequence. Killing the host between
    // the entitlement check and the toggle tests also destroys its test session.
    func testBackgroundControlSequence() async throws {
        continueAfterFailure = false
        host.launchArguments = ["-AllowStartingMonitorFromShortcuts", "NO", "-AllowShortcutOnly", "NO"]
        host.launchEnvironment["CLIPBOARD_CONTROL_FIXTURE"] = "location"
        host.launch()
        let permission = host.buttons["testControlPermission"]
        let prepare = host.buttons["testPrepare"]
        let trace = host.staticTexts["controlTrace"]
        XCTAssertTrue(permission.waitForExistence(timeout: 20))
        XCTAssertEqual(permission.label, "Disabled")
        // Wait for the system to finish indexing App Intents after a fresh install.
        try await enterOtherApp()
        try await Task.sleep(for: .seconds(15))
        try await invoke()
        host.activate()
        let denied = "background/请先在 Clipboard 允许快捷指令开启监听。|"
        XCTAssertTrue(trace.waitForExistence(timeout: 12))
        XCTAssertEqual(trace.label, denied)
        print("Permission denied without presenting Clipboard")

        permission.tap()
        XCTAssertTrue(permission.wait(for: \.label, toEqual: "Enabled", timeout: 10))
        XCTAssertEqual(prepare.label, "Prepare")
        prepare.tap()
        XCTAssertTrue(prepare.wait(for: \.label, toEqual: "Release", timeout: 15), host.debugDescription)
        try await enterOtherApp()
        try await Task.sleep(for: .seconds(35))
        for _ in 0..<2 {
            try await invoke()
            try await Task.sleep(for: .seconds(10))
            try await invoke()
            try await Task.sleep(for: .seconds(2))
        }
        host.activate()
        let pair = "background/复制监听已开启。再次运行可停止。|background/复制监听已停止。|"
        XCTAssertTrue(trace.waitForExistence(timeout: 10))
        XCTAssertEqual(trace.label, denied + pair + pair)
        XCTAssertEqual(prepare.label, "Release")
        prepare.tap()
        XCTAssertTrue(prepare.wait(for: \.label, toEqual: "Prepare", timeout: 12))
        print("Two complete background start/stop cycles; released the prepared indicator")
    }
}
#endif
