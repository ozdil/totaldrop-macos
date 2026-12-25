// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation
import IOKit.pwr_mgt
import Observation
import OSLog
import SwiftUI

/// Primary navigation tabs inside the macOS window.
public enum MacTab: String, CaseIterable, Identifiable, Sendable {
    case send
    case receive

    public var id: String { rawValue }
}

/// Lifecycle phase of an active macOS transfer, projected directly from
/// `totaldrop-macos-ffi` NDJSON session events.
public enum MacTransferPhase: Equatable, Sendable {
    case idle
    case preparing
    case waitingForReceiver(code: String, universalLink: String, shareMessage: String)
    case waitingForAccept(words: [String])
    case connecting(code: String)
    case offerPending(
        files: Int,
        dirs: Int,
        totalBytes: UInt64,
        formattedSize: String,
        isText: Bool,
        headline: String,
        summaryLine: String,
        words: [String],
        topLevelNames: [String],
        moreNamesLine: String?,
        hasHiddenControls: Bool
    )
    case declining
    case transferring(
        doneBytes: UInt64,
        totalBytes: UInt64,
        percent: Int,
        percentText: String,
        fractionText: String,
        menuBarLabel: String,
        words: [String]
    )
    case completed(
        summaryText: String,
        filesFailed: Int,
        savedFolder: URL?,
        receivedText: String?,
        sanitizedText: String?,
        textShortened: Bool,
        textHadHiddenControls: Bool
    )
    case failed(headline: String, cause: String?, technicalDetail: String)

    public var isBusy: Bool {
        switch self {
        case .idle, .completed, .failed:
            return false
        case .preparing, .waitingForReceiver, .waitingForAccept, .connecting, .offerPending, .declining, .transferring:
            return true
        }
    }

    public var beamDropMarkState: BeamDropMarkState {
        switch self {
        case .preparing, .connecting, .transferring:
            return .active
        case .completed(_, let filesFailed, _, _, _, _, _):
            return filesFailed > 0 ? .resting : .completed
        case .idle, .waitingForReceiver, .waitingForAccept, .offerPending, .declining, .failed:
            return .resting
        }
    }

    public var bridgeActivityName: String {
        switch self {
        case .idle, .failed:
            return "idle"
        case .completed(_, _, _, let receivedText, _, _, _):
            return receivedText == nil ? "idle" : "showing_received_text"
        case .offerPending:
            return "offer_pending"
        case .preparing, .waitingForReceiver, .waitingForAccept, .connecting, .declining, .transferring:
            return "transfer_running"
        }
    }

    public var policyPhaseName: String {
        switch self {
        case .idle:
            return "idle"
        case .preparing:
            return "preparing"
        case .waitingForReceiver:
            return "waiting_for_receiver"
        case .waitingForAccept:
            return "waiting_for_accept"
        case .connecting:
            return "connecting"
        case .offerPending:
            return "offer_pending"
        case .declining:
            return "declining"
        case .transferring:
            return "transferring"
        case .completed:
            return "completed"
        case .failed:
            return "failed"
        }
    }
}

/// Retains macOS security-scoped file access obtained from `.fileImporter` across
/// Rust validation and transfer execution, releasing bookmarks on removal or deinit.
final class SecurityScopeTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var activeByPath: [String: URL] = [:]

    func acquire(_ url: URL) {
        let key = url.standardizedFileURL.path
        lock.withLock {
            if activeByPath[key] != nil {
                return
            }
            if url.startAccessingSecurityScopedResource() {
                activeByPath[key] = url
            }
        }
    }

    func retainOnly(paths: Set<String>) {
        let toRelease: [URL] = lock.withLock {
            var removed: [URL] = []
            for (key, url) in activeByPath where !paths.contains(key) {
                removed.append(url)
            }
            for url in removed {
                activeByPath.removeValue(forKey: url.standardizedFileURL.path)
            }
            return removed
        }
        for url in toRelease {
            url.stopAccessingSecurityScopedResource()
        }
    }

    func releaseAll() {
        let all: [URL] = lock.withLock {
            let values = Array(activeByPath.values)
            activeByPath.removeAll()
            return values
        }
        for url in all {
            url.stopAccessingSecurityScopedResource()
        }
    }

    deinit {
        releaseAll()
    }
}

/// Prevents idle system sleep on macOS while a file transfer is running.
@MainActor
final class MacSleepAssertion {
    private var assertionID: IOPMAssertionID = IOPMAssertionID(0)
    private var isHeld = false

    func acquire(reason: String) {
        guard !isHeld else { return }
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &assertionID
        )
        if result == kIOReturnSuccess {
            isHeld = true
        }
    }

    func release() {
        guard isHeld else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = IOPMAssertionID(0)
        isHeld = false
    }
}

/// Observable application coordinator backed by `totaldrop-macos-ffi` (Rust).
@Observable
@MainActor
public final class MacAppModel {
    public static let defaultRendezvousServer = "wss://rendezvous.totaldrop.app"
    public static let defaultRelayServer = "wss://relay.totaldrop.app/v0/relay"
    public static let defaultStunServer = "stun.cloudflare.com:3478"

    public var selectedTab: MacTab = .send
    public var selectedFiles: [URL] = []
    public var selectedFileSizes: [URL: UInt64] = [:]
    public var selectionSummaryText: String = ""
    public var textPayload: String = "" {
        didSet {
            refreshSendTextCheck()
        }
    }
    public private(set) var sendTextCheck: RustSendTextCheck?
    public var sendTextMode: Bool = false
    public var strongerCode: Bool = false {
        didSet {
            persistSettings()
        }
    }
    public var receiveInputCode: String = "" {
        didSet {
            if !isApplyingQRImport && receiveInputCode != oldValue {
                invalidateQRImports()
            }
        }
    }
    public var phase: MacTransferPhase = .idle {
        didSet {
            if !isInitializing {
                syncSleepAssertion()
            }
            if phase != oldValue {
                invalidateQRImports()
            }
        }
    }
    public var transientBanner: String?

    // Network, privacy, destination, and locale settings persisted in macOS UserDefaults.
    public var rendezvousServer: String
    public var relayServer: String
    public var stunServer: String
    public var privacyMode: Bool
    public var destinationFolder: URL
    public private(set) var destinationDisplayPath: String
    public private(set) var preferredLanguageOverride: String?
    public private(set) var settingsErrorField: String?
    public private(set) var settingsErrorMessage: String?
    public private(set) var launchAtLoginStatus: MacLaunchAtLoginStatus
    public private(set) var launchAtLoginErrorMessage: String?

    // 35-language localization bundle negotiated by Rust `totaldrop-l10n`.
    public private(set) var l10n: RustUIBundle
    public private(set) var layoutDirection: LayoutDirection
    public private(set) var localeTag: String
    public private(set) var supportedLocales: [RustLocaleDescriptor]
    public private(set) var versionInfo: RustVersionInfo?

    private let bridge: any MacBridgeProtocol
    private let settingsStore: MacSettingsStore
    private let handoffStore: MacHandoffStore
    private let notificationService: MacNotificationService
    private let isAppForegroundProvider: @MainActor () -> Bool
    private let launchAtLoginController: any MacLaunchAtLoginControlling
    private let systemPreferredLanguages: [String]
    private let numericLocale: String?
    private let stopNoticeGraceDuration: Duration
    private let sleepAssertion = MacSleepAssertion()
    private let securityScopes = SecurityScopeTracker()
    private var activeSessionHandle: UInt64?
    private var pollingTask: Task<Void, Never>?
    private var pendingTeardownTasks: [Task<Void, Never>] = []
    private var activeVerificationWords: [String] = []
    private var activeOfferIsText: Bool = false
    private var activeSessionIsSender: Bool = false
    private var lastHandledURLString: String?
    private var lastHandledURLAt: Date?
    private var isInitializing: Bool = true
    private var qrImportGeneration: UInt64 = 0
    private var activeQRImportTask: Task<Void, Never>?
    private var isApplyingQRImport: Bool = false

    public init(
        bridge: any MacBridgeProtocol = LiveRustMacBridge(),
        settingsStore: MacSettingsStore = MacSettingsStore(),
        handoffStore: MacHandoffStore = MacHandoffStore(),
        notificationService: MacNotificationService? = nil,
        isAppForegroundProvider: (@MainActor () -> Bool)? = nil,
        preferredLanguages: [String] = Locale.preferredLanguages,
        numericLocale: String? = Locale.current.identifier,
        stopNoticeGraceDuration: Duration = .seconds(2),
        launchAtLoginController: any MacLaunchAtLoginControlling = LiveMacLaunchAtLoginController()
    ) {
        self.bridge = bridge
        self.settingsStore = settingsStore
        self.handoffStore = handoffStore
        self.notificationService = notificationService ?? MacNotificationService(bridge: bridge)
        self.isAppForegroundProvider = isAppForegroundProvider ?? { NSApp?.isActive ?? false }
        self.launchAtLoginController = launchAtLoginController
        self.launchAtLoginStatus = launchAtLoginController.status()
        let baseLanguages = preferredLanguages.isEmpty ? ["en"] : preferredLanguages
        self.systemPreferredLanguages = baseLanguages
        self.numericLocale = numericLocale
        self.stopNoticeGraceDuration = stopNoticeGraceDuration

        let persisted = settingsStore.load()
        self.rendezvousServer = persisted.rendezvousServer
        self.relayServer = persisted.relayServer
        self.stunServer = persisted.stunServer
        self.privacyMode = persisted.privacyMode
        self.strongerCode = persisted.strongerCode
        self.destinationFolder = URL(fileURLWithPath: persisted.destinationFolderPath, isDirectory: true)
        self.destinationDisplayPath = bridge.sanitizeFilename(persisted.destinationFolderPath)?.sanitized
            ?? persisted.destinationFolderPath
        self.preferredLanguageOverride = persisted.preferredLanguageOverride

        let effectiveLangs: [String]
        if let override = persisted.preferredLanguageOverride, !override.isEmpty {
            effectiveLangs = [override] + baseLanguages
        } else {
            effectiveLangs = baseLanguages
        }
        let bundle = bridge.loadUIBundle(
            preferredLanguages: effectiveLangs,
            numericLocale: numericLocale
        )
        self.l10n = bundle
        self.localeTag = bundle.locale
        self.layoutDirection = bundle.isRtl ? .rightToLeft : .leftToRight
        self.supportedLocales = bridge.supportedLocales()
        self.versionInfo = bridge.versionInfo()
        self.isInitializing = false
    }

    /// Re-reads the current macOS Login Items status (for example when Settings opens
    /// or the app regains focus after visiting System Settings).
    public func refreshLaunchAtLoginStatus() {
        let updated = launchAtLoginController.status()
        if updated != launchAtLoginStatus {
            launchAtLoginStatus = updated
            launchAtLoginErrorMessage = nil
        }
    }

    private static let loginItemLogger = Logger(subsystem: "app.totaldrop.mac", category: "launch-at-login")

    /// Opens macOS System Settings › General › Login Items so the user can approve the login item.
    public func openLaunchAtLoginSettings() {
        launchAtLoginController.openSystemSettingsLoginItems()
    }

    /// Registers or unregisters TotalDrop as a macOS login item via `SMAppService.mainApp`.
    /// Resyncs `launchAtLoginStatus` from the controller on both success and failure so the
    /// UI toggle always reflects the real system state.
    @discardableResult
    public func setLaunchAtLogin(_ enabled: Bool) -> Bool {
        do {
            try launchAtLoginController.setEnabled(enabled)
            launchAtLoginErrorMessage = nil
            launchAtLoginStatus = launchAtLoginController.status()
            return true
        } catch {
            let nsError = error as NSError
            Self.loginItemLogger.error(
                "Launch at login update failed (enabled=\(enabled, privacy: .public), domain=\(nsError.domain, privacy: .public), code=\(nsError.code, privacy: .public))"
            )
            launchAtLoginStatus = launchAtLoginController.status()
            launchAtLoginErrorMessage = t("errorOther", fallback: "Something went wrong.")
            return false
        }
    }

    /// Active language preference chain passed into Rust `totaldrop-l10n`.
    public var activePreferredLanguages: [String] {
        if let override = preferredLanguageOverride, !override.isEmpty {
            return [override] + systemPreferredLanguages
        }
        return systemPreferredLanguages
    }

    /// Localized app version label formatted by Rust (`settingsVersion`).
    public var appVersionLabel: String {
        if let label = l10n.versionLabel, !label.isEmpty {
            return label
        }
        let ver = versionInfo?.appVersion ?? "0.3.0-beta.6"
        return "Version \(ver)"
    }

    /// Whether the Send primary action is currently enabled.
    public var canStartSend: Bool {
        guard !phase.isBusy else { return false }
        if sendTextMode {
            guard !textPayload.isEmpty else { return false }
            if let check = sendTextCheck, check.tooLong {
                return false
            }
            return true
        }
        return !selectedFiles.isEmpty
    }

    public func t(_ key: String, fallback: String) -> String {
        l10n.text(key, fallback: fallback)
    }

    /// Switches the active interface language live across all 35 supported
    /// locales (`nil` restores macOS system language) and persists the choice.
    public func setLanguageOverride(_ tag: String?) {
        let cleaned = tag?.trimmingCharacters(in: .whitespacesAndNewlines)
        preferredLanguageOverride = (cleaned?.isEmpty == false) ? cleaned : nil
        reloadLocalization()
        persistSettings()
    }

    /// Validates and persists rendezvous, relay, and STUN endpoint settings via Rust.
    @discardableResult
    public func saveServerSettings(rendezvous: String, relay: String, stun: String) -> Bool {
        let candidate = RustTransferConfig(
            server: rendezvous.trimmingCharacters(in: .whitespacesAndNewlines),
            relay: relay.trimmingCharacters(in: .whitespacesAndNewlines),
            stun: stun.trimmingCharacters(in: .whitespacesAndNewlines),
            privacyMode: privacyMode,
            strongerCode: strongerCode
        )
        let validation = bridge.validateConfig(
            candidate,
            preferredLanguages: activePreferredLanguages,
            numericLocale: numericLocale
        )
        guard let validation, validation.ok else {
            settingsErrorField = validation?.field ?? "server"
            settingsErrorMessage = validation?.message
                ?? t("settingsServerInvalid", fallback: "Must start with wss://")
            return false
        }
        rendezvousServer = candidate.server
        relayServer = candidate.relay
        stunServer = candidate.stun
        settingsErrorField = nil
        settingsErrorMessage = nil
        persistSettings()
        return true
    }

    /// Resets rendezvous, relay, and STUN endpoints to canonical defaults and persists.
    public func resetServersToDefaults() {
        rendezvousServer = MacSettingsSnapshot.defaultRendezvousServer
        relayServer = MacSettingsSnapshot.defaultRelayServer
        stunServer = MacSettingsSnapshot.defaultStunServer
        settingsErrorField = nil
        settingsErrorMessage = nil
        persistSettings()
    }

    /// Updates Privacy Mode (`relay_only`) after validating relay availability via Rust.
    @discardableResult
    public func setPrivacyMode(_ enabled: Bool) -> Bool {
        let candidate = RustTransferConfig(
            server: rendezvousServer,
            relay: relayServer,
            stun: stunServer,
            privacyMode: enabled,
            strongerCode: strongerCode
        )
        let validation = bridge.validateConfig(
            candidate,
            preferredLanguages: activePreferredLanguages,
            numericLocale: numericLocale
        )
        guard let validation, validation.ok else {
            settingsErrorField = validation?.field ?? "relay"
            settingsErrorMessage = validation?.message
                ?? t("causeRelay", fallback: "The relay server could not be reached or is not set up.")
            return false
        }
        privacyMode = enabled
        settingsErrorField = nil
        settingsErrorMessage = nil
        persistSettings()
        return true
    }

    /// Validates and persists a new macOS receive destination directory via Rust.
    @discardableResult
    public func setDestinationFolder(_ url: URL) -> Bool {
        let candidatePath = url.path
        let validation = bridge.validateDestination(
            candidatePath,
            preferredLanguages: activePreferredLanguages,
            numericLocale: numericLocale
        )
        guard let validation, validation.ok, let normalized = validation.normalizedPath else {
            let msg = validation?.message ?? t("errorStorage", fallback: "A file could not be read or saved.")
            settingsErrorField = "destination"
            settingsErrorMessage = msg
            transientBanner = msg
            return false
        }
        destinationFolder = URL(fileURLWithPath: normalized, isDirectory: true)
        destinationDisplayPath = validation.displayPath
        settingsErrorField = nil
        settingsErrorMessage = nil
        persistSettings()
        return true
    }

    /// Restores the default receive folder (`~/Downloads/TotalDrop`) and persists.
    public func resetDestinationToDefault() {
        let defaultURL = MacSettingsStore.defaultDestinationFolder()
        destinationFolder = defaultURL
        destinationDisplayPath = bridge.sanitizeFilename(defaultURL.path)?.sanitized ?? defaultURL.path
        settingsErrorField = nil
        settingsErrorMessage = nil
        persistSettings()
    }

    /// Opens a native macOS folder picker (`NSOpenPanel`) to change the receive folder.
    public func chooseDestinationFolderWithPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = destinationFolder
        if panel.runModal() == .OK, let chosen = panel.url {
            _ = setDestinationFolder(chosen)
        }
    }

    /// Evaluates keep-awake (`IOPMAssertion`, `#340`) and quit-confirmation policy strictly via Rust.
    public func evaluateLifecyclePolicy() -> RustLifecyclePolicy {
        if let policy = bridge.lifecyclePolicy(
            phase: phase.policyPhaseName,
            preferredLanguages: activePreferredLanguages,
            numericLocale: numericLocale
        ) {
            return policy
        }
        let busy = phase.isBusy
        return RustLifecyclePolicy(
            ok: true,
            holdWakeLock: busy,
            wakeLockReason: t("keepAwakeReason", fallback: "TotalDrop is sending or receiving files"),
            confirmOnQuit: busy,
            quitTitle: busy ? t("cancelTransferTitle", fallback: "Stop this transfer?") : nil,
            quitBody: busy
                ? t("cancelTransferBody", fallback: "The other side will be told the transfer stopped.")
                : nil,
            keepGoingLabel: busy ? t("keepGoing", fallback: "Keep going") : nil,
            stopLabel: busy ? t("stop", fallback: "Stop") : nil
        )
    }

    /// Synchronizes `IOPMAssertion` idle-sleep prevention with the Rust lifecycle policy.
    public func syncSleepAssertion() {
        let policy = evaluateLifecyclePolicy()
        if policy.holdWakeLock {
            sleepAssertion.acquire(reason: policy.wakeLockReason)
        } else {
            sleepAssertion.release()
        }
    }

    /// Routes an incoming `totaldrop://r/<code>`, `totaldrop://share-handoff`,
    /// or `https://totaldrop.app/r#<code>` Universal Link strictly through Rust.
    public func handleIncomingURL(_ url: URL) {
        guard !url.isFileURL else {
            return
        }
        if url.scheme?.lowercased() == "totaldrop" && url.host?.lowercased() == "share-handoff" {
            ingestPendingFinderShareHandoff()
            return
        }
        let raw = url.absoluteString
        let now = Date()
        if lastHandledURLString == raw,
           let lastAt = lastHandledURLAt,
           now.timeIntervalSince(lastAt) < 0.75
        {
            return
        }
        lastHandledURLString = raw
        lastHandledURLAt = now

        guard let result = bridge.handleURL(
            rawURL: raw,
            activity: phase.bridgeActivityName,
            preferredLanguages: activePreferredLanguages,
            numericLocale: numericLocale
        ) else {
            transientBanner = t("errorInvalidCode", fallback: "That code is not valid.")
            return
        }
        switch result.outcome {
        case "open_receive":
            guard let displayCode = result.displayCode, !displayCode.isEmpty else {
                transientBanner = t("errorInvalidCode", fallback: "That code is not valid.")
                return
            }
            transientBanner = nil
            invalidateQRImports()
            phase = .idle
            selectedTab = .receive
            receiveInputCode = displayCode
        case "busy":
            transientBanner = result.message
                ?? t("linkBusy", fallback: "Finish or stop what is on the screen, then open the link again.")
        default:
            transientBanner = result.message
                ?? t("errorInvalidCode", fallback: "That code is not valid.")
        }
    }

    /// Consumes a pending versioned handoff envelope written by `FinderShareExtension`
    /// (`~/Library/Application Support/TotalDrop/handoff.json` or App Group fallback)
    /// and routes it strictly through Rust TTL, size, and busy-window guards.
    public func ingestPendingFinderShareHandoff(
        nowUnixSecs: UInt64? = nil,
        verifyOnDisk: Bool = true
    ) {
        switch handoffStore.consumeEnvelopeDetailed() {
        case .envelope(let rawEnvelope):
            ingestHandoffEnvelope(
                rawEnvelope,
                nowUnixSecs: nowUnixSecs ?? Self.currentUnixSeconds(),
                verifyOnDisk: verifyOnDisk
            )
            return
        case .permissionDenied:
            let denied = t(
                "causeNoPermission",
                fallback: "TotalDrop is not allowed to read or write a file or folder it needs."
            )
            let hint = t(
                "sendDropHint",
                fallback: "You can also drag files onto this window."
            )
            transientBanner = "\(denied) \(hint)"
            return
        case .empty:
            break
        }
        let legacyURLs = handoffStore.consumeLegacyURLs()
        if !legacyURLs.isEmpty {
            handleExternalFileURLs(legacyURLs, verifyOnDisk: verifyOnDisk)
        }
    }

    /// Validates and routes a raw JSON handoff envelope through Rust (`totaldrop_mac_ingest_handoff_json`).
    public func ingestHandoffEnvelope(
        _ rawEnvelope: String,
        nowUnixSecs: UInt64 = MacAppModel.currentUnixSeconds(),
        verifyOnDisk: Bool = true
    ) {
        guard let result = bridge.ingestHandoff(
            envelopeJson: rawEnvelope,
            activity: phase.bridgeActivityName,
            nowUnixSecs: nowUnixSecs,
            verifyOnDisk: verifyOnDisk,
            preferredLanguages: activePreferredLanguages,
            numericLocale: numericLocale
        ) else {
            transientBanner = t("sendAddFailed", fallback: "The files could not be added.")
            return
        }

        switch result.outcome {
        case "open_send_files":
            guard let batch = result.batch else { return }
            if selectedFiles.isEmpty {
                applyValidatedFinderBatch(batch)
            } else {
                let incomingURLs = batch.accepted.map { URL(fileURLWithPath: $0.path) }
                addSharedFileURLs(incomingURLs, verifyOnDisk: verifyOnDisk)
                if transientBanner == nil, let notice = batch.notice {
                    transientBanner = notice
                }
            }
        case "open_send_text":
            guard let text = result.text, !text.isEmpty else { return }
            if phase == .idle && !textPayload.isEmpty {
                selectedTab = .send
                sendTextMode = true
                transientBanner = t(
                    "sendClipboardKept",
                    fallback: "The text already typed is kept; the clipboard was not used."
                )
                return
            }
            phase = .idle
            selectedTab = .send
            sendTextMode = true
            textPayload = text
            transientBanner = nil
        case "open_receive":
            guard let displayCode = result.displayCode, !displayCode.isEmpty else {
                transientBanner = t("errorInvalidCode", fallback: "That code is not valid.")
                return
            }
            transientBanner = nil
            invalidateQRImports()
            phase = .idle
            selectedTab = .receive
            receiveInputCode = displayCode
        case "busy":
            transientBanner = result.message
                ?? t("shareBusy", fallback: "A transfer is still running. Wait for it to finish or stop it, then share again.")
        case "expired":
            transientBanner = result.message
                ?? t("sendAddFailed", fallback: "The files could not be added.")
        default:
            if let message = result.message, !message.isEmpty {
                transientBanner = message
            }
        }
    }

    /// Routes external `file://` URLs from Dock icon drops or macOS Finder Services
    /// through the Rust handoff encoder and validator.
    public func handleExternalFileURLs(_ urls: [URL], verifyOnDisk: Bool = true) {
        let now = Self.currentUnixSeconds()
        guard let encoded = bridge.encodeHandoff(
            kind: "files",
            items: urls.map(\.absoluteString),
            text: nil,
            url: nil,
            nowUnixSecs: now
        ), encoded.ok, let envelope = encoded.envelopeJson else {
            transientBanner = t("sendAddFailed", fallback: "The files could not be added.")
            return
        }
        ingestHandoffEnvelope(envelope, nowUnixSecs: now, verifyOnDisk: verifyOnDisk)
    }

    /// Routes external plain text from macOS Services ("Send with TotalDrop") through
    /// the Rust handoff encoder and `MAX_TEXT` / Bidi validator.
    public func handleExternalSharedText(_ rawText: String) {
        let now = Self.currentUnixSeconds()
        guard let encoded = bridge.encodeHandoff(
            kind: "text",
            items: [],
            text: rawText,
            url: nil,
            nowUnixSecs: now
        ), encoded.ok, let envelope = encoded.envelopeJson else {
            if let check = bridge.inspectSendText(
                rawText,
                preferredLanguages: activePreferredLanguages,
                numericLocale: numericLocale
            ), check.tooLong {
                transientBanner = check.tooLongMessage
                    ?? t("sendTextTooLong", fallback: "A text can be at most 1 MB. Send a longer one as a file.")
            } else {
                transientBanner = t("sendAddFailed", fallback: "The files could not be added.")
            }
            return
        }
        ingestHandoffEnvelope(envelope, nowUnixSecs: now, verifyOnDisk: false)
    }

    /// Routes URLs delivered via SwiftUI `.onOpenURL`, handling `file://` URLs
    /// (Dock icon drops and Finder "Open With") alongside `totaldrop://` links.
    public func handleOpenedURL(_ url: URL, verifyOnDisk: Bool = true) {
        if url.isFileURL {
            handleExternalFileURLs([url], verifyOnDisk: verifyOnDisk)
        } else {
            handleIncomingURL(url)
        }
    }

    nonisolated public static func currentUnixSeconds() -> UInt64 {
        let secs = Date().timeIntervalSince1970
        return secs > 0 ? UInt64(secs) : 0
    }

    /// Extracts a normalized transfer code from Universal Links, custom URLs,
    /// or clipboard text strictly via Rust (`TransferCode::from_link` / `find`).
    nonisolated public static func extractTransferCode(from url: URL) -> String? {
        let bridge = LiveRustMacBridge()
        guard let result = bridge.handleURL(
            rawURL: url.absoluteString,
            activity: "idle",
            preferredLanguages: ["en"],
            numericLocale: "en_US"
        ), result.outcome == "open_receive" else {
            return nil
        }
        return result.displayCode
    }

    /// Extracts a transfer code from arbitrary pasted or QR-decoded text via Rust.
    public func extractCodeFromClipboardText(_ rawText: String) -> String? {
        guard let res = bridge.extractClipboardCode(rawText), res.ok else { return nil }
        return res.displayCode
    }

    /// Advances the QR import generation, cancels any previous decode task, clears any prior
    /// banner so repeated failures re-announce in VoiceOver, and returns a single-use token.
    func beginQRImport() -> UInt64 {
        activeQRImportTask?.cancel()
        activeQRImportTask = nil
        qrImportGeneration &+= 1
        transientBanner = nil
        return qrImportGeneration
    }

    /// Tracks the background decode task for `generation`, cancelling immediately if already superseded.
    func registerQRImportTask(_ task: Task<Void, Never>, generation: UInt64) {
        guard qrImportGeneration == generation, phase == .idle else {
            task.cancel()
            return
        }
        activeQRImportTask = task
    }

    /// Invalidates and cancels any in-flight QR import (called on edits, pastes, links, unsupported drops, and phase changes).
    func invalidateQRImports() {
        activeQRImportTask?.cancel()
        activeQRImportTask = nil
        qrImportGeneration &+= 1
    }

    /// Applies the first valid TotalDrop code among decoded QR payloads only when `generation` is still current and Receive is idle.
    @discardableResult
    func completeQRImport(generation: UInt64, payloads: [String]) -> Bool {
        guard phase == .idle, qrImportGeneration == generation else {
            return false
        }
        activeQRImportTask = nil
        qrImportGeneration &+= 1
        guard let code = payloads.prefix(64).lazy.compactMap({ self.extractCodeFromClipboardText($0) }).first else {
            transientBanner = t(
                "receiveQrNotFound",
                fallback: "There is no TotalDrop code in that image."
            )
            return false
        }
        transientBanner = nil
        isApplyingQRImport = true
        defer { isApplyingQRImport = false }
        receiveInputCode = code
        return true
    }

    /// Validates Finder, `.fileImporter`, or drag-and-drop `file://` URLs strictly
    /// through Rust (APFS NFD-to-NFC normalization, `validate_path`, case-collision check).
    /// When `securityScoped` is `true`, acquires security-scoped access before asking
    /// Rust to inspect disk paths and retains access only for accepted files.
    public func addSharedFileURLs(
        _ urls: [URL],
        verifyOnDisk: Bool = false,
        securityScoped: Bool = false,
        extraNotice: String? = nil
    ) {
        if securityScoped {
            for url in urls {
                securityScopes.acquire(url)
            }
        }
        defer {
            let keptPaths = Set(selectedFiles.map { $0.standardizedFileURL.path })
            securityScopes.retainOnly(paths: keptPaths)
        }

        let existingURLStrings = selectedFiles.map(\.absoluteString)
        let incomingStrings = urls.map(\.absoluteString)
        let combined = existingURLStrings + incomingStrings

        guard let batch = bridge.validateFinderURLs(
            combined,
            activity: phase.bridgeActivityName,
            verifyOnDisk: verifyOnDisk,
            preferredLanguages: activePreferredLanguages,
            numericLocale: numericLocale
        ) else {
            transientBanner = t("sendAddFailed", fallback: "The files could not be added.")
            return
        }

        if batch.busy {
            transientBanner = batch.notice
                ?? t("shareBusy", fallback: "A transfer is still running. Wait for it to finish or stop it, then share again.")
            return
        }

        applyValidatedFinderBatch(batch, extraNotice: extraNotice)
    }

    private func applyValidatedFinderBatch(_ batch: RustFinderBatch, extraNotice: String? = nil) {
        var nextURLs: [URL] = []
        var nextSizes: [URL: UInt64] = [:]
        for item in batch.accepted {
            let itemURL = URL(fileURLWithPath: item.path)
            nextURLs.append(itemURL)
            nextSizes[itemURL] = item.byteSize
        }
        selectedFiles = nextURLs
        selectedFileSizes = nextSizes
        if let summary = batch.summaryText, !summary.isEmpty {
            selectionSummaryText = summary
        } else {
            refreshSelectionSummary()
        }
        if !batch.accepted.isEmpty {
            phase = .idle
        }
        selectedTab = .send
        sendTextMode = false
        let combinedNotice = [extraNotice, batch.notice]
            .compactMap { msg -> String? in
                guard let msg, !msg.isEmpty else { return nil }
                return msg
            }
            .joined(separator: " ")
        transientBanner = combinedNotice.isEmpty ? nil : combinedNotice
    }

    /// Removes one file from the pending Send list, releases its security-scoped
    /// access if held, and updates the Rust selection summary.
    public func removeSelectedFile(_ url: URL) {
        selectedFiles.removeAll { $0 == url }
        selectedFileSizes.removeValue(forKey: url)
        let keptPaths = Set(selectedFiles.map { $0.standardizedFileURL.path })
        securityScopes.retainOnly(paths: keptPaths)
        refreshSelectionSummary()
    }

    /// Clears all selected Send files, releases every retained security-scoped grant,
    /// and resets the selection summary.
    public func clearSelectedFiles() {
        selectedFiles.removeAll()
        selectedFileSizes.removeAll()
        selectionSummaryText = ""
        securityScopes.releaseAll()
    }

    /// Sanitizes an untrusted filename through Rust for safe UI rendering.
    public func displaySafeFilename(_ rawName: String) -> String {
        bridge.sanitizeFilename(rawName)?.sanitized ?? rawName
    }

    /// Populates Send text from the macOS clipboard without clobbering already-typed text.
    public func loadClipboardIntoSendText() {
        if !textPayload.isEmpty {
            sendTextMode = true
            selectedTab = .send
            transientBanner = t(
                "sendClipboardKept",
                fallback: "The text already typed is kept; the clipboard was not used."
            )
            return
        }
        if let clip = NSPasteboard.general.string(forType: .string), !clip.isEmpty {
            textPayload = clip
            sendTextMode = true
            selectedTab = .send
            transientBanner = nil
        } else {
            transientBanner = t("sendClipboardEmpty", fallback: "The clipboard holds no text.")
        }
    }

    /// Starts a real end-to-end encrypted send session on the Rust Tokio engine.
    public func beginSend() {
        guard !phase.isBusy else { return }
        let config = currentTransferConfig()
        if let validation = bridge.validateConfig(
            config,
            preferredLanguages: activePreferredLanguages,
            numericLocale: numericLocale
        ), !validation.ok {
            phase = .failed(
                headline: validation.message ?? t("errorBadServer", fallback: "The server address is not valid."),
                cause: nil,
                technicalDetail: "Invalid transfer configuration (\(validation.field ?? "server"))."
            )
            return
        }

        let handle: UInt64
        if sendTextMode {
            refreshSendTextCheck()
            guard !textPayload.isEmpty else { return }
            let byteCount = UInt64(textPayload.utf8.count)
            let maxBytes = sendTextCheck?.maxBytes ?? l10n.maxTextBytes
            let exceedsLimit = maxBytes.map { byteCount > $0 } ?? false
            if sendTextCheck?.tooLong == true || exceedsLimit {
                let headline = sendTextCheck?.tooLongMessage
                    ?? l10n.textTooLongMessage
                    ?? t("sendTextTooLong", fallback: "A text can be at most 1 MB. Send a longer one as a file.")
                transientBanner = headline
                phase = .failed(
                    headline: headline,
                    cause: nil,
                    technicalDetail: "Text payload (\(byteCount) bytes) exceeds MAX_TEXT (\(maxBytes ?? 1_048_576) bytes)."
                )
                return
            }
            handle = bridge.startSendText(
                text: textPayload,
                config: config,
                preferredLanguages: activePreferredLanguages,
                numericLocale: numericLocale
            )
        } else {
            guard !selectedFiles.isEmpty else { return }
            let paths = selectedFiles.map(\.path)
            handle = bridge.startSendFiles(
                paths: paths,
                config: config,
                preferredLanguages: activePreferredLanguages,
                numericLocale: numericLocale
            )
        }
        guard handle != 0 else {
            phase = .failed(
                headline: t("sendAddFailed", fallback: "The files could not be added."),
                cause: nil,
                technicalDetail: "FFI rejected send session start parameters."
            )
            return
        }
        transientBanner = nil
        activeVerificationWords = []
        activeOfferIsText = sendTextMode
        activeSessionIsSender = true
        phase = .preparing
        startPolling(handle: handle)
    }

    /// Starts a real receive connection on the Rust Tokio engine.
    public func startReceiveConnection() {
        let trimmed = receiveInputCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !phase.isBusy else { return }
        let config = currentTransferConfig()
        if let validation = bridge.validateConfig(
            config,
            preferredLanguages: activePreferredLanguages,
            numericLocale: numericLocale
        ), !validation.ok {
            phase = .failed(
                headline: validation.message ?? t("errorBadServer", fallback: "The server address is not valid."),
                cause: nil,
                technicalDetail: "Invalid transfer configuration (\(validation.field ?? "server"))."
            )
            return
        }

        let handle = bridge.startReceive(
            codeOrLink: trimmed,
            config: config,
            preferredLanguages: activePreferredLanguages,
            numericLocale: numericLocale
        )
        guard handle != 0 else {
            phase = .failed(
                headline: t("receiveCodeInvalid", fallback: "That does not look like a code."),
                cause: nil,
                technicalDetail: "FFI rejected receive session start parameters."
            )
            return
        }
        transientBanner = nil
        activeVerificationWords = []
        activeOfferIsText = false
        activeSessionIsSender = false
        phase = .connecting(code: trimmed)
        startPolling(handle: handle)
    }

    /// Accepts the currently displayed incoming offer through Rust (single-use:
    /// immediately exits `.offerPending` so a second tap cannot cancel the transfer).
    public func acceptPendingOffer() {
        guard case .offerPending(_, _, let totalBytes, _, _, _, _, _, _, _, _) = phase,
              let handle = activeSessionHandle
        else {
            return
        }
        if !activeOfferIsText {
            if let check = bridge.validateDestination(
                destinationFolder.path,
                preferredLanguages: activePreferredLanguages,
                numericLocale: numericLocale
            ), !check.ok {
                let headline = check.message ?? t("errorStorage", fallback: "A file could not be read or saved.")
                finishSession(with: .failed(headline: headline, cause: nil, technicalDetail: "Destination validation rejected \(destinationFolder.path)."))
                return
            }
            try? FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
        }
        let destPath: String? = activeOfferIsText ? nil : destinationFolder.path
        let rc = bridge.acceptOffer(handle: handle, destDir: destPath)
        if rc == 0 {
            phase = .transferring(
                doneBytes: 0,
                totalBytes: totalBytes,
                percent: 0,
                percentText: "",
                fractionText: "",
                menuBarLabel: t("receiveReceiving", fallback: "Receiving"),
                words: activeVerificationWords
            )
        } else {
            let headline = t("errorOther", fallback: "Something went wrong.")
            finishSession(with: .failed(headline: headline, cause: nil, technicalDetail: "acceptOffer returned \(rc)"))
        }
    }

    /// Declines the currently displayed incoming offer through Rust (single-use).
    public func declinePendingOffer() {
        guard case .offerPending = phase, let handle = activeSessionHandle else { return }
        let rc = bridge.declineOffer(handle: handle)
        if rc == 0 {
            phase = .declining
        } else {
            stopActiveTransfer()
        }
    }

    /// Stops any active Rust transfer session, allowing a bounded stop-notice window
    /// for `tell_stopped()` to flush to the peer before destroying the session handle.
    public func stopActiveTransfer() {
        pollingTask?.cancel()
        pollingTask = nil
        let handle = activeSessionHandle
        activeSessionHandle = nil
        activeVerificationWords = []
        lastHandledURLString = nil
        lastHandledURLAt = nil
        phase = .idle
        syncSleepAssertion()

        if let handle {
            _ = bridge.stopSession(handle: handle)
            let bridgeRef = bridge
            let grace = stopNoticeGraceDuration
            let teardown = Task { @MainActor in
                let deadline = ContinuousClock.now + grace
                var sawTerminal = false
                while ContinuousClock.now < deadline {
                    let events = bridgeRef.pollEvents(handle: handle)
                    let finished = events.contains { event in
                        switch event {
                        case .done, .declined, .failed:
                            return true
                        default:
                            return false
                        }
                    }
                    if finished {
                        sawTerminal = true
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(25))
                }
                _ = bridgeRef.destroySession(handle: handle)
                let cleanupDeadline = ContinuousClock.now + grace
                let forcedGrace = max(grace, .seconds(2))
                var forced = !sawTerminal
                var forcedDeadline: ContinuousClock.Instant? = forced ? (ContinuousClock.now + forcedGrace) : nil
                while bridgeRef.pollDestroySession(handle: handle, forceAbort: forced) == 0 {
                    if !forced && ContinuousClock.now >= cleanupDeadline {
                        forced = true
                        forcedDeadline = ContinuousClock.now + forcedGrace
                        continue
                    }
                    if let forcedDeadline, ContinuousClock.now >= forcedDeadline {
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(15))
                }
            }
            pendingTeardownTasks.append(teardown)
        }
    }

    /// Whether bounded stop-notice teardown tasks are still running.
    public var hasPendingTeardowns: Bool {
        !pendingTeardownTasks.isEmpty
    }

    /// Awaits all in-flight bounded stop-notice teardown tasks (used on graceful quit and tests).
    public func awaitPendingTeardowns() async {
        let tasks = pendingTeardownTasks
        pendingTeardownTasks.removeAll()
        for task in tasks {
            await task.value
        }
    }

    /// Resets a completed or failed session back to idle.
    public func resetCompletedOrFailed() {
        stopActiveTransfer()
    }

    /// Applies one Rust session event directly to `phase` (exposed for deterministic tests).
    public func applySessionEvent(_ event: RustSessionEvent) {
        switch event {
        case .codeReady(let displayCode, _, let universalLink, _, let shareMessage, _, _, _, _, _):
            phase = .waitingForReceiver(
                code: displayCode,
                universalLink: universalLink,
                shareMessage: shareMessage
            )
        case .waiting:
            break
        case .connected(let words, _):
            activeVerificationWords = words
            if case .waitingForReceiver = phase {
                phase = .waitingForAccept(words: words)
            }
        case .offerReady(
            let files,
            let dirs,
            let totalBytes,
            let formattedSize,
            let isText,
            let headline,
            let summaryLine,
            let topLevelNames,
            _,
            let moreNamesLine,
            let hasHiddenControls,
            let words,
            _
        ):
            activeVerificationWords = words
            activeOfferIsText = isText
            phase = .offerPending(
                files: files,
                dirs: dirs,
                totalBytes: totalBytes,
                formattedSize: formattedSize,
                isText: isText,
                headline: headline,
                summaryLine: summaryLine,
                words: words,
                topLevelNames: topLevelNames,
                moreNamesLine: moreNamesLine,
                hasHiddenControls: hasHiddenControls
            )
            _ = notificationService.notifyIfAppropriate(
                eventKind: "offer_ready",
                isSender: false,
                isText: isText,
                headline: headline,
                summary: summaryLine,
                appIsActive: isAppForegroundProvider(),
                preferredLanguages: activePreferredLanguages,
                numericLocale: numericLocale
            )
        case .progress(let doneBytes, let totalBytes, let percentValue, let percentText, _, _, let fractionText, let menuBarLabel):
            phase = .transferring(
                doneBytes: doneBytes,
                totalBytes: totalBytes,
                percent: percentValue,
                percentText: percentText,
                fractionText: fractionText,
                menuBarLabel: menuBarLabel,
                words: activeVerificationWords
            )
        case .done(
            let filesOk,
            let filesFailed,
            let bytes,
            _,
            let summaryText,
            let isText,
            let savedTo,
            _,
            let receivedText,
            let sanitizedText,
            let textShortened,
            let textHadHiddenControls
        ):
            if (isText && filesFailed > 0) || (!isText && filesOk == 0 && filesFailed > 0) {
                let headline = t("errorOther", fallback: "Something went wrong")
                finishSession(
                    with: .failed(
                        headline: headline,
                        cause: nil,
                        technicalDetail: "\(filesFailed) item(s) failed verification."
                    )
                )
                _ = notificationService.notifyIfAppropriate(
                    eventKind: "failed",
                    isSender: activeSessionIsSender,
                    isText: isText,
                    headline: headline,
                    summary: nil,
                    appIsActive: isAppForegroundProvider(),
                    preferredLanguages: activePreferredLanguages,
                    numericLocale: numericLocale
                )
                return
            }
            let folderURL = savedTo.map { URL(fileURLWithPath: $0, isDirectory: true) }
            let resolvedSummary: String
            if !summaryText.isEmpty {
                resolvedSummary = summaryText
            } else if isText {
                resolvedSummary = activeSessionIsSender
                    ? t("sendTextDone", fallback: "The text arrived intact.")
                    : t("receiveTextDone", fallback: "Text received and verified")
            } else if filesFailed > 0 {
                resolvedSummary = t("errorOther", fallback: "Something went wrong")
            } else if let formatted = bridge.formatSelection(
                itemCount: UInt64(max(0, filesOk)),
                totalBytes: bytes,
                preferredLanguages: activePreferredLanguages,
                numericLocale: numericLocale
            )?.summary {
                resolvedSummary = formatted
            } else {
                resolvedSummary = activeSessionIsSender
                    ? t("sendDone", fallback: "Sent and verified")
                    : t("receiveDone", fallback: "Received and verified")
            }
            finishSession(
                with: .completed(
                    summaryText: resolvedSummary,
                    filesFailed: filesFailed,
                    savedFolder: folderURL,
                    receivedText: receivedText,
                    sanitizedText: sanitizedText,
                    textShortened: textShortened,
                    textHadHiddenControls: textHadHiddenControls
                )
            )
            _ = notificationService.notifyIfAppropriate(
                eventKind: "done",
                isSender: activeSessionIsSender,
                isText: isText,
                filesFailed: UInt64(max(0, filesFailed)),
                headline: nil,
                summary: isText ? nil : resolvedSummary,
                appIsActive: isAppForegroundProvider(),
                preferredLanguages: activePreferredLanguages,
                numericLocale: numericLocale
            )
        case .declined(_, let headline):
            finishSession(with: .failed(headline: headline, cause: nil, technicalDetail: "Offer declined."))
            _ = notificationService.notifyIfAppropriate(
                eventKind: "failed",
                isSender: activeSessionIsSender,
                isText: activeOfferIsText,
                headline: headline,
                summary: nil,
                appIsActive: isAppForegroundProvider(),
                preferredLanguages: activePreferredLanguages,
                numericLocale: numericLocale
            )
        case .failed(_, let headline, let cause, let technicalDetail):
            finishSession(with: .failed(headline: headline, cause: cause, technicalDetail: technicalDetail))
            _ = notificationService.notifyIfAppropriate(
                eventKind: "failed",
                isSender: activeSessionIsSender,
                isText: activeOfferIsText,
                headline: headline,
                summary: nil,
                appIsActive: isAppForegroundProvider(),
                preferredLanguages: activePreferredLanguages,
                numericLocale: numericLocale
            )
        }
    }

    public var menuBarStatusTitle: String {
        switch phase {
        case .idle, .completed, .failed:
            return "TotalDrop"
        case .preparing:
            return t("sendPreparing", fallback: "Preparing…")
        case .waitingForReceiver(let code, _, _):
            return code
        case .waitingForAccept:
            return t("sendSending", fallback: "Sending")
        case .connecting:
            return t("receiveConnecting", fallback: "Connecting securely…")
        case .offerPending(_, _, _, _, _, let headline, _, _, _, _, _):
            return headline
        case .declining:
            return t("cancel", fallback: "Declining…")
        case .transferring(_, _, _, _, _, let label, _):
            return label
        }
    }

    private func reloadLocalization() {
        let bundle = bridge.loadUIBundle(
            preferredLanguages: activePreferredLanguages,
            numericLocale: numericLocale
        )
        l10n = bundle
        localeTag = bundle.locale
        layoutDirection = bundle.isRtl ? .rightToLeft : .leftToRight
        refreshSelectionSummary()
        refreshSendTextCheck()
        if launchAtLoginErrorMessage != nil {
            launchAtLoginErrorMessage = t("errorOther", fallback: "Something went wrong.")
        }
    }

    private func refreshSelectionSummary() {
        if selectedFiles.isEmpty {
            selectionSummaryText = ""
            return
        }
        let totalBytes = selectedFiles.reduce(UInt64(0)) { acc, url in
            acc &+ (selectedFileSizes[url] ?? 0)
        }
        if let formatted = bridge.formatSelection(
            itemCount: UInt64(selectedFiles.count),
            totalBytes: totalBytes,
            preferredLanguages: activePreferredLanguages,
            numericLocale: numericLocale
        ), formatted.ok {
            selectionSummaryText = formatted.summary
        } else {
            selectionSummaryText = ""
        }
    }

    private func refreshSendTextCheck() {
        if textPayload.isEmpty {
            sendTextCheck = nil
            return
        }
        sendTextCheck = bridge.inspectSendText(
            textPayload,
            preferredLanguages: activePreferredLanguages,
            numericLocale: numericLocale
        )
    }

    private func persistSettings() {
        guard !isInitializing else { return }
        let snapshot = MacSettingsSnapshot(
            rendezvousServer: rendezvousServer,
            relayServer: relayServer,
            stunServer: stunServer,
            privacyMode: privacyMode,
            strongerCode: strongerCode,
            destinationFolderPath: destinationFolder.path,
            preferredLanguageOverride: preferredLanguageOverride
        )
        settingsStore.save(snapshot)
    }

    private func currentTransferConfig() -> RustTransferConfig {
        RustTransferConfig(
            server: rendezvousServer,
            relay: relayServer,
            stun: stunServer,
            privacyMode: privacyMode,
            strongerCode: strongerCode
        )
    }

    private func startPolling(handle: UInt64) {
        pollingTask?.cancel()
        activeSessionHandle = handle
        pollingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.activeSessionHandle == handle else { return }
                let events = self.bridge.pollEvents(handle: handle)
                for ev in events {
                    self.applySessionEvent(ev)
                    if self.activeSessionHandle != handle {
                        return
                    }
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func finishSession(with terminalPhase: MacTransferPhase) {
        pollingTask?.cancel()
        pollingTask = nil
        if let handle = activeSessionHandle {
            _ = bridge.destroySession(handle: handle)
            activeSessionHandle = nil
        }
        phase = terminalPhase
        syncSleepAssertion()
    }
}


@main
struct TotalDropMacApp: App {
    @NSApplicationDelegateAdaptor(TotalDropAppDelegate.self) private var appDelegate
    @State private var model = MacAppModel()

    var body: some Scene {
        Window("TotalDrop", id: "main") {
            MacRootWindowView(model: model, appDelegate: appDelegate)
                .environment(\.layoutDirection, model.layoutDirection)
                .frame(minWidth: 660, minHeight: 480)
                .onAppear {
                    appDelegate.attach(model: model)
                }
                .onOpenURL { url in
                    model.handleOpenedURL(url, verifyOnDisk: true)
                }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    if let url = activity.webpageURL {
                        model.handleIncomingURL(url)
                    }
                }
        }
        .windowToolbarStyle(.unified)
        .handlesExternalEvents(matching: Set(arrayLiteral: "*"))

        MenuBarExtra(
            model.menuBarStatusTitle,
            systemImage: model.phase.isBusy ? "arrow.up.arrow.down.circle.fill" : "arrow.up.arrow.down.circle"
        ) {
            MacMenuBarContent(model: model, appDelegate: appDelegate)
        }

        Settings {
            MacSettingsView(model: model)
                .environment(\.layoutDirection, model.layoutDirection)
        }
    }
}

struct MacRootWindowView: View {
    @Bindable var model: MacAppModel
    var appDelegate: TotalDropAppDelegate? = nil
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    BeamDropMarkView(state: model.phase.beamDropMarkState, size: 22)
                    Text("TotalDrop")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 8)

                List(selection: $model.selectedTab) {
                    Label(model.t("homeSendTitle", fallback: "Send"), systemImage: "arrow.up.doc")
                        .tag(MacTab.send)
                    Label(model.t("homeReceiveTitle", fallback: "Receive"), systemImage: "arrow.down.doc")
                        .tag(MacTab.receive)
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)

                Divider()
                Text(model.t("homeFooter", fallback: "End-to-end encrypted. No account, no email, no phone number."))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(.ultraThinMaterial)
            .navigationSplitViewColumnWidth(min: 185, ideal: 210, max: 250)
        } detail: {
            VStack(spacing: 0) {
                if let banner = model.transientBanner {
                    HStack(spacing: 10) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(banner)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(model.t("cancel", fallback: "Cancel")) {
                            model.transientBanner = nil
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial)
                }

                Group {
                    switch model.selectedTab {
                    case .send:
                        SendView(model: model)
                    case .receive:
                        ReceiveView(model: model)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.thinMaterial)
            }
            .onChange(of: model.transientBanner) { _, newBanner in
                guard let newBanner, !newBanner.isEmpty else { return }
                AccessibilityNotification.Announcement(newBanner).post()
            }
        }
        .onAppear {
            let opener = openWindow
            appDelegate?.setMainWindowOpener {
                opener(id: "main")
            }
        }
    }
}

struct MacMenuBarContent: View {
    @Bindable var model: MacAppModel
    let appDelegate: TotalDropAppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Section {
            Text(
                model.phase.isBusy
                    ? model.menuBarStatusTitle
                    : model.t("appTagline", fallback: "Any file, to anyone, anywhere.")
            )
        }

        Button(model.t("sendTitle", fallback: "Send files")) {
            model.selectedTab = .send
            model.sendTextMode = false
            openWindow(id: "main")
            NSApplication.shared.activate()
        }
        .keyboardShortcut("s", modifiers: [.command, .shift])

        Button(model.t("sendClipboard", fallback: "Send clipboard")) {
            model.loadClipboardIntoSendText()
            openWindow(id: "main")
            NSApplication.shared.activate()
        }

        Button(model.t("receiveTitle", fallback: "Receive files")) {
            model.selectedTab = .receive
            openWindow(id: "main")
            NSApplication.shared.activate()
        }
        .keyboardShortcut("r", modifiers: [.command, .shift])

        if model.phase.isBusy {
            Divider()
            Button(model.t("stop", fallback: "Stop"), role: .destructive) {
                model.stopActiveTransfer()
            }
        }

        Divider()
        SettingsLink {
            Text(model.t("settings", fallback: "Settings"))
        }
        Divider()
        Button(model.t("quitTotalDrop", fallback: "Quit TotalDrop")) {
            appDelegate.attachWithoutIngest(model: model)
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}

struct MacSettingsView: View {
    @Bindable var model: MacAppModel
    @State private var rendezvousDraft: String = ""
    @State private var relayDraft: String = ""
    @State private var stunDraft: String = ""
    @State private var selectedLanguageTag: String = ""
    @State private var isPrivacyConfirmPresented: Bool = false

    private static let systemLanguageSentinel = "__system__"

    var body: some View {
        Form {
            Section(model.t("settings", fallback: "Settings")) {
                Picker(
                    selection: $selectedLanguageTag
                ) {
                    Text(systemDefaultLanguageLabel)
                        .tag(Self.systemLanguageSentinel)
                    Divider()
                    ForEach(model.supportedLocales) { locale in
                        Text(locale.autonym)
                            .tag(locale.tag)
                    }
                } label: {
                    Label(activeLocaleAutonym, systemImage: "globe")
                }
                .onChange(of: selectedLanguageTag) { _, newValue in
                    let override = newValue == Self.systemLanguageSentinel ? nil : newValue
                    if override != model.preferredLanguageOverride {
                        model.setLanguageOverride(override)
                    }
                }

                if model.l10n.isDraft {
                    Label(
                        model.t(
                            "draftTranslation",
                            fallback: "This translation is being reviewed. Help improve it on GitHub."
                        ),
                        systemImage: "info.circle"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(model.destinationDisplayPath)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    HStack {
                        Button {
                            model.chooseDestinationFolderWithPanel()
                        } label: {
                            Label(model.t("chooseFolder", fallback: "Choose folder"), systemImage: "folder")
                        }
                        Button(model.t("settingsServerReset", fallback: "Use the default")) {
                            model.resetDestinationToDefault()
                        }
                    }
                }

                Toggle(
                    model.t("launchAtLogin", fallback: "Launch at login"),
                    isOn: Binding(
                        get: { model.launchAtLoginStatus.isRegistered },
                        set: { newValue in
                            _ = model.setLaunchAtLogin(newValue)
                        }
                    )
                )
                Text(
                    model.t(
                        "launchAtLoginHint",
                        fallback: "Open TotalDrop automatically when you sign in."
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                if model.launchAtLoginStatus == .requiresApproval {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(
                            model.t(
                                "launchAtLoginNeedsApproval",
                                fallback: "Allow TotalDrop in System Settings > Login Items to start when you sign in."
                            ),
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        Button(model.t("openLoginItemsSettings", fallback: "Open Login Items")) {
                            model.openLaunchAtLoginSettings()
                        }
                        .controlSize(.small)
                    }
                }
                if let loginErr = model.launchAtLoginErrorMessage {
                    Label(loginErr, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section(model.t("settingsServer", fallback: "Rendezvous server")) {
                LabeledContent(model.t("settingsServer", fallback: "Rendezvous server")) {
                    TextField(
                        "",
                        text: $rendezvousDraft,
                        prompt: Text(MacSettingsSnapshot.defaultRendezvousServer)
                    )
                    .labelsHidden()
                    .autocorrectionDisabled(true)
                    .environment(\.layoutDirection, .leftToRight)
                    .accessibilityLabel(model.t("settingsServer", fallback: "Rendezvous server"))
                }

                LabeledContent(model.t("settingsRelayServer", fallback: "Relay server")) {
                    TextField(
                        "",
                        text: $relayDraft,
                        prompt: Text(MacSettingsSnapshot.defaultRelayServer)
                    )
                    .labelsHidden()
                    .autocorrectionDisabled(true)
                    .environment(\.layoutDirection, .leftToRight)
                    .accessibilityLabel(model.t("settingsRelayServer", fallback: "Relay server"))
                }

                LabeledContent(model.t("settingsStunServer", fallback: "STUN server")) {
                    TextField(
                        "",
                        text: $stunDraft,
                        prompt: Text(MacSettingsSnapshot.defaultStunServer)
                    )
                    .labelsHidden()
                    .autocorrectionDisabled(true)
                    .environment(\.layoutDirection, .leftToRight)
                    .accessibilityLabel(model.t("settingsStunServer", fallback: "STUN server"))
                }

                Text(
                    model.t(
                        "settingsServerHelp",
                        fallback: "Helps two devices with the same code find each other. It never sees your files or keys."
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                if let errorMsg = model.settingsErrorMessage {
                    Label(errorMsg, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    Button(model.t("settingsSave", fallback: "Save")) {
                        _ = model.saveServerSettings(
                            rendezvous: rendezvousDraft,
                            relay: relayDraft,
                            stun: stunDraft
                        )
                    }
                    .buttonStyle(.borderedProminent)

                    Button(model.t("settingsServerReset", fallback: "Use the default")) {
                        model.resetServersToDefaults()
                        syncDraftsFromModel()
                    }
                }
            }

            Section(model.t("settingsPrivacy", fallback: "Privacy")) {
                Toggle(
                    model.t("privacyMode", fallback: "Hide my address from the other device"),
                    isOn: Binding(
                        get: { model.privacyMode },
                        set: { newValue in
                            if newValue && !model.privacyMode {
                                isPrivacyConfirmPresented = true
                            } else {
                                _ = model.setPrivacyMode(false)
                            }
                        }
                    )
                )
                Text(
                    model.t(
                        "privacyModeHint",
                        fallback: "Privacy mode: everything goes through the relay, so the other device never learns your IP address."
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                Text(
                    model.t(
                        "settingsPrivacyBody",
                        fallback: "Files go directly between the devices when they can, otherwise through the relay; they are encrypted end to end either way."
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Section(model.t("settingsAbout", fallback: "About")) {
                HStack(alignment: .top, spacing: 12) {
                    BeamDropMarkView(state: .resting, size: 32)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("TotalDrop")
                            .font(.headline)
                        Text(model.appVersionLabel)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        Text(
                            model.t(
                                "settingsAboutBody",
                                fallback: "TotalDrop is free and open source, funded by donations. Licensed GPL-3.0-or-later."
                            )
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        Text(
                            model.t(
                                "settingsWordsEnglish",
                                fallback: "Codes and verification words are in English in every language, so two devices set to different languages show the same words."
                            )
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 520)
        .onAppear {
            syncDraftsFromModel()
            model.refreshLaunchAtLoginStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshLaunchAtLoginStatus()
        }
        .alert(
            model.t("privacyModeConfirmTitle", fallback: "Turn on privacy mode?"),
            isPresented: $isPrivacyConfirmPresented
        ) {
            Button(model.t("cancel", fallback: "Cancel"), role: .cancel) {}
            Button(model.t("privacyModeTurnOn", fallback: "Turn on")) {
                _ = model.setPrivacyMode(true)
            }
        } message: {
            Text(
                model.t(
                    "privacyModeConfirmBody",
                    fallback: "Transfers will be slower, because nothing goes directly between the devices."
                )
            )
        }
    }

    private var activeLocaleAutonym: String {
        model.supportedLocales.first(where: { $0.tag == model.localeTag })?.autonym
            ?? model.localeTag
    }

    private var systemDefaultLanguageLabel: String {
        let code = Locale.preferredLanguages.first ?? "en"
        let display = Locale.current.localizedString(forIdentifier: code) ?? code
        return "\(model.t("settingsServerReset", fallback: "Use the default")) (\(display))"
    }

    private func syncDraftsFromModel() {
        rendezvousDraft = model.rendezvousServer
        relayDraft = model.relayServer
        stunDraft = model.stunServer
        selectedLanguageTag = model.preferredLanguageOverride ?? Self.systemLanguageSentinel
    }
}
