// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Darwin
import Foundation
import UserNotifications

/// Structured outcome when consuming a single-use Finder Share handoff file.
public enum MacHandoffConsumeResult: Equatable, Sendable {
    case envelope(String)
    case empty
    case permissionDenied(path: String)
}

/// Atomic `0600` file-based handoff channel between `FinderShareExtension.appex`,
/// macOS Services, and `TotalDropMac`.
///
/// Prefers the shared App Group container (`group.app.totaldrop.mac`) when authorized
/// by an embedded provisioning profile (avoiding macOS 14+ App Data prompts), and
/// falls back to per-user Application Support plus the extension container path with
/// explicit `EPERM`/`EACCES` error reporting if macOS App Data consent is denied.
public final class MacHandoffStore: @unchecked Sendable {
    public static let appGroupSuiteName = "group.app.totaldrop.mac"
    public static let envelopeKey = "pendingFinderHandoffEnvelope"
    public static let legacyURLsKey = "pendingFinderShareURLs"
    public static let legacySkippedKey = "pendingFinderSkippedCount"
    /// Hard upper bound matching Rust `MAX_HANDOFF_BYTES` (`2 MiB`).
    public static let maxEnvelopeBytes: Int = 2_097_152

    private let fileURL: URL
    private let candidateReadURLs: [URL]
    private let appGroupSuite: String?
    private let lock = NSLock()

    public init(
        fileURL: URL = MacHandoffStore.defaultHandoffFileURL(),
        appGroupSuite: String? = nil,
        fallbackURLs: [URL]? = nil
    ) {
        self.fileURL = fileURL
        if let fallbackURLs {
            self.candidateReadURLs = [fileURL] + fallbackURLs
        } else if fileURL == Self.defaultHandoffFileURL() {
            var urls: [URL] = []
            if let appGroupURL = Self.appGroupHandoffFileURL(suiteName: appGroupSuite ?? Self.appGroupSuiteName) {
                urls.append(appGroupURL)
            }
            urls.append(fileURL)
            urls.append(Self.shareExtensionHandoffFileURL())
            self.candidateReadURLs = urls
        } else {
            self.candidateReadURLs = [fileURL]
        }
        self.appGroupSuite = appGroupSuite
    }

    /// App Group shared container handoff path (`group.app.totaldrop.mac/TotalDrop/handoff.json`)
    /// when both app and extension carry an authorized provisioning profile.
    public static func appGroupHandoffFileURL(suiteName: String = MacHandoffStore.appGroupSuiteName) -> URL? {
        guard let groupRoot = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: suiteName) else {
            return nil
        }
        return groupRoot
            .appendingPathComponent("TotalDrop", isDirectory: true)
            .appendingPathComponent("handoff.json", isDirectory: false)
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

    /// Sandboxed `FinderShareExtension.appex` container handoff path read by the unsandboxed host app
    /// when no App Group provisioning profile is embedded.
    public static func shareExtensionHandoffFileURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(
                "Library/Containers/app.totaldrop.mac.FinderShareExtension/Data/Library/Application Support/TotalDrop/handoff.json",
                isDirectory: false
            )
    }

    /// Writes a Rust-encoded handoff envelope atomically with `0700` directory and
    /// owner-only `0600` file permissions using `O_NOFOLLOW` + POSIX `rename(2)`.
    @discardableResult
    public func writeEnvelope(_ envelopeJSON: String) -> Bool {
        lock.withLock {
            let data = Data(envelopeJSON.utf8)
            guard !data.isEmpty, data.count <= Self.maxEnvelopeBytes else {
                return false
            }

            let fm = FileManager.default
            let dir = fileURL.deletingLastPathComponent()
            var dirStat = stat()
            if Darwin.lstat(dir.path, &dirStat) == 0 {
                guard (dirStat.st_mode & S_IFMT) == S_IFDIR else {
                    return false
                }
                _ = Darwin.chmod(dir.path, mode_t(0o700))
            } else {
                do {
                    try fm.createDirectory(
                        at: dir,
                        withIntermediateDirectories: true,
                        attributes: [.posixPermissions: 0o700]
                    )
                } catch {
                    return false
                }
                guard Darwin.lstat(dir.path, &dirStat) == 0,
                      (dirStat.st_mode & S_IFMT) == S_IFDIR
                else {
                    return false
                }
                _ = Darwin.chmod(dir.path, mode_t(0o700))
            }

            let tmpURL = dir.appendingPathComponent(".handoff-\(UUID().uuidString).tmp", isDirectory: false)
            let fd = Darwin.open(tmpURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
            guard fd >= 0 else {
                return false
            }

            _ = Darwin.fchmod(fd, mode_t(0o600))
            var written = 0
            let writeOK = data.withUnsafeBytes { rawBuf -> Bool in
                guard let basePtr = rawBuf.baseAddress else { return false }
                while written < rawBuf.count {
                    let n = Darwin.write(fd, basePtr.advanced(by: written), rawBuf.count - written)
                    if n > 0 {
                        written += n
                    } else if n < 0 && Darwin.errno == EINTR {
                        continue
                    } else {
                        return false
                    }
                }
                return true
            }
            let closeOK = Darwin.close(fd) == 0
            guard writeOK && closeOK else {
                _ = Darwin.unlink(tmpURL.path)
                return false
            }

            if Darwin.rename(tmpURL.path, fileURL.path) != 0 {
                _ = Darwin.unlink(tmpURL.path)
                return false
            }
            return true
        }
    }

    /// Consumes and deletes the pending handoff envelope atomically (single-use anti-replay),
    /// returning `.permissionDenied` if macOS App Data protection refuses access.
    public func consumeEnvelopeDetailed() -> MacHandoffConsumeResult {
        consumeEnvelopeDetailed(afterClaimForTesting: {})
    }

    /// Internal testing hook invoked immediately after atomically claiming the pending
    /// handoff file and before opening/unlinking it. Runs while `lock` is held, so
    /// callers must not re-enter the same `MacHandoffStore` instance from the hook.
    internal func consumeEnvelopeDetailed(
        afterClaimForTesting: () -> Void
    ) -> MacHandoffConsumeResult {
        lock.withLock {
            var deniedPath: String?
            for candidate in candidateReadURLs {
                switch Self.consumeFileBounded(at: candidate, afterClaimForTesting: afterClaimForTesting) {
                case .envelope(let text):
                    return .envelope(text)
                case .permissionDenied(let path):
                    if deniedPath == nil {
                        deniedPath = path
                    }
                case .empty:
                    continue
                }
            }
            if let deniedPath {
                return .permissionDenied(path: deniedPath)
            }
            return .empty
        }
    }

    /// Consumes and deletes the pending handoff envelope atomically (single-use anti-replay)
    /// using atomic rename claim, `O_NOFOLLOW`, `fstat` regular-file + `2 MiB` size cap, and bounded reads.
    public func consumeEnvelope() -> String? {
        if case .envelope(let text) = consumeEnvelopeDetailed() {
            return text
        }
        return nil
    }

    private static func consumeFileBounded(
        at url: URL,
        afterClaimForTesting: () -> Void
    ) -> MacHandoffConsumeResult {
        let path = url.path
        let claimedURL = url
            .deletingLastPathComponent()
            .appendingPathComponent(".handoff-claimed-\(UUID().uuidString).tmp", isDirectory: false)
        let claimedPath = claimedURL.path

        // Single-use anti-replay + cross-process race safety: atomically claim the
        // pending handoff file before opening it so a newer envelope published by
        // FinderShareExtension at `path` is never unlinked or overwritten.
        if Darwin.rename(path, claimedPath) != 0 {
            let err = Darwin.errno
            if err == EPERM || err == EACCES {
                return .permissionDenied(path: path)
            }
            return .empty
        }

        afterClaimForTesting()

        let fd = Darwin.open(claimedPath, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 {
            let err = Darwin.errno
            if err == ELOOP {
                // Remove symlink placed at the handoff path without following it.
                _ = Darwin.unlink(claimedPath)
                return .empty
            }
            if err == EPERM || err == EACCES {
                // Atomically restore the unreadable entry only if no newer envelope
                // has been published at `path` in the meantime.
                if Darwin.renamex_np(claimedPath, path, UInt32(RENAME_EXCL)) != 0,
                   Darwin.errno == EEXIST
                {
                    if Darwin.unlink(claimedPath) != 0,
                       Darwin.errno == EPERM || Darwin.errno == EISDIR
                    {
                        _ = Darwin.rmdir(claimedPath)
                    }
                }
                return .permissionDenied(path: path)
            }
            _ = Darwin.unlink(claimedPath)
            return .empty
        }
        defer {
            _ = Darwin.close(fd)
        }

        var st = stat()
        let fstatOK = Darwin.fstat(fd, &st) == 0
        guard fstatOK,
              (st.st_mode & S_IFMT) == S_IFREG
        else {
            if fstatOK && (st.st_mode & S_IFMT) == S_IFDIR {
                if Darwin.rmdir(claimedPath) != 0 {
                    _ = Darwin.renamex_np(claimedPath, path, UInt32(RENAME_EXCL))
                }
            } else {
                _ = Darwin.unlink(claimedPath)
            }
            return .empty
        }

        if Darwin.unlink(claimedPath) != 0 {
            let err = Darwin.errno
            if err == EPERM || err == EACCES {
                return .permissionDenied(path: path)
            }
            return .empty
        }

        guard st.st_size > 0,
              st.st_size <= Int64(maxEnvelopeBytes)
        else {
            return .empty
        }

        var data = Data()
        data.reserveCapacity(min(Int(st.st_size), maxEnvelopeBytes))
        var chunk = [UInt8](repeating: 0, count: 16_384)
        while true {
            let n: Int = chunk.withUnsafeMutableBytes { buf in
                guard let basePtr = buf.baseAddress else { return -1 }
                return Darwin.read(fd, basePtr, buf.count)
            }
            if n > 0 {
                if data.count + n > maxEnvelopeBytes {
                    return .empty
                }
                data.append(contentsOf: chunk[0..<n])
            } else if n == 0 {
                break
            } else if Darwin.errno == EINTR {
                continue
            } else {
                return .empty
            }
        }

        guard !data.isEmpty,
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty
        else {
            return .empty
        }
        return .envelope(text)
    }

    /// Consumes any legacy M1 `pendingFinderShareURLs` entries when an explicit App Group suite is configured.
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
        filesFailed: UInt64 = 0,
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
            filesFailed: filesFailed,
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

        let identifier = plan.identifier
        let title = plan.title
        let body = plan.body
        let center = UNUserNotificationCenter.current()
        if !authorizationRequested {
            authorizationRequested = true
            center.requestAuthorization(options: [.alert, .sound]) { @Sendable granted, _ in
                guard granted else { return }
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = body
                content.sound = .default
                let request = UNNotificationRequest(
                    identifier: identifier,
                    content: content,
                    trigger: nil
                )
                UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
            }
        } else {
            center.getNotificationSettings { @Sendable settings in
                switch settings.authorizationStatus {
                case .authorized, .provisional, .ephemeral:
                    let content = UNMutableNotificationContent()
                    content.title = title
                    content.body = body
                    content.sound = .default
                    let request = UNNotificationRequest(
                        identifier: identifier,
                        content: content,
                        trigger: nil
                    )
                    UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
                default:
                    break
                }
            }
        }
        return plan
    }
}

/// macOS Services provider (`NSServices` in `Info.plist`) enabling right-click
/// "Send with TotalDrop" in Finder and selected text in any macOS app.
@MainActor
public final class TotalDropServicesProvider: NSObject {
    private enum PendingItem {
        case files([URL])
        case text(String)
    }

    private weak var model: MacAppModel?
    private var pendingItems: [PendingItem] = []
    private var onShowMainWindow: (@MainActor () -> Void)?
    private let activateApp: @MainActor () -> Void

    public init(
        model: MacAppModel?,
        activateApp: @escaping @MainActor () -> Void = { NSApplication.shared.activate() }
    ) {
        self.model = model
        self.activateApp = activateApp
        super.init()
    }

    public func setShowMainWindowHandler(_ handler: (@MainActor () -> Void)?) {
        onShowMainWindow = handler
    }

    public func attach(model: MacAppModel, drainPending: Bool = true) {
        self.model = model
        guard drainPending, !pendingItems.isEmpty else { return }
        let queued = pendingItems
        pendingItems.removeAll()
        for item in queued {
            switch item {
            case .files(let urls):
                model.handleExternalFileURLs(urls, verifyOnDisk: true)
            case .text(let rawText):
                model.handleExternalSharedText(rawText)
            }
        }
        presentMainWindow()
    }

    private func presentMainWindow() {
        onShowMainWindow?()
        activateApp()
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
        if let model {
            model.handleExternalFileURLs(urls, verifyOnDisk: true)
            presentMainWindow()
        } else {
            pendingItems.append(.files(urls))
        }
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
        if let model {
            model.handleExternalSharedText(rawText)
            presentMainWindow()
        } else {
            pendingItems.append(.text(rawText))
        }
    }
}

/// Native macOS `NSApplicationDelegate` coordinating Dock drops, Finder Services,
/// handoff consumption, and Rust-enforced graceful quit confirmation.
@MainActor
public final class TotalDropAppDelegate: NSObject, NSApplicationDelegate {
    private var servicesProvider: TotalDropServicesProvider?
    private weak var model: MacAppModel?
    private var pendingLaunchURLs: [URL] = []
    private var openWindowHandler: (@MainActor () -> Void)?
    private var activateAppHandler: @MainActor () -> Void = { NSApplication.shared.activate() }

    public func setMainWindowOpener(_ handler: (@MainActor () -> Void)?) {
        openWindowHandler = handler
        ensureServicesProvider().setShowMainWindowHandler { [weak self] in
            self?.showMainWindow()
        }
    }

    public func setActivateAppHandlerForTesting(_ handler: @escaping @MainActor () -> Void) {
        activateAppHandler = handler
        ensureServicesProvider().setShowMainWindowHandler { [weak self] in
            self?.showMainWindow()
        }
    }

    public func showMainWindow() {
        let isAppBundle = Bundle.main.bundleURL.pathExtension.lowercased() == "app"
        if isAppBundle,
           let existing = NSApplication.shared.windows.first(where: {
               $0.identifier?.rawValue == "main" || ($0.canBecomeMain && $0.level == .normal)
           })
        {
            if existing.isMiniaturized {
                existing.deminiaturize(nil)
            }
            existing.makeKeyAndOrderFront(nil)
        } else if let openWindowHandler {
            openWindowHandler()
        } else if let existing = NSApplication.shared.windows.first(where: { $0.canBecomeMain && !$0.isMiniaturized }) {
            existing.makeKeyAndOrderFront(nil)
        } else if let minimized = NSApplication.shared.windows.first(where: { $0.canBecomeMain }) {
            minimized.deminiaturize(nil)
            minimized.makeKeyAndOrderFront(nil)
        }
        activateAppHandler()
    }

    private func ensureServicesProvider() -> TotalDropServicesProvider {
        if let existing = servicesProvider {
            return existing
        }
        let created = TotalDropServicesProvider(
            model: model,
            activateApp: { [weak self] in
                self?.activateAppHandler()
            }
        )
        created.setShowMainWindowHandler { [weak self] in
            self?.showMainWindow()
        }
        servicesProvider = created
        return created
    }

    public func attach(model: MacAppModel) {
        self.model = model
        if !pendingLaunchURLs.isEmpty {
            let queued = pendingLaunchURLs
            pendingLaunchURLs.removeAll()
            routeOpenedURLs(queued)
        }
        ensureServicesProvider().attach(model: model, drainPending: true)
        model.ingestPendingFinderShareHandoff()
    }

    public func attachWithoutIngest(model: MacAppModel) {
        self.model = model
        ensureServicesProvider().attach(model: model, drainPending: false)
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
        guard let model else { return .terminateNow }
        let policy = model.evaluateLifecyclePolicy()
        guard policy.confirmOnQuit else {
            model.stopActiveTransfer()
            if model.hasPendingTeardowns {
                Task { @MainActor in
                    await model.awaitPendingTeardowns()
                    sender.reply(toApplicationShouldTerminate: true)
                }
                return .terminateLater
            }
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
            Task { @MainActor in
                await model.awaitPendingTeardowns()
                NSApplication.shared.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        return .terminateCancel
    }

    private func routeOpenedURLs(_ urls: [URL]) {
        guard let model else { return }
        let fileURLs = urls.filter(\.isFileURL)
        let otherURLs = urls.filter { !$0.isFileURL }

        if !fileURLs.isEmpty {
            model.handleExternalFileURLs(fileURLs, verifyOnDisk: true)
            showMainWindow()
        }
        for url in otherURLs {
            model.handleIncomingURL(url)
            showMainWindow()
        }
    }
}
