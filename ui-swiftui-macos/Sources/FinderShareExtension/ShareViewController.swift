// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CTotalDropMacFFI
import Darwin
import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

private struct ShareExtensionBundlePayload: Decodable, Sendable {
    let locale: String
    let isRtl: Bool
    let strings: [String: String]

    enum CodingKeys: String, CodingKey {
        case locale
        case isRtl
        case strings
    }
}

private struct ShareExtensionEncodedHandoff: Decodable, Sendable {
    let ok: Bool
    let envelopeJson: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case envelopeJson = "envelope_json"
    }
}

/// Minimal Rust FFI loader used inside `FinderShareExtension.appex` so 35-language
/// localization and bounded handoff encoding stay strictly in Rust.
private enum ShareExtensionRustBridge {
    static func loadL10nBundle() -> ShareExtensionBundlePayload {
        let langs = Locale.preferredLanguages.isEmpty ? ["en"] : Locale.preferredLanguages
        let langsJSON = (try? JSONEncoder().encode(langs)).flatMap { String(data: $0, encoding: .utf8) }
            ?? "[\"en\"]"
        let numericLocale = Locale.current.identifier
        let raw = langsJSON.withCString { langsPtr in
            numericLocale.withCString { numPtr in
                takeRustString(totaldrop_mac_ui_bundle_json(langsPtr, numPtr))
            }
        }
        if let raw,
           let data = raw.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(ShareExtensionBundlePayload.self, from: data)
        {
            return decoded
        }
        return ShareExtensionBundlePayload(locale: "en", isRtl: false, strings: [:])
    }

    static func encodeHandoff(
        kind: String,
        items: [String],
        text: String?,
        nowUnixSecs: UInt64
    ) -> String? {
        let itemsJSON = items.isEmpty
            ? nil
            : (try? JSONEncoder().encode(items)).flatMap { String(data: $0, encoding: .utf8) }
        let textBytes = text.map { Array($0.utf8) } ?? []
        let raw = kind.withCString { kindPtr in
            withOptionalCString(itemsJSON) { itemsPtr in
                textBytes.withUnsafeBufferPointer { textBuf in
                    if let base = textBuf.baseAddress, !textBuf.isEmpty {
                        return base.withMemoryRebound(to: CChar.self, capacity: textBuf.count) { textPtr in
                            takeRustString(
                                totaldrop_mac_encode_handoff_json(
                                    kindPtr,
                                    itemsPtr,
                                    textPtr,
                                    UInt64(textBuf.count),
                                    nil,
                                    nowUnixSecs
                                )
                            )
                        }
                    }
                    return takeRustString(
                        totaldrop_mac_encode_handoff_json(
                            kindPtr,
                            itemsPtr,
                            nil,
                            0,
                            nil,
                            nowUnixSecs
                        )
                    )
                }
            }
        }
        guard let raw,
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(ShareExtensionEncodedHandoff.self, from: data),
              decoded.ok
        else {
            return nil
        }
        return decoded.envelopeJson
    }

    private static func takeRustString(_ ptr: UnsafeMutablePointer<CChar>?) -> String? {
        guard let ptr else { return nil }
        defer { totaldrop_mac_string_free(ptr) }
        return String(cString: ptr)
    }

    private static func withOptionalCString<R>(_ value: String?, _ body: (UnsafePointer<CChar>?) -> R) -> R {
        guard let value else { return body(nil) }
        return value.withCString(body)
    }
}

@Observable
@MainActor
private final class FinderShareSheetState {
    var fileURLs: [URL] = []
    var sharedText: String?
    var isLoading: Bool = true
    var errorMessage: String?

    var canHandOff: Bool {
        !isLoading && (!fileURLs.isEmpty || (sharedText?.isEmpty == false))
    }
}

/// Native macOS Finder Share Extension & Quick Action view controller (`NSExtensionPrincipalClass`).
///
/// Collects `public.file-url` or `public.plain-text` attachments selected in Finder
/// or any macOS app, delegates bounded envelope encoding strictly to Rust
/// (`totaldrop_mac_encode_handoff_json`), writes atomically (`0600`) to the
/// per-user handoff file (plus App Group fallback), and launches `TotalDrop.app`.
@objc(TotalDropShareViewController)
@MainActor
public final class ShareViewController: NSViewController {
    private let l10n = ShareExtensionRustBridge.loadL10nBundle()
    private let sheetState = FinderShareSheetState()

    override public var nibName: NSNib.Name? {
        nil
    }

    override public func loadView() {
        let container = NSHostingView(
            rootView: FinderShareSheetView(
                state: sheetState,
                l10n: l10n,
                onSend: { [weak self] in self?.confirmAndHandOff() },
                onCancel: { [weak self] in self?.cancelExtension() }
            )
            .environment(\.layoutDirection, l10n.isRtl ? .rightToLeft : .leftToRight)
        )
        container.frame = NSRect(x: 0, y: 0, width: 420, height: 220)
        self.view = container
    }

    override public func viewDidLoad() {
        super.viewDidLoad()
        Task { @MainActor in
            await extractSharedItems()
        }
    }

    private func extractSharedItems() async {
        defer { sheetState.isLoading = false }
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else { return }

        var collectedURLs: [URL] = []
        var collectedTexts: [String] = []

        for item in items {
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    if let url = await Self.loadFileURL(from: provider) {
                        collectedURLs.append(url)
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let text = await Self.loadPlainText(from: provider), !text.isEmpty {
                        collectedTexts.append(text)
                    }
                }
            }
        }

        sheetState.fileURLs = collectedURLs
        if collectedURLs.isEmpty && !collectedTexts.isEmpty {
            sheetState.sharedText = collectedTexts.joined(separator: "\n")
        }
    }

    private static func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { @Sendable item, _ in
                if let url = item as? URL, url.isFileURL {
                    continuation.resume(returning: url)
                } else if let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil),
                          url.isFileURL
                {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func loadPlainText(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { @Sendable item, _ in
                if let text = item as? String {
                    continuation.resume(returning: text)
                } else if let data = item as? Data,
                          let text = String(data: data, encoding: .utf8)
                {
                    continuation.resume(returning: text)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func confirmAndHandOff() {
        sheetState.errorMessage = nil
        let now = UInt64(max(0, Date().timeIntervalSince1970))
        let envelope: String?
        if !sheetState.fileURLs.isEmpty {
            envelope = ShareExtensionRustBridge.encodeHandoff(
                kind: "files",
                items: sheetState.fileURLs.map(\.absoluteString),
                text: nil,
                nowUnixSecs: now
            )
        } else if let text = sheetState.sharedText, !text.isEmpty {
            envelope = ShareExtensionRustBridge.encodeHandoff(
                kind: "text",
                items: [],
                text: text,
                nowUnixSecs: now
            )
        } else {
            envelope = nil
        }

        let failureMessage = l10n.strings["sendAddFailed"] ?? "The files could not be added."
        guard let envelope, let writtenURL = Self.writeHandoffEnvelopeReturningURL(envelope) else {
            sheetState.errorMessage = failureMessage
            return
        }
        guard let launchURL = URL(string: "totaldrop://share-handoff"),
              NSWorkspace.shared.open(launchURL)
        else {
            _ = Darwin.unlink(writtenURL.path)
            sheetState.errorMessage = failureMessage
            return
        }
        extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
    }

    /// Hard upper bound matching Rust `MAX_HANDOFF_BYTES` (`2 MiB`).
    private static let maxEnvelopeBytes: Int = 2_097_152

    /// Writes `envelopeJSON` atomically to the shared App Group container only when
    /// it exists and is writable; otherwise falls back to the extension's own
    /// Application Support directory (`shareExtensionHandoffFileURL()` on the host).
    static func writeHandoffEnvelope(
        _ envelopeJSON: String,
        groupContainerURL: URL? = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.app.totaldrop.mac"),
        appSupportURL: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    ) -> Bool {
        writeHandoffEnvelopeReturningURL(
            envelopeJSON,
            groupContainerURL: groupContainerURL,
            appSupportURL: appSupportURL
        ) != nil
    }

    static func writeHandoffEnvelopeReturningURL(
        _ envelopeJSON: String,
        groupContainerURL: URL? = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.app.totaldrop.mac"),
        appSupportURL: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    ) -> URL? {
        let data = Data(envelopeJSON.utf8)
        guard !data.isEmpty, data.count <= maxEnvelopeBytes else { return nil }

        let fm = FileManager.default
        let fallbackBase = appSupportURL
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)

        var candidates: [URL] = []
        if let groupContainerURL {
            var groupStat = stat()
            if Darwin.lstat(groupContainerURL.path, &groupStat) == 0,
               (groupStat.st_mode & S_IFMT) == S_IFDIR,
               Darwin.access(groupContainerURL.path, W_OK | X_OK) == 0
            {
                candidates.append(groupContainerURL)
            }
        }
        candidates.append(fallbackBase)

        for base in candidates {
            if let target = writeEnvelopeData(data, under: base, fileManager: fm) {
                return target
            }
        }
        return nil
    }

    private static func writeEnvelopeData(_ data: Data, under base: URL, fileManager fm: FileManager) -> URL? {
        let dir = base.appendingPathComponent("TotalDrop", isDirectory: true)
        let target = dir.appendingPathComponent("handoff.json", isDirectory: false)

        var dirStat = stat()
        if Darwin.lstat(dir.path, &dirStat) == 0 {
            guard (dirStat.st_mode & S_IFMT) == S_IFDIR else { return nil }
            _ = Darwin.chmod(dir.path, mode_t(0o700))
        } else {
            do {
                try fm.createDirectory(
                    at: dir,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch {
                return nil
            }
            guard Darwin.lstat(dir.path, &dirStat) == 0,
                  (dirStat.st_mode & S_IFMT) == S_IFDIR
            else {
                return nil
            }
            _ = Darwin.chmod(dir.path, mode_t(0o700))
        }

        let tmp = dir.appendingPathComponent(".handoff-\(UUID().uuidString).tmp", isDirectory: false)
        let fd = Darwin.open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else { return nil }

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
            _ = Darwin.unlink(tmp.path)
            return nil
        }
        if Darwin.rename(tmp.path, target.path) != 0 {
            _ = Darwin.unlink(tmp.path)
            return nil
        }
        return target
    }

    private func cancelExtension() {
        let cancelError = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
        extensionContext?.cancelRequest(withError: cancelError)
    }
}

private struct FinderShareSheetView: View {
    let state: FinderShareSheetState
    let l10n: ShareExtensionBundlePayload
    let onSend: @MainActor () -> Void
    let onCancel: @MainActor () -> Void

    private func t(_ key: String, fallback: String) -> String {
        l10n.strings[key] ?? fallback
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.up.arrow.down.circle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("sendTitle", fallback: "Send files"))
                        .font(.headline)
                    Text(t("appTagline", fallback: "Any file, to anyone, anywhere."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Text(t("homeFooter", fallback: "End-to-end encrypted. No account, no email, no phone number."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let errorMessage = state.errorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()

            HStack {
                Button(t("cancel", fallback: "Cancel"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(t("homeSendTitle", fallback: "Send"), action: onSend)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!state.canHandOff)
            }
        }
        .padding(20)
        .background(.regularMaterial)
    }
}
