import Foundation
import Testing
@testable import TableGlassKit

@MainActor
@Suite("Safe mode")
struct SafeModeTests {
    @Test("Which statements only read")
    func readOnly() {
        #expect(SafeGate.isReadOnly("select 1"))
        #expect(SafeGate.isReadOnly("  \n SELECT * FROM t"))
        #expect(SafeGate.isReadOnly("-- note\n/* more */ explain select 1"))
        #expect(SafeGate.isReadOnly("# mysql note\nSHOW TABLES"))
        #expect(SafeGate.isReadOnly("(select 1) union (select 2)"))
        #expect(!SafeGate.isReadOnly("update t set a = 1"))
        #expect(!SafeGate.isReadOnly("selection"))
        #expect(!SafeGate.isReadOnly("with x as (delete from t returning 1) select * from x"))
        #expect(!SafeGate.isReadOnly("/* never closed select 1"))
        #expect(!SafeGate.isReadOnly(""))
    }

    @Test("Which level asks for what, and which change lowers the protection")
    func levels() {
        let read = ["select 1"], write = ["select 1", "delete from t"]
        #expect(!SafeGate.asks(.silent, for: write))
        #expect(SafeGate.asks(.alert1, for: read))
        #expect(!SafeGate.asks(.alert2, for: read))
        #expect(SafeGate.asks(.alert2, for: write))
        #expect(SafeGate.asks(.safe1, for: read))
        #expect(!SafeGate.asks(.safe2, for: read))
        #expect(SafeGate.asks(.safe2, for: write))
        #expect(SafeGate.lowers(from: .safe1, to: .safe2))
        #expect(SafeGate.lowers(from: .safe2, to: .silent))
        #expect(!SafeGate.lowers(from: .safe2, to: .safe1))
        #expect(!SafeGate.lowers(from: .silent, to: .alert1))
    }

    private func model(_ mode: SafeMode, password: String? = "secret") -> WorkspaceModel {
        var connection = SavedConnection(driver: .postgres)
        connection.safeMode = mode
        let model = WorkspaceModel(connection: connection)
        model.passwordReader = { password }
        return model
    }

    /// Starts the question and gives the model a moment to put it on screen.
    private func asking(_ model: WorkspaceModel, _ statements: [String]) async -> Task<Bool, Never> {
        let task = Task { await model.confirmSending(statements) }
        for _ in 0..<50 where model.safePrompt == nil { await Task.yield() }
        return task
    }

    @Test("Silent sends at once; Alert asks and takes Send or Cancel")
    func alert() async {
        #expect(await model(.silent).confirmSending(["delete from t"]))
        let alert = model(.alert1)
        var task = await asking(alert, ["select 1"])
        #expect(alert.safePrompt == SafePrompt(purpose: .send, statements: ["select 1"], needsPassword: false))
        alert.answerSafePrompt(send: false)
        #expect(await task.value == false)
        #expect(alert.safePrompt == nil)
        task = await asking(alert, ["select 1"])
        alert.answerSafePrompt(send: true)
        #expect(await task.value)
        // A read goes through on Alert Mode 2 without a question.
        #expect(await model(.alert2).confirmSending(["select 1"]))
    }

    @Test("Safe Mode wants the stored password; a wrong one keeps the question up")
    func password() async {
        let safe = model(.safe1)
        let task = await asking(safe, ["update t set a = 1"])
        #expect(safe.safePrompt?.needsPassword == true)
        safe.answerSafePrompt(send: true)
        #expect(safe.safeProblem == "Type the password of this connection.")
        safe.safePassword = "guess"
        safe.answerSafePrompt(send: true)
        #expect(safe.safeProblem == "That is not the password of this connection.")
        #expect(safe.safePrompt != nil)
        safe.safePassword = "secret"
        safe.answerSafePrompt(send: true)
        #expect(await task.value)
        #expect(safe.safePassword.isEmpty)
        // A connection with no stored password is asked without one.
        let plain = model(.safe1, password: nil)
        let second = await asking(plain, ["update t set a = 1"])
        #expect(plain.safePrompt?.needsPassword == false)
        plain.answerSafePrompt(send: true)
        #expect(await second.value)
    }

    @Test("Lowering the level from a safe mode wants the password; raising it does not")
    func changingLevel() async {
        let safe = model(.safe2)
        await safe.requestSafeMode(.safe1)
        #expect(safe.connection.safeMode == .safe1)
        var task = Task { await safe.requestSafeMode(.silent) }
        for _ in 0..<50 where safe.safePrompt == nil { await Task.yield() }
        #expect(safe.safePrompt?.purpose == .changeLevel(.silent))
        safe.answerSafePrompt(send: false)
        await task.value
        #expect(safe.connection.safeMode == .safe1)
        task = Task { await safe.requestSafeMode(.silent) }
        for _ in 0..<50 where safe.safePrompt == nil { await Task.yield() }
        safe.safePassword = "secret"
        safe.answerSafePrompt(send: true)
        await task.value
        #expect(safe.connection.safeMode == .silent)
        // From an alert mode no password is asked.
        let alert = model(.alert1)
        await alert.requestSafeMode(.silent)
        #expect(alert.connection.safeMode == .silent)
    }

    @Test("A second question while one is up is answered no")
    func oneAtATime() async {
        let alert = model(.alert1)
        let first = await asking(alert, ["select 1"])
        #expect(await alert.confirmSending(["select 2"]) == false)
        alert.answerSafePrompt(send: true)
        #expect(await first.value)
    }
}
