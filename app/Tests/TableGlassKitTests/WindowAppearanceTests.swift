import Foundation
import Testing
@testable import TableGlassKit

@Suite("Window appearance")
struct WindowAppearanceTests {
    @Test("A new install starts with Kaku's values")
    func standardValues() {
        #expect(WindowAppearance.standard.opacity == 0.6)
        #expect(WindowAppearance.standard.blur == 10)
    }

    @Test("Values outside the ranges move to the nearest allowed value", arguments: [
        (0.0, -5.0, 0.3, 0.0),
        (0.29, 0.0, 0.3, 0.0),
        (2.0, 250.0, 1.0, 100.0),
        (0.75, 42.0, 0.75, 42.0),
    ])
    func clamps(opacity: Double, blur: Double, expectedOpacity: Double, expectedBlur: Double) {
        let appearance = WindowAppearance(opacity: opacity, blur: blur)
        #expect(appearance.opacity == expectedOpacity)
        #expect(appearance.blur == expectedBlur)
    }

    @Test("Values that are not numbers fall back to a solid window with no blur")
    func notANumber() {
        let appearance = WindowAppearance(opacity: .nan, blur: .infinity)
        #expect(appearance.opacity == 1.0)
        #expect(appearance.blur == 0.0)
    }

    @Test("Reduce transparency gives a solid window with no blur")
    func reduceTransparency() {
        let appearance = WindowAppearance(opacity: 0.4, blur: 60)
        #expect(appearance.resolved(reduceTransparency: false) == appearance)
        let solid = appearance.resolved(reduceTransparency: true)
        #expect(solid.isSolid)
        #expect(solid.blur == 0)
    }
}

@Suite("Appearance store")
@MainActor
struct AppearanceStoreTests {
    /// A private, empty settings store, removed again after the test.
    private func withDefaults(_ body: (UserDefaults) -> Void) {
        let name = "tableglass.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: testSuite(name))!
        defer { defaults.removePersistentDomain(forName: testSuite(name)) }
        body(defaults)
    }

    @Test("With nothing saved it starts with the standard values")
    func startsWithStandard() {
        withDefaults { defaults in
            #expect(AppearanceStore(defaults: defaults).appearance == .standard)
        }
    }

    @Test("A change is still there after a restart")
    func remembersChanges() {
        withDefaults { defaults in
            let first = AppearanceStore(defaults: defaults)
            first.appearance = WindowAppearance(opacity: 0.85, blur: 0)
            let second = AppearanceStore(defaults: defaults)
            #expect(second.appearance == WindowAppearance(opacity: 0.85, blur: 0))
        }
    }

    @Test("A broken saved value is repaired when it is read")
    func repairsSavedValues() {
        withDefaults { defaults in
            defaults.set(7.0, forKey: "appearance.window.opacity")
            defaults.set(-3.0, forKey: "appearance.window.blur")
            #expect(AppearanceStore(defaults: defaults).appearance == WindowAppearance(opacity: 1, blur: 0))
        }
    }

    @Test("A value saved as text is read as a number")
    func readsText() {
        withDefaults { defaults in
            defaults.set("0.8", forKey: "appearance.window.opacity")
            defaults.set(" 35 ", forKey: "appearance.window.blur")
            #expect(AppearanceStore(defaults: defaults).appearance == WindowAppearance(opacity: 0.8, blur: 35))
        }
    }

    @Test("Saved text that is not a number is ignored")
    func ignoresBadText() {
        withDefaults { defaults in
            defaults.set("half", forKey: "appearance.window.opacity")
            defaults.set("", forKey: "appearance.window.blur")
            #expect(AppearanceStore(defaults: defaults).appearance == .standard)
        }
    }

    @Test("Reset goes back to the standard values")
    func reset() {
        withDefaults { defaults in
            let store = AppearanceStore(defaults: defaults)
            store.appearance = WindowAppearance(opacity: 1, blur: 80)
            store.resetToStandard()
            #expect(store.appearance == .standard)
            #expect(AppearanceStore(defaults: defaults).appearance == .standard)
        }
    }
}
