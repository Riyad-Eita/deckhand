import Foundation
import UserNotifications

/// Test and recording runs are silent: launched with the DEBUG seeds, the app neither speaks nor plays notification
/// sounds, so a UI test on a developer's Mac never talks through its speakers. Release builds are never quiet.
enum Quiet {
    static let isOn: Bool = {
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        if env["DECKHAND_SOUND"] == "1" { return false }
        return env.keys.contains { $0.hasPrefix("DECKHAND_") }
        #else
        return false
        #endif
    }()

    /// The sound for a notification: none while quiet.
    static var notificationSound: UNNotificationSound? { isOn ? nil : .default }
}
