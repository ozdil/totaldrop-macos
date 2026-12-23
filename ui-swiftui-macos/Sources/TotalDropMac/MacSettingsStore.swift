// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Persisted user preferences for TotalDrop on macOS (`UserDefaults`).
public struct MacSettingsSnapshot: Equatable, Sendable {
    public static let defaultRendezvousServer = "wss://rendezvous.totaldrop.app"
    public static let defaultRelayServer = "wss://relay.totaldrop.app/v0/relay"
    public static let defaultStunServer = "stun.cloudflare.com:3478"

    public var rendezvousServer: String
    public var relayServer: String
    public var stunServer: String
    public var privacyMode: Bool
    public var strongerCode: Bool
    public var destinationFolderPath: String
    /// Optional BCP-47 tag from the 35-language catalog (`nil` follows macOS system language).
    public var preferredLanguageOverride: String?

    public init(
        rendezvousServer: String = MacSettingsSnapshot.defaultRendezvousServer,
        relayServer: String = MacSettingsSnapshot.defaultRelayServer,
        stunServer: String = MacSettingsSnapshot.defaultStunServer,
        privacyMode: Bool = false,
        strongerCode: Bool = false,
        destinationFolderPath: String = MacSettingsStore.defaultDestinationFolder().path,
        preferredLanguageOverride: String? = nil
    ) {
        self.rendezvousServer = rendezvousServer
        self.relayServer = relayServer
        self.stunServer = stunServer
        self.privacyMode = privacyMode
        self.strongerCode = strongerCode
        self.destinationFolderPath = destinationFolderPath
        self.preferredLanguageOverride = preferredLanguageOverride
    }
}

/// Thread-safe `UserDefaults` persistence store for macOS TotalDrop settings.
///
/// Supports an optional `suiteName` so unit tests run completely isolated from
/// the user's real macOS preferences domain.
public final class MacSettingsStore: @unchecked Sendable {
    private enum Key {
        static let rendezvousServer = "totaldrop.settings.rendezvousServer"
        static let relayServer = "totaldrop.settings.relayServer"
        static let stunServer = "totaldrop.settings.stunServer"
        static let privacyMode = "totaldrop.settings.privacyMode"
        static let strongerCode = "totaldrop.settings.strongerCode"
        static let destinationFolderPath = "totaldrop.settings.destinationFolderPath"
        static let preferredLanguageOverride = "totaldrop.settings.preferredLanguageOverride"
    }

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(suiteName: String? = nil) {
        if let suiteName, let suite = UserDefaults(suiteName: suiteName) {
            self.defaults = suite
        } else {
            self.defaults = .standard
        }
    }

    /// Canonical default receive directory (`~/Downloads/TotalDrop`).
    public static func defaultDestinationFolder() -> URL {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        return downloads.appendingPathComponent("TotalDrop", isDirectory: true)
    }

    /// Loads the persisted snapshot, falling back to safe defaults for missing keys.
    public func load() -> MacSettingsSnapshot {
        lock.withLock {
            let defaultDest = Self.defaultDestinationFolder().path
            let rendezvous = nonEmptyString(forKey: Key.rendezvousServer)
                ?? MacSettingsSnapshot.defaultRendezvousServer
            let relay = defaults.string(forKey: Key.relayServer)
                ?? MacSettingsSnapshot.defaultRelayServer
            let stun = defaults.string(forKey: Key.stunServer)
                ?? MacSettingsSnapshot.defaultStunServer
            let privacyMode = defaults.bool(forKey: Key.privacyMode)
            let strongerCode = defaults.bool(forKey: Key.strongerCode)
            let rawDest = defaults.string(forKey: Key.destinationFolderPath)
            let destPath: String
            if let rawDest, !rawDest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                destPath = rawDest
            } else {
                destPath = defaultDest
            }
            let langOverride = nonEmptyString(forKey: Key.preferredLanguageOverride)

            return MacSettingsSnapshot(
                rendezvousServer: rendezvous,
                relayServer: relay,
                stunServer: stun,
                privacyMode: privacyMode,
                strongerCode: strongerCode,
                destinationFolderPath: destPath,
                preferredLanguageOverride: langOverride
            )
        }
    }

    /// Persists the full settings snapshot atomically into `UserDefaults`.
    public func save(_ snapshot: MacSettingsSnapshot) {
        lock.withLock {
            defaults.set(snapshot.rendezvousServer, forKey: Key.rendezvousServer)
            defaults.set(snapshot.relayServer, forKey: Key.relayServer)
            defaults.set(snapshot.stunServer, forKey: Key.stunServer)
            defaults.set(snapshot.privacyMode, forKey: Key.privacyMode)
            defaults.set(snapshot.strongerCode, forKey: Key.strongerCode)
            defaults.set(snapshot.destinationFolderPath, forKey: Key.destinationFolderPath)
            if let lang = snapshot.preferredLanguageOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
               !lang.isEmpty
            {
                defaults.set(lang, forKey: Key.preferredLanguageOverride)
            } else {
                defaults.removeObject(forKey: Key.preferredLanguageOverride)
            }
        }
    }

    /// Clears all persisted TotalDrop settings keys (useful for tests and reset).
    public func resetAll() {
        lock.withLock {
            defaults.removeObject(forKey: Key.rendezvousServer)
            defaults.removeObject(forKey: Key.relayServer)
            defaults.removeObject(forKey: Key.stunServer)
            defaults.removeObject(forKey: Key.privacyMode)
            defaults.removeObject(forKey: Key.strongerCode)
            defaults.removeObject(forKey: Key.destinationFolderPath)
            defaults.removeObject(forKey: Key.preferredLanguageOverride)
        }
    }

    private func nonEmptyString(forKey key: String) -> String? {
        guard let raw = defaults.string(forKey: key) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
