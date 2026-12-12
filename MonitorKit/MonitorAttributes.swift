import ActivityKit
import Foundation

// Deliberately keep text, location, item counts and pairing keys out of the widget.
struct MonitorAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let ready: Bool
    }
    let startedAt: Date
    let keepReady: Bool
}
