import AppKit
import SwiftUI

/// What the passcode window shows while the app is locked.
struct PasscodeView: View {
    @Bindable var lock: PasscodeLock
    @Bindable var reset: PasscodeReset
    let cancel: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: reset.isAsking ? "exclamationmark.triangle" : "lock.fill")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(reset.isAsking ? AnyShapeStyle(.red) : AnyShapeStyle(.tint))
                .frame(height: 42)
            if reset.isAsking { question } else { form }
        }
        .padding(24)
        .frame(width: 380)
    }

    private var form: some View {
        VStack(spacing: 14) {
            Text("TableGlass is locked")
                .font(.headline)
                .uiID("passcode.title")
            SecureField("Passcode", text: $lock.typed)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { unlock() }
                .onAppear { focused = true }
                .uiID("passcode.field")
            if let problem = lock.problem {
                problemText(problem, id: "passcode.problem")
            }
            HStack {
                Button("Reset…") { reset.ask() }
                    .help("Forgot the passcode: remove it together with all saved connections")
                    .uiID("passcode.reset")
                if lock.offersTouchID {
                    Button { Task { await lock.unlockWithTouchID() } } label: { Image(systemName: "touchid") }
                        .help("Unlock with Touch ID")
                        .accessibilityLabel("Unlock with Touch ID")
                        .uiID("passcode.touchID")
                }
                Spacer()
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .help("Close this window. TableGlass stays locked")
                    .uiID("passcode.cancel")
                Button("Unlock") { unlock() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(lock.isChecking)
                    .uiID("passcode.unlock")
            }
        }
    }

    private var question: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(reset.title)
                .font(.headline)
                .uiID("passcode.resetTitle", text: reset.title)
            if !reset.names.isEmpty {
                Text(reset.names)
                    .font(.callout)
                    .lineLimit(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .uiID("passcode.resetNames", text: reset.names)
            }
            Text("Their passwords in the Keychain are removed too, open workspaces are closed and changes in them are lost. This cannot be undone. The databases themselves are not touched.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let problem = reset.problem { problemText(problem, id: "passcode.resetProblem") }
            HStack {
                Spacer()
                Button("Cancel") { reset.isAsking = false }
                    .keyboardShortcut(.cancelAction)
                    .uiID("passcode.resetCancel")
                Button("Remove and Reset", role: .destructive) { reset.confirm() }
                    .uiID("passcode.resetConfirm")
            }
        }
    }

    private func unlock() {
        Task {
            await lock.unlock()
            focused = true
        }
    }
}

@MainActor
private func problemText(_ text: String, id: String) -> some View {
    Label(text, systemImage: "exclamationmark.triangle.fill")
        .font(.callout)
        .foregroundStyle(.red)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .uiID(id, text: text)
}

/// "Reset…" in the passcode window: the question, then the removal of every connection.
@MainActor
@Observable
final class PasscodeReset {
    var isAsking = false
    private(set) var title = ""
    private(set) var names = ""
    private(set) var problem: String?

    /// The saved connections, by name, when the question is asked.
    @ObservationIgnored var connections: () -> [String] = { [] }
    @ObservationIgnored var run: () throws -> Void = {}

    func ask() {
        let all = connections()
        title = all.isEmpty ? "Reset the passcode?" : "Reset the passcode and remove \(all.count == 1 ? "1 saved connection" : "all \(all.count) saved connections")?"
        names = Self.list(all)
        problem = nil
        isAsking = true
    }

    static func list(_ all: [String]) -> String {
        let more = all.count - 6
        return all.prefix(6).map { "• " + $0 }.joined(separator: "\n") + (more > 0 ? "\n• and \(more) more" : "")
    }

    func confirm() {
        do {
            try run()
            isAsking = false
        } catch {
            problem = "Not everything could be removed. \(error.localizedDescription)"
        }
    }
}

/// The sheet of Settings > Security: a new passcode, another one, or none.
struct PasscodeSetupView: View {
    enum Purpose: String, Identifiable {
        case new, change, turnOff
        var id: String { rawValue }
    }

    @MainActor
    @Observable
    final class Model {
        let purpose: Purpose
        let lock: PasscodeLock
        var current = ""
        var new = ""
        var again = ""
        var touchID: Bool
        var problem: String?

        init(purpose: Purpose, lock: PasscodeLock) {
            self.purpose = purpose
            self.lock = lock
            touchID = purpose == .new ? lock.finger.isAvailable : lock.touchID
        }

        var title: String {
            switch purpose {
            case .new: "New Passcode"
            case .change: "Change Passcode"
            case .turnOff: "Turn off the passcode?"
            }
        }

        /// `true` when it is done.
        func save() async -> Bool {
            guard !lock.isChecking else { return false }
            problem = purpose == .turnOff
                ? await lock.turnOff(passcode: current)
                : await lock.set(current: purpose == .change ? current : nil, new: new, again: again, touchID: touchID)
            return problem == nil
        }
    }

    @Bindable var model: Model
    let close: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.title)
                .font(.headline)
                .uiID("passcodeSetup.title", text: model.title)
            if model.purpose != .new {
                field("Current Passcode", $model.current, id: "passcodeSetup.current").focused($focused)
            }
            if model.purpose != .turnOff {
                if model.purpose == .new {
                    field("New Passcode", $model.new, id: "passcodeSetup.new").focused($focused)
                } else {
                    field("New Passcode", $model.new, id: "passcodeSetup.new")
                }
                field("Re-enter new Passcode", $model.again, id: "passcodeSetup.again")
                if model.lock.finger.isAvailable {
                    Toggle("Unlock Passcode with Touch ID", isOn: $model.touchID)
                        .uiID("passcodeSetup.touchID", text: model.touchID ? "on" : "off")
                }
                Label(PasscodeLock.warning, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .uiID("passcodeSetup.warning", text: PasscodeLock.warning)
            }
            if let problem = model.problem { problemText(problem, id: "passcodeSetup.problem") }
            HStack {
                Spacer()
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
                    .uiID("passcodeSetup.cancel")
                Button(model.purpose == .turnOff ? "Turn Off" : "OK") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.lock.isChecking)
                    .uiID("passcodeSetup.ok")
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear { focused = true }
    }

    private func field(_ title: String, _ text: Binding<String>, id: String) -> some View {
        SecureField(title, text: text)
            .textFieldStyle(.roundedBorder)
            .onSubmit { save() }
            .uiID(id)
    }

    private func save() {
        Task { if await model.save() { close() } }
    }
}

// MARK: The window, and the rest of the app while it is locked

@MainActor
final class PasscodeWindowController: NSWindowController {
    init(lock: PasscodeLock, reset: PasscodeReset) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 220), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Passcode"
        window.isReleasedWhenClosed = false
        #if DEBUG
        if DebugDriver.keepsWindowsHidden { window.level = DebugDriver.hiddenLevel }
        #endif
        super.init(window: window)
        let host = NSHostingController(rootView: PasscodeView(lock: lock, reset: reset, cancel: { [weak window] in window?.orderOut(nil) }))
        host.sizingOptions = [.preferredContentSize]
        window.contentViewController = host
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("PasscodeWindowController is created in code")
    }
}

/// Hides every window of the app while it is locked, takes its menus away, and brings all of it back.
@MainActor
final class LockCurtain {
    private(set) var isDown = false
    private var hidden: [NSWindow] = []
    private var menu: NSMenu?
    private var observer: NSObjectProtocol?
    let passcodeWindow: PasscodeWindowController

    init(passcodeWindow: PasscodeWindowController) { self.passcodeWindow = passcodeWindow }

    func drop() {
        guard !isDown else { return }
        isDown = true
        // A file panel would hold on to the keyboard and the mouse.
        (NSApp.modalWindow as? NSSavePanel)?.cancel(nil)
        menu = NSApp.mainMenu
        NSApp.mainMenu = MainMenu.whileLocked()
        hideOthers()
        // Something still at work may open a window later: that one waits too.
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didUpdateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.hideOthers() }
        }
        showPasscode()
    }

    func showPasscode() {
        if NSApp.isActive { passcodeWindow.window?.makeKeyAndOrderFront(nil) } else { passcodeWindow.window?.orderFront(nil) }
    }

    /// A window that would come to the front now: it does when the app is unlocked.
    func keep(_ window: NSWindow?) {
        guard let window, window !== passcodeWindow.window else { return }
        hidden.removeAll { $0 === window }
        hidden.insert(window, at: 0)
    }

    private func hideOthers() {
        // Front to back; a sheet or popover goes and comes back with the window it is on.
        for window in NSApp.orderedWindows where window !== passcodeWindow.window && window.isVisible && window.parent == nil && window.sheetParent == nil {
            if !hidden.contains(where: { $0 === window }) { hidden.append(window) }
            window.orderOut(nil)
        }
        for window in NSApp.windows where window !== passcodeWindow.window && window.isVisible && (window.parent != nil || window.sheetParent != nil) {
            window.orderOut(nil)
        }
    }

    func lift() {
        guard isDown else { return }
        isDown = false
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        NSApp.mainMenu = menu
        menu = nil
        passcodeWindow.window?.orderOut(nil)
        let back = hidden
        hidden = []
        for window in back.reversed() {
            window.orderFront(nil)
            // A sheet that did not come along with its window.
            if let sheet = window.attachedSheet, !sheet.isVisible { sheet.orderFront(nil) }
        }
        if NSApp.isActive { back.first?.makeKey() }
    }

    var hasWindows: Bool { !hidden.isEmpty }
}
