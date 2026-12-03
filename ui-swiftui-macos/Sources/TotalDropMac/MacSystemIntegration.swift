// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation
import UserNotifications

/// Atomic `0600` file-based handoff channel between `FinderShareExtension.appex`,
/// macOS Services, and `TotalDropMac` (compatible with Developer ID Hardened Runtime
/// without requiring an App Store provisioning profile, with optional App Group fallback).
public final class MacHandoffStore: @unchecked Sendable {
    public static let appGroupSuiteName = "group.app.totaldrop.mac"
    public static let envelopeKey = "pendingFinderHandoffEnvelope"
    public static let legacyURLsKey = "pendingFinderShareURLs"
    public static let legacySkippedKey = "pendingFinderSkippedCount"

    private let fileURL: URL
    private let appGroupSuite: String?
    private let lock = NSLock()

    public init(
        fileURL: URL = MacHandoffStore.defaultHandoffFileURL(),
        appGroupSuite: String? = MacHandoffStore.appGroupSuiteName
    ) {
        self.fileURL = fileURL
        self.appGroupSuite = appGroupSuite
    }

    /// Canonical per-user handoff file path (`~/Library/Application Support/TotalDrop/handoff.json`).
    public static func defaultHandoffFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("TotalDrop", isDirectory: true)
            .appendingPathComponent("handoff.json", isDirectory: false)
    }

    /// Writes a Rust-encoded handoff envelope atomically with owner-only `0600` permissions.
    @discardableResult
    public func writeEnvelope(_ envelopeJSON: String) -> Bool {
        lock.withLock {
            let fm = FileManager.default
            let dir = fileURL.deletingLastPathComponent()
            do {
                try fm.createDirectory(
                    at: dir,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                let tmpURL = dir.appendingPathComponent(".handoff-\(UUID().uuidString).tmp")
                let data = Data(envelopeJSON.utf8)
                try data.write(to: tmpURL, options: [.atomic])
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmpURL.path)
                if fm.fileExists(atPath: fileURL.path) {
                    try fm.removeItem(at: fileURL)
                }
                try fm.moveItem(at: tmpURL, to: fileURL)
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            } catch {
                return false
            }

            if let suite = appGroupSuite, let defaults = UserDefaults(suiteName: suite) {
                defaults.set(envelopeJSON, forKey: Self.envelopeKey)
            }
            return true
        }
    }

    /// Consumes and deletes the pending handoff envelope atomically (single-use anti-replay).
    public func consumeEnvelope() -> String? {
        lock.withLock {
            let fm = FileManager.default
            var found: String?

            if fm.fileExists(atPath: fileURL.path) {
                if let data = try? Data(contentsOf: fileURL),
                   let text = String(data: data, encoding: .utf8),
                   !text.isEmpty
                {
                    found = text
                }
                try? fm.removeItem(at: fileURL)
            }

            if let suite = appGroupSuite, let defaults = UserDefaults(suiteName: suite) {
                if found == nil, let queued = defaults.string(forKey: Self.envelopeKey), !queued.isEmpty {
                    found = queued
                }
                defaults.removeObject(forKey: Self.envelopeKey)
            }
            return found
        }
    }

    /// Consumes any legacy M1 `pendingFinderShareURLs` entries left in App Group `UserDefaults`.
    public func consumeLegacyURLs() -> [URL] {
        lock.withLock {
            guard let suite = appGroupSuite,
                  let defaults = UserDefaults(suiteName: suite),
                  let rawStrings = defaults.stringArray(forKey: Self.legacyURLsKey),
                  !rawStrings.isEmpty
            else {
                return []
            }
            defaults.removeObject(forKey: Self.legacyURLsKey)
            defaults.removeObject(forKey: Self.legacySkippedKey)
            return rawStrings.compactMap(URL.init(string:))
        }
    }
}

/// Privacy-hardened macOS `UNUserNotificationCenter` notification coordinator.
///
/// Always consults Rust (`totaldrop_mac_plan_notification_json`) before scheduling,
/// suppresses foreground and progress spam, never exposes received plaintext or
/// English technical error details, and skips `UNUserNotificationCenter.current()`
/// when running inside headless `swift test` bundles without an `.app` proxy.
@MainActor
public final class MacNotificationService {
    private let bridge: any MacBridgeProtocol
    private let isAppBundleRuntime: Bool
    private let onPlanEvaluated: (@MainActor (RustNotificationPlan) -> Void)?
    private var authorizationRequested = false

    public init(
        bridge: any MacBridgeProtocol,
        isAppBundleRuntime: Bool = Bundle.main.bundleURL.pathExtension.lowercased() == "app",
        onPlanEvaluated: (@MainActor (RustNotificationPlan) -> Void)? = nil
    ) {
        self.bridge = bridge
        self.isAppBundleRuntime = isAppBundleRuntime
        self.onPlanEvaluated = onPlanEvaluated
    }

    /// Evaluates a transfer event through Rust and schedules a macOS notification if permitted.
    @discardableResult
    public func notifyIfAppropriate(
        eventKind: String,
        isSender: Bool,
        isText: Bool,
        headline: String? = nil,
        summary: String? = nil,
        appIsActive: Bool,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustNotificationPlan? {
        guard let plan = bridge.planNotification(
            eventKind: eventKind,
            isSender: isSender,
            isText: isText,
            headline: headline,
            summary: summary,
            appIsActive: appIsActive,
            preferredLanguages: preferredLanguages,
            numericLocale: numericLocale
        ) else {
            return nil
        }

        onPlanEvaluated?(plan)
        guard plan.shouldDeliver, isAppBundleRuntime else {
            return plan
        }

        let center = UNUserNotificationCenter.current()
        if !authorizationRequested {
            authorizationRequested = true
            center.requestAuthorization(options: [.alert, .sound]) { @Sendable _, _ in }
        }

        let content = UNMutableNotificationContent()
        content.title = plan.title
        content.body = plan.body
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: plan.identifier,
            content: content,
            trigger: nil
        )
        center.add(request, withCompletionHandler: nil)
        return plan
    }
}

/// macOS Services provider (`NSServices` in `Info.plist`) enabling right-click
/// "Send with TotalDrop" in Finder and selected text in any macOS app.
@MainActor
public final class TotalDropServicesProvider: NSObject {
    private weak var model: MacAppModel?

    public init(model: MacAppModel?) {
        self.model = model
        super.init()
    }

    public func attach(model: MacAppModel) {
        self.model = model
    }

    /// Handles Finder / file-selection Services (`public.file-url`).
    @objc
    public func sendFilesFromService(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        _ = userData
        _ = error
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = pboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
              !urls.isEmpty
        else {
            return
        }
        model?.handleExternalFileURLs(urls, verifyOnDisk: true)
        NSApplication.shared.activate()
    }

    /// Handles selected-text Services (`public.utf8-plain-text`).
    @objc
    public func sendTextFromService(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        _ = userData
        _ = error
        guard let rawText = pboard.string(forType: .string), !rawText.isEmpty else {
            return
        }
        model?.handleExternalSharedText(rawText)
        NSApplication.shared.activate()
    }
}

/// Native macOS `NSApplicationDelegate` coordinating Dock drops, Finder Services,
/// handoff consumption, and Rust-enforced graceful quit confirmation.
@MainActor
public final class TotalDropAppDelegate: NSObject, NSApplicationDelegate {
    private var servicesProvider: TotalDropServicesProvider?
    private weak var model: MacAppModel?
    private var pendingLaunchURLs: [URL] = []

    private func ensureServicesProvider() -> TotalDropServicesProvider {
        if let existing = servicesProvider {
            return existing
        }
        let created = TotalDropServicesProvider(model: model)
        servicesProvider = created
        return created
    }

    public func attach(model: MacAppModel) {
        self.model = model
        ensureServicesProvider().attach(model: model)
        if !pendingLaunchURLs.isEmpty {
            let queued = pendingLaunchURLs
            pendingLaunchURLs.removeAll()
            routeOpenedURLs(queued)
        }
        model.ingestPendingFinderShareHandoff()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        _ = notification
        NSApplication.shared.servicesProvider = ensureServicesProvider()
        NSUpdateDynamicServices()
        model?.ingestPendingFinderShareHandoff()
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        _ = application
        guard !urls.isEmpty else { return }
        if model == nil {
            pendingLaunchURLs.append(contentsOf: urls)
            return
        }
        routeOpenedURLs(urls)
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        _ = sender
        guard let model else { return .terminateNow }
        let policy = model.evaluateLifecyclePolicy()
        guard policy.confirmOnQuit else {
            model.stopActiveTransfer()
            return .terminateNow
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = policy.quitTitle ?? model.t("cancelTransferTitle", fallback: "Stop this transfer?")
        alert.informativeText = policy.quitBody
            ?? model.t("cancelTransferBody", fallback: "The other side will be told the transfer stopped.")
        alert.addButton(withTitle: policy.keepGoingLabel ?? model.t("keepGoing", fallback: "Keep going"))
        alert.addButton(withTitle: policy.stopLabel ?? model.t("stop", fallback: "Stop"))

        let response = alert.runModal()
        if response == .alertSecondButtonReturn {
            model.stopActiveTransfer()
            return .terminateNow
        }
        return .terminateCancel
    }

    private func routeOpenedURLs(_ urls: [URL]) {
        guard let model else { return }
        let fileURLs = urls.filter(\.isFileURL)
        let otherURLs = urls.filter { !$0.isFileURL }

        if !fileURLs.isEmpty {
            model.handleExternalFileURLs(fileURLs, verifyOnDisk: true)
            NSApplication.shared.activate()
        }
        for url in otherURLs {
            model.handleIncomingURL(url)
            NSApplication.shared.activate()
        }
    }
}
