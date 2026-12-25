import Foundation
import Testing
@testable import TableGlassKit

@MainActor
@Suite("Passcode")
struct PasscodeTests {
    final class Clock { var now = Date(timeIntervalSince1970: 1_000_000) }

    let clock = Clock()
    let vault = PlainPasscodeVault()

    func lock(finger: String? = nil) -> PasscodeLock {
        PasscodeLock(vault: vault, finger: FixedFingerprint(finger), rounds: 10, now: { [clock] in clock.now })
    }

    @Test("Without a passcode the app starts open, and is never locked")
    func none() {
        let lock = lock()
        lock.start()
        #expect(!lock.isEnabled && !lock.isLocked)
        lock.wentAway()
        clock.now += 100_000
        lock.cameBack()
        #expect(!lock.isLocked)
    }

    @Test("A new passcode is typed twice, has 4 characters or more, and is not kept as typed")
    func new() async throws {
        let lock = lock()
        lock.start()
        #expect(await lock.set(current: nil, new: "abc", again: "abc", touchID: false) == "Use at least 4 characters.")
        #expect(await lock.set(current: nil, new: "abcd", again: "abce", touchID: false) == "The two passcodes are not the same.")
        #expect(!lock.isEnabled)
        #expect(await lock.set(current: nil, new: "gehéim", again: "gehéim", touchID: false) == nil)
        #expect(lock.isEnabled && !lock.isLocked)
        let kept = String(decoding: try JSONEncoder().encode(vault.load()), as: UTF8.self)
        #expect(!kept.contains("geh"))
        // The next start of the app is locked. The accent typed in two parts is the same passcode.
        let next = self.lock()
        next.start()
        #expect(next.isLocked)
        next.typed = "gehe\u{301}im"
        await next.unlock()
        #expect(!next.isLocked)
    }

    @Test("Two records of one passcode differ")
    func salt() {
        let one = PasscodeRecord(passcode: "same", touchID: false, autoLock: .hour, rounds: 10)
        let two = PasscodeRecord(passcode: "same", touchID: false, autoLock: .hour, rounds: 10)
        #expect(one.hash != two.hash)
        #expect(one.matches("same") && two.matches("same") && !one.matches("Same"))
    }

    @Test("A wrong passcode is reported; after five the next try waits, even with the right one")
    func wrong() async {
        let lock = lock()
        _ = await lock.set(current: nil, new: "right", again: "right", touchID: false)
        lock.lock()
        await lock.unlock()
        #expect(lock.problem == "Type the passcode.")
        for number in 1...5 {
            lock.typed = "wrong"
            await lock.unlock()
            #expect(lock.isLocked && lock.typed.isEmpty)
            #expect(lock.problem?.hasPrefix("That is not the passcode.") == true)
            #expect(lock.problem?.contains("wait 30 seconds") == (number == 5))
        }
        lock.typed = "right"
        await lock.unlock()
        #expect(lock.isLocked)
        #expect(lock.problem == "Too many wrong tries. Try again in 30 seconds.")
        clock.now += 31
        lock.typed = "right"
        await lock.unlock()
        #expect(!lock.isLocked)
    }

    @Test("Locks after the chosen time away, not before", arguments: PasscodeLock.AutoLock.allCases)
    func away(choice: PasscodeLock.AutoLock) async {
        let lock = lock()
        _ = await lock.set(current: nil, new: "1234", again: "1234", touchID: false)
        #expect(lock.choose(autoLock: choice) == nil)
        lock.wentAway()
        clock.now += choice.seconds - 1
        // Going away twice (the screen went dark as well) does not start the time again.
        lock.wentAway()
        lock.checkAway()
        #expect(!lock.isLocked)
        lock.cameBack()
        clock.now += 10
        lock.checkAway()
        #expect(!lock.isLocked)
        lock.wentAway()
        clock.now += choice.seconds
        lock.cameBack()
        #expect(lock.isLocked)
    }

    @Test("Changing and turning off want the current passcode; the choices stay")
    func change() async {
        let lock = lock(finger: "yes")
        _ = await lock.set(current: nil, new: "first", again: "first", touchID: true)
        _ = lock.choose(autoLock: .fiveHours)
        #expect(await lock.set(current: "nope", new: "second", again: "second", touchID: true) == "That is not the passcode.")
        #expect(await lock.set(current: "first", new: "second", again: "second", touchID: true) == nil)
        #expect(lock.autoLock == .fiveHours && lock.touchID)
        #expect(await lock.turnOff(passcode: "first") == "That is not the passcode.")
        #expect(lock.isEnabled)
        #expect(await lock.turnOff(passcode: "second") == nil)
        #expect(!lock.isEnabled)
        #expect(try! vault.load() == nil)
    }

    @Test("A finger unlocks only when that is on and the finger is right")
    func finger() async {
        let yes = lock(finger: "yes")
        _ = await yes.set(current: nil, new: "1234", again: "1234", touchID: false)
        yes.lock()
        await yes.unlockWithTouchID()
        #expect(yes.isLocked)
        #expect(yes.choose(touchID: true) == nil)
        await yes.unlockWithTouchID()
        #expect(!yes.isLocked)
        let no = lock(finger: "no")
        no.start()
        await no.unlockWithTouchID()
        #expect(no.isLocked)
        // A Mac whose sensor is gone offers the passcode alone.
        let none = lock()
        none.start()
        #expect(!none.offersTouchID)
    }

    @Test("A Keychain that cannot be read keeps the app locked")
    func unreadable() async {
        let first = lock()
        _ = await first.set(current: nil, new: "1234", again: "1234", touchID: false)
        vault.failure = KeychainError(status: -128)
        let lock = lock()
        lock.start()
        #expect(lock.isLocked)
        lock.typed = "1234"
        await lock.unlock()
        #expect(lock.isLocked)
        #expect(lock.problem?.hasPrefix("The passcode could not be read.") == true)
    }

    @Test("The reset names what goes, and a failure keeps the question")
    func reset() {
        let reset = PasscodeReset()
        reset.connections = { (1...8).map { "Shop \($0)" } }
        reset.ask()
        #expect(reset.title == "Reset the passcode and remove all 8 saved connections?")
        #expect(reset.names.hasSuffix("• Shop 6\n• and 2 more"))
        reset.run = { throw KeychainError(status: -128) }
        reset.confirm()
        #expect(reset.isAsking && reset.problem != nil)
        reset.run = {}
        reset.confirm()
        #expect(!reset.isAsking)
    }

    @Test("In a safe mode a finger stands in for the password, only when the setting is on", arguments: [(true, "yes", true), (true, "no", false), (false, "yes", false)])
    func safeMode(on: Bool, answer: String, sends: Bool) async {
        var connection = SavedConnection(driver: .postgres)
        connection.safeMode = .safe1
        let model = WorkspaceModel(connection: connection, connector: nil)
        let suite = "passcode.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: testSuite(suite)) }
        let settings = AppSettings(defaults: UserDefaults(suiteName: testSuite(suite))!)
        settings.safeModeTouchID = on
        model.settings = settings
        model.passwordReader = { "secret" }
        model.finger = FixedFingerprint(answer)
        let sent = Task { await model.confirmSending(["DELETE FROM t WHERE id = 1"]) }
        for _ in 0..<50 where model.safePrompt == nil { await Task.yield() }
        await model.answerSafePromptWithTouchID()
        #expect((model.safePrompt == nil) == sends)
        model.answerSafePrompt(send: false)
        #expect(await sent.value == sends)
    }
}
