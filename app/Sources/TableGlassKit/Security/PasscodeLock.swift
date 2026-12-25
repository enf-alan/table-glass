import CommonCrypto
import Foundation
import LocalAuthentication
import Observation
import Security

/// The passcode as it is kept: never the passcode itself, only what is needed to check one, and the choices that belong to it.
struct PasscodeRecord: Codable, Equatable, Sendable {
    var salt: Data
    var hash: Data
    var rounds: Int
    var touchID: Bool
    var autoLock: PasscodeLock.AutoLock

    static let standardRounds = 310_000

    init(passcode: String, touchID: Bool, autoLock: PasscodeLock.AutoLock, rounds: Int = standardRounds) {
        var salt = Data(count: 16)
        let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        precondition(status == errSecSuccess, "The system gave no random numbers")
        self.salt = salt
        self.rounds = rounds
        self.touchID = touchID
        self.autoLock = autoLock
        hash = Self.derive(passcode, salt: salt, rounds: rounds)
    }

    func matches(_ passcode: String) -> Bool {
        let other = Self.derive(passcode, salt: salt, rounds: rounds)
        // Every byte is compared, so that the time taken says nothing.
        return other.count == hash.count && zip(other, hash).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// PBKDF2 with SHA-256. The same letters typed on another keyboard give the same bytes.
    private static func derive(_ passcode: String, salt: Data, rounds: Int) -> Data {
        let typed = Array(passcode.precomposedStringWithCanonicalMapping.utf8).map { Int8(bitPattern: $0) }
        var out = Data(count: 32)
        let status = out.withUnsafeMutableBytes { out in
            salt.withUnsafeBytes { salt in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2), typed, typed.count,
                    salt.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(max(1, rounds)),
                    out.bindMemory(to: UInt8.self).baseAddress, 32
                )
            }
        }
        precondition(status == kCCSuccess, "The passcode could not be worked out")
        return out
    }
}

/// Where the passcode's record is kept.
protocol PasscodeVault: AnyObject {
    /// Whether there is a record, without reading it (reading may make macOS ask for permission).
    func exists() throws -> Bool
    func load() throws -> PasscodeRecord?
    /// `nil` removes it.
    func save(_ record: PasscodeRecord?) throws
}

final class KeychainPasscodeVault: PasscodeVault {
    private let query: [String: Any]

    init(service: String = "io.github.enf-alan.tableglass", account: String = "app.passcode") {
        query = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func exists() throws -> Bool {
        var ask = query
        ask[kSecReturnAttributes as String] = true
        let status = SecItemCopyMatching(ask as CFDictionary, nil)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        return true
    }

    func load() throws -> PasscodeRecord? {
        var ask = query
        ask[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(ask as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw KeychainError(status: status) }
        return try JSONDecoder().decode(PasscodeRecord.self, from: data)
    }

    func save(_ record: PasscodeRecord?) throws {
        guard let record else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
            return
        }
        let data = try JSONEncoder().encode(record)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "TableGlass passcode"
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
}

/// Keeps the record in memory, or in a file: for tests and for trying the app without touching the Keychain.
final class PlainPasscodeVault: PasscodeVault {
    private let file: URL?
    private var record: PasscodeRecord?
    /// Thrown by every use, for tests of a Keychain that cannot be read.
    var failure: Error?

    init(file: URL? = nil) {
        self.file = file
        record = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(PasscodeRecord.self, from: $0) }
    }

    func exists() throws -> Bool { record != nil }

    func load() throws -> PasscodeRecord? {
        if let failure { throw failure }
        return record
    }

    func save(_ record: PasscodeRecord?) throws {
        if let failure { throw failure }
        self.record = record
        guard let file else { return }
        if let record {
            try JSONEncoder().encode(record).write(to: file, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

/// Asks for a finger on the Touch ID sensor.
@MainActor
protocol FingerprintReader: AnyObject {
    /// Whether this Mac has a sensor with a finger set up.
    var isAvailable: Bool { get }
    /// `true` when the finger was right; `false` when it was not, or the question was cancelled.
    func ask(_ reason: String) async -> Bool
}

final class TouchID: FingerprintReader {
    /// The one the app uses. While the app is driven from the command line there is none, so that macOS never asks on screen.
    static let shared: FingerprintReader = {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "debug.driver") != nil {
            return FixedFingerprint(UserDefaults.standard.string(forKey: "debug.touchID"))
        }
        #endif
        return TouchID()
    }()

    var isAvailable: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) }

    func ask(_ reason: String) async -> Bool {
        let context = LAContext()
        // Only the finger: the Mac's own password is not the passcode of the app.
        context.localizedFallbackTitle = ""
        return (try? await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)) ?? false
    }
}

/// Always gives the same answer: "yes", "no", or `nil` for a Mac without a sensor.
final class FixedFingerprint: FingerprintReader {
    private let answer: String?
    private(set) var reasons: [String] = []

    init(_ answer: String?) { self.answer = answer }

    var isAvailable: Bool { answer != nil }

    func ask(_ reason: String) async -> Bool {
        reasons.append(reason)
        return answer == "yes"
    }
}

/// The passcode of the app: whether there is one, whether the app is locked now, and what unlocks it.
@MainActor
@Observable
final class PasscodeLock {
    enum AutoLock: String, CaseIterable, Codable, Sendable {
        case minute = "1 minute"
        case fiveMinutes = "5 minutes"
        case hour = "1 hour"
        case fiveHours = "5 hours"

        var seconds: TimeInterval {
            switch self {
            case .minute: 60
            case .fiveMinutes: 300
            case .hour: 3600
            case .fiveHours: 18000
            }
        }
    }

    static let shortest = 4
    /// So many wrong ones, and the next try has to wait.
    static let triesBeforeWait = 5
    static let wait: TimeInterval = 30

    static let warning = "If you forget the passcode it cannot be recovered. It can only be reset, and that removes all saved connections and their passwords."

    @ObservationIgnored private let vault: PasscodeVault
    @ObservationIgnored let finger: FingerprintReader
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let rounds: Int

    private(set) var isEnabled = false
    private(set) var isLocked = false
    private(set) var touchID = false
    private(set) var autoLock = AutoLock.fiveMinutes
    /// Why the last try did not work.
    private(set) var problem: String?
    private(set) var isChecking = false
    /// What is typed in the passcode window.
    var typed = ""

    /// Told when the app is locked (`true`) and unlocked.
    @ObservationIgnored var onLock: ((Bool) -> Void)?

    @ObservationIgnored private var misses = 0
    @ObservationIgnored private var waitsUntil: Date?
    @ObservationIgnored private var awaySince: Date?

    init(vault: PasscodeVault, finger: FingerprintReader = TouchID.shared, rounds: Int = PasscodeRecord.standardRounds, now: @escaping () -> Date = Date.init) {
        self.vault = vault
        self.finger = finger
        self.rounds = rounds
        self.now = now
    }

    var offersTouchID: Bool { touchID && finger.isAvailable }

    // MARK: Locking

    /// At the start of the app: locked when there is a passcode. A Keychain that cannot say so is taken for one that has it.
    func start() {
        isEnabled = (try? vault.exists()) ?? true
        guard isEnabled else { return }
        readChoices()
        lock()
    }

    private func readChoices() {
        guard let record = try? vault.load() else { return }
        touchID = record.touchID
        autoLock = record.autoLock
    }

    func lock() {
        guard isEnabled, !isLocked else { return }
        isLocked = true
        typed = ""
        problem = nil
        awaySince = nil
        onLock?(true)
    }

    private func open() {
        typed = ""
        problem = nil
        misses = 0
        waitsUntil = nil
        awaySince = nil
        guard isLocked else { return }
        isLocked = false
        onLock?(false)
    }

    /// The app went to the background, or the screen went dark.
    func wentAway() {
        guard isEnabled, !isLocked, awaySince == nil else { return }
        awaySince = now()
    }

    /// Locks when the app was away long enough. Also asked while it is away, so that its windows do not stay readable.
    func checkAway() {
        guard let awaySince, now().timeIntervalSince(awaySince) >= awaySeconds else { return }
        lock()
    }

    func cameBack() {
        checkAway()
        awaySince = nil
    }

    var awaySeconds: TimeInterval {
        #if DEBUG
        let short = UserDefaults.standard.double(forKey: "debug.awaySeconds")
        if short > 0 { return short }
        #endif
        return autoLock.seconds
    }

    // MARK: Checking

    /// `nil` when the passcode is right, else what to say.
    private func check(_ passcode: String) async -> String? {
        if let waitsUntil, waitsUntil > now() {
            return "Too many wrong tries. Try again in \(Int(waitsUntil.timeIntervalSince(now()).rounded(.up))) seconds."
        }
        guard !passcode.isEmpty else { return "Type the passcode." }
        let record: PasscodeRecord
        do {
            guard let found = try vault.load() else { return "The passcode is no longer in the Keychain. Reset it to go on." }
            record = found
        } catch {
            return "The passcode could not be read. \(error.localizedDescription)"
        }
        isChecking = true
        // Slow on purpose, so not on the main thread.
        let right = await Task.detached { record.matches(passcode) }.value
        isChecking = false
        if right {
            misses = 0
            (touchID, autoLock) = (record.touchID, record.autoLock)
            return nil
        }
        misses += 1
        guard misses >= Self.triesBeforeWait else { return "That is not the passcode." }
        misses = 0
        waitsUntil = now().addingTimeInterval(Self.wait)
        return "That is not the passcode. After \(Self.triesBeforeWait) wrong tries, wait \(Int(Self.wait)) seconds."
    }

    func unlock() async {
        guard isLocked, !isChecking else { return }
        problem = await check(typed)
        if problem == nil { open() } else { typed = "" }
    }

    func unlockWithTouchID() async {
        guard isLocked, offersTouchID, !isChecking else { return }
        isChecking = true
        let right = await finger.ask("unlock TableGlass")
        isChecking = false
        if right { open() }
    }

    // MARK: Setting it up

    /// What is wrong with a new passcode; `nil` when it can be used.
    static func problem(new: String, again: String) -> String? {
        if new.count < shortest { return "Use at least \(shortest) characters." }
        if new != again { return "The two passcodes are not the same." }
        return nil
    }

    /// Turns the passcode on, or changes it. A change wants the current one.
    func set(current: String?, new: String, again: String, touchID: Bool) async -> String? {
        if isEnabled, let problem = await check(current ?? "") { return problem }
        if let problem = Self.problem(new: new, again: again) { return problem }
        let (autoLock, rounds) = (autoLock, rounds)
        isChecking = true
        let record = await Task.detached { PasscodeRecord(passcode: new, touchID: touchID, autoLock: autoLock, rounds: rounds) }.value
        isChecking = false
        return store(record)
    }

    private func store(_ record: PasscodeRecord?) -> String? {
        do {
            try vault.save(record)
        } catch {
            return error.localizedDescription
        }
        isEnabled = record != nil
        touchID = record?.touchID ?? false
        if let record { autoLock = record.autoLock }
        return nil
    }

    func turnOff(passcode: String) async -> String? {
        if let problem = await check(passcode) { return problem }
        return store(nil)
    }

    /// Changes one of the choices that are kept with the passcode.
    func choose(touchID: Bool? = nil, autoLock: AutoLock? = nil) -> String? {
        do {
            guard var record = try vault.load() else { return "There is no passcode." }
            record.touchID = touchID ?? record.touchID
            record.autoLock = autoLock ?? record.autoLock
            return store(record)
        } catch {
            return error.localizedDescription
        }
    }

    /// After a reset: the connections are gone, so the passcode goes too.
    func forget() throws {
        try vault.save(nil)
        isEnabled = false
        touchID = false
        autoLock = .fiveMinutes
        open()
    }
}
