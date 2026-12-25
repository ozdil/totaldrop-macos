// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import TotalDropMac

private final class MockLaunchAtLoginController: MacLaunchAtLoginControlling, @unchecked Sendable {
    private let lock = NSLock()
    var currentStatus: MacLaunchAtLoginStatus
    var nextError: Error?
    var calls: [Bool] = []
    var openSettingsCalls: Int = 0
    var statusAfterEnable: MacLaunchAtLoginStatus = .enabled

    init(initialStatus: MacLaunchAtLoginStatus = .disabled) {
        self.currentStatus = initialStatus
    }

    func status() -> MacLaunchAtLoginStatus {
        lock.lock()
        defer { lock.unlock() }
        return currentStatus
    }

    func setEnabled(_ enabled: Bool) throws {
        lock.lock()
        defer { lock.unlock() }
        calls.append(enabled)
        if let err = nextError {
            throw err
        }
        currentStatus = enabled ? statusAfterEnable : .disabled
    }

    func openSystemSettingsLoginItems() {
        lock.lock()
        defer { lock.unlock() }
        openSettingsCalls += 1
    }
}

private enum TestLoginItemError: Error {
    case registrationDenied
}

struct LaunchAtLoginTests {
    @Test("MacAppModel toggles Launch at Login, handles requiresApproval/notFound, and recovers cleanly on error")
    @MainActor
    func launchAtLoginStateTransitionsAndErrors() {
        let suite = "app.totaldrop.mac.tests.\(UUID().uuidString)"
        let store = MacSettingsStore(suiteName: suite)
        store.resetAll()
        defer { store.resetAll() }

        let controller = MockLaunchAtLoginController(initialStatus: .disabled)
        let model = MacAppModel(
            bridge: MockSessionBridge(),
            settingsStore: store,
            preferredLanguages: ["en-US"],
            numericLocale: "en_US",
            launchAtLoginController: controller
        )

        #expect(model.launchAtLoginStatus == .disabled)
        #expect(!model.launchAtLoginStatus.isRegistered)
        #expect(model.launchAtLoginErrorMessage == nil)

        // Enabling failure from .disabled leaves status disabled and surfaces localized errorOther.
        controller.nextError = TestLoginItemError.registrationDenied
        #expect(!model.setLaunchAtLogin(true))
        #expect(model.launchAtLoginStatus == .disabled)
        #expect(model.launchAtLoginErrorMessage == model.t("errorOther", fallback: "Something went wrong."))
        #expect(controller.calls == [true])

        // Enable returning requiresApproval clears error, stays registered, and opens System Settings on demand.
        controller.nextError = nil
        controller.statusAfterEnable = .requiresApproval
        #expect(model.setLaunchAtLogin(true))
        #expect(model.launchAtLoginStatus == .requiresApproval)
        #expect(model.launchAtLoginStatus.isRegistered)
        #expect(model.launchAtLoginErrorMessage == nil)
        #expect(controller.calls == [true, true])

        model.openLaunchAtLoginSettings()
        #expect(controller.openSettingsCalls == 1)

        // Unregister failure from .requiresApproval keeps status and surfaces errorOther.
        controller.nextError = TestLoginItemError.registrationDenied
        #expect(!model.setLaunchAtLogin(false))
        #expect(model.launchAtLoginStatus == .requiresApproval)
        #expect(model.launchAtLoginErrorMessage == model.t("errorOther", fallback: "Something went wrong."))
        #expect(controller.calls == [true, true, false])

        // External System Settings approval clears stale error on refresh.
        controller.nextError = nil
        controller.currentStatus = .enabled
        model.refreshLaunchAtLoginStatus()
        #expect(model.launchAtLoginStatus == .enabled)
        #expect(model.launchAtLoginStatus.isRegistered)
        #expect(model.launchAtLoginErrorMessage == nil)

        // Unregister succeeds cleanly.
        #expect(model.setLaunchAtLogin(false))
        #expect(model.launchAtLoginStatus == .disabled)
        #expect(!model.launchAtLoginStatus.isRegistered)
        #expect(model.launchAtLoginErrorMessage == nil)
        #expect(controller.calls == [true, true, false, false])

        // External transition to .disabled reflected via refreshLaunchAtLoginStatus().
        controller.currentStatus = .enabled
        model.refreshLaunchAtLoginStatus()
        #expect(model.launchAtLoginStatus == .enabled)
        controller.currentStatus = .disabled
        model.refreshLaunchAtLoginStatus()
        #expect(model.launchAtLoginStatus == .disabled)

        // Switching language while an error is visible refreshes error text to the new locale.
        controller.nextError = TestLoginItemError.registrationDenied
        #expect(!model.setLaunchAtLogin(true))
        model.setLanguageOverride("tr")
        #expect(model.launchAtLoginErrorMessage == model.t("errorOther", fallback: "Something went wrong."))
    }

    @Test("MacAppModel treats .notFound as unregistered and allows transitioning to .enabled")
    @MainActor
    func launchAtLoginNotFoundState() {
        let suite = "app.totaldrop.mac.tests.\(UUID().uuidString)"
        let store = MacSettingsStore(suiteName: suite)
        store.resetAll()
        defer { store.resetAll() }

        let controller = MockLaunchAtLoginController(initialStatus: .notFound)
        controller.nextError = TestLoginItemError.registrationDenied
        let model = MacAppModel(
            bridge: MockSessionBridge(),
            settingsStore: store,
            preferredLanguages: ["en-US"],
            numericLocale: "en_US",
            launchAtLoginController: controller
        )

        #expect(model.launchAtLoginStatus == .notFound)
        #expect(!model.launchAtLoginStatus.isRegistered)
        #expect(!model.setLaunchAtLogin(true))
        #expect(model.launchAtLoginStatus == .notFound)
        #expect(model.launchAtLoginErrorMessage == model.t("errorOther", fallback: "Something went wrong."))

        // Freshly installed / unregistered apps can return .notFound before register() succeeds.
        controller.nextError = nil
        controller.statusAfterEnable = .enabled
        #expect(model.setLaunchAtLogin(true))
        #expect(model.launchAtLoginStatus == .enabled)
        #expect(model.launchAtLoginStatus.isRegistered)
        #expect(model.launchAtLoginErrorMessage == nil)
    }

    @Test("All 8 new macOS-specific l10n keys load non-empty localized text across key and RTL locales")
    func newMacOSLocalizationKeysPresentInRustBundle() {
        let bridge = LiveRustMacBridge()
        let requiredKeys = [
            "quitTotalDrop",
            "chooseFolder",
            "settingsRelayServer",
            "settingsStunServer",
            "launchAtLogin",
            "launchAtLoginHint",
            "launchAtLoginNeedsApproval",
            "openLoginItemsSettings",
        ]
        let rtlLocales: Set<String> = ["ar-SA", "fa-IR", "he-IL", "ur-PK"]
        let checkedLocales = ["en-US", "tr-TR", "ar-SA", "fa-IR", "he-IL", "ur-PK", "pt-BR", "pt-PT", "ru-RU", "uk-UA", "zh-Hant-TW"]
        for lang in checkedLocales {
            let bundle = bridge.loadUIBundle(preferredLanguages: [lang], numericLocale: nil)
            for key in requiredKeys {
                let value = bundle.strings[key] ?? ""
                #expect(!value.isEmpty, "Missing key '\(key)' for locale '\(lang)'")
            }
            if lang == "tr-TR" {
                #expect(bundle.strings["quitTotalDrop"] == "TotalDrop'tan çık")
                #expect(bundle.strings["chooseFolder"] == "Klasör seç")
                #expect(bundle.strings["settingsRelayServer"] == "Aktarma sunucusu")
                #expect(bundle.strings["settingsStunServer"] == "STUN sunucusu")
                #expect(bundle.strings["launchAtLogin"] == "Oturum açıldığında başlat")
                #expect(bundle.strings["launchAtLoginHint"] == "Oturum açtığınızda TotalDrop'u otomatik olarak açın.")
            }
            if lang == "he-IL" {
                #expect(bundle.strings["quitTotalDrop"] == "יציאה מ־TotalDrop")
            }
            if lang == "pt-BR" {
                #expect(bundle.strings["launchAtLogin"] == "Abrir ao entrar")
            }
            if lang == "ru-RU" || lang == "uk-UA" {
                #expect(bundle.strings["settingsRelayServer"] == "Ретранслятор")
            }
            if rtlLocales.contains(lang) {
                #expect(bundle.isRtl, "Expected RTL for locale '\(lang)'")
            }
        }
    }
}
