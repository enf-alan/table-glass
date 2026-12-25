import AppKit
import UserNotifications

/// "Auto start TableGlass for scheduled tasks": a launch agent of the user that starts the app at the times of the tasks.
struct TaskStarter {
    static let label = "io.github.enf-alan.tableglass.tasks"
    /// The app was started by the agent: no window, and it ends when nothing runs any more.
    static let argument = "tasks.background"
    var file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(Self.label).plist")
    var executable = Bundle.main.executablePath ?? CommandLine.arguments[0]

    static func times(_ tasks: [ScheduledTask], calendar: Calendar = .current) -> [[String: Int]] {
        var out: [[String: Int]] = []
        for rhythm in tasks.filter(\.isOn).map(\.rhythm) {
            let clock = ["Hour": rhythm.hour, "Minute": rhythm.minute]
            switch rhythm.kind {
            case .manually: break
            case .hourly: out.append(["Minute": rhythm.minute])
            case .daily: out.append(clock)
            case .weekly: out += rhythm.weekdays.sorted().map { clock.merging(["Weekday": $0 - 1]) { a, _ in a } }
            // The last day of a short month too; the app sees that nothing is due on the others and ends.
            case .monthly: out += (min(rhythm.day, 28)...max(rhythm.day, 28)).filter { $0 <= rhythm.day }.map { clock.merging(["Day": $0]) { a, _ in a } }
            case .once:
                let parts = calendar.dateComponents([.month, .day], from: rhythm.date)
                out.append(clock.merging(["Month": parts.month ?? 1, "Day": parts.day ?? 1]) { a, _ in a })
            }
        }
        return out.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    func content(_ tasks: [ScheduledTask]) -> [String: Any]? {
        let times = Self.times(tasks)
        guard !times.isEmpty else { return nil }
        return [
            "Label": Self.label, "ProgramArguments": [executable, "-\(Self.argument)", "YES"], "StartCalendarInterval": times,
            "ProcessType": "Background", "LimitLoadToSessionType": "Aqua",
        ]
    }

    /// Writes and loads the agent, or takes it away when it is off or nothing is planned.
    func update(isOn: Bool, tasks: [ScheduledTask]) async throws {
        let domain = "gui/\(getuid())"
        let new = isOn ? try content(tasks).map { try PropertyListSerialization.data(fromPropertyList: $0, format: .xml, options: 0) } : nil
        let old = try? Data(contentsOf: file)
        guard new != old else { return }
        if old != nil {
            _ = try? await LocalCommand.run("/bin/launchctl", ["bootout", "\(domain)/\(Self.label)"], timeout: 10)
            try FileManager.default.removeItem(at: file)
        }
        guard let new else { return }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try new.write(to: file, options: .atomic)
        let result = try await LocalCommand.run("/bin/launchctl", ["bootstrap", domain, file.path], timeout: 10)
        guard result.status == 0 else {
            try? FileManager.default.removeItem(at: file)
            throw ConnectionFailure("macOS did not take it. \(result.errors)")
        }
    }
}

/// Messages of macOS about work that ended while the app was not in front.
@MainActor
final class Notices: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notices()
    /// A message was clicked: the run it is about.
    var onOpen: (UUID) -> Void = { _ in }
    /// What was said, for the debug driver; the newest last.
    private(set) var said: [String] = []

    func post(_ title: String, _ text: String, run: UUID? = nil) {
        said.append("\(title): \(text)")
        #if DEBUG
        // Nothing of a hidden test shows on the screen, also not macOS's question about notifications.
        if DebugDriver.keepsWindowsHidden { return }
        #endif
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let id = run?.uuidString ?? ""
        Task {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = text
            content.userInfo = ["run": id]
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let run = (response.notification.request.content.userInfo["run"] as? String).flatMap(UUID.init)
        await MainActor.run { if let run { onOpen(run) } }
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner] }
}
