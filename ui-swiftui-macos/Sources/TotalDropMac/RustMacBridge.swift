// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import CTotalDropMacFFI
import Foundation

/// Version metadata returned by `totaldrop_mac_version_json`.
public struct RustVersionInfo: Codable, Equatable, Sendable {
    public let ok: Bool
    public let appVersion: String
    public let coreVersion: String
    public let bundleVersion: String

    enum CodingKeys: String, CodingKey {
        case ok
        case appVersion = "app_version"
        case coreVersion = "core_version"
        case bundleVersion = "bundle_version"
    }
}

/// Negotiated 35-language localization bundle from `totaldrop-l10n`.
public struct RustUIBundle: Codable, Equatable, Sendable {
    public let locale: String
    public let isRtl: Bool
    public let isDraft: Bool
    public let versionLabel: String?
    public let maxTextBytes: UInt64?
    public let textTooLongMessage: String?
    public let strings: [String: String]

    public init(
        locale: String,
        isRtl: Bool,
        isDraft: Bool,
        versionLabel: String? = nil,
        maxTextBytes: UInt64? = nil,
        textTooLongMessage: String? = nil,
        strings: [String: String]
    ) {
        self.locale = locale
        self.isRtl = isRtl
        self.isDraft = isDraft
        self.versionLabel = versionLabel
        self.maxTextBytes = maxTextBytes
        self.textTooLongMessage = textTooLongMessage
        self.strings = strings
    }

    public func text(_ key: String, fallback: String) -> String {
        if let value = strings[key], !value.isEmpty {
            return value
        }
        return fallback
    }
}

/// Result of routing an incoming `totaldrop://` or Universal Link through Rust.
public struct RustHandleURLResult: Codable, Equatable, Sendable {
    public let ok: Bool
    public let outcome: String
    public let displayCode: String?
    public let canonicalCode: String?
    public let universalLink: String?
    public let message: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case outcome
        case displayCode = "display_code"
        case canonicalCode = "canonical_code"
        case universalLink = "universal_link"
        case message
    }
}

/// Normalized transfer code extracted from clipboard or QR payloads by Rust.
public struct RustExtractedCode: Codable, Equatable, Sendable {
    public let ok: Bool
    public let displayCode: String?
    public let canonicalCode: String?
    public let universalLink: String?
    public let schemeLink: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case displayCode = "display_code"
        case canonicalCode = "canonical_code"
        case universalLink = "universal_link"
        case schemeLink = "scheme_link"
    }
}

/// One validated local file or folder returned by Rust Finder URL validation.
public struct RustFinderItem: Codable, Equatable, Sendable {
    public let path: String
    public let normalizedName: String
    public let collisionKey: String
    public let isDirectory: Bool
    public let byteSize: UInt64

    enum CodingKeys: String, CodingKey {
        case path
        case normalizedName = "normalized_name"
        case collisionKey = "collision_key"
        case isDirectory = "is_directory"
        case byteSize = "byte_size"
    }
}

/// One rejected input entry from Rust Finder URL validation.
public struct RustFinderSkipped: Codable, Equatable, Sendable {
    public let rawUrl: String
    public let reason: String

    enum CodingKeys: String, CodingKey {
        case rawUrl = "raw_url"
        case reason
    }
}

/// Result batch from `totaldrop_mac_validate_finder_urls_json`.
public struct RustFinderBatch: Codable, Equatable, Sendable {
    public let ok: Bool
    public let busy: Bool
    public let accepted: [RustFinderItem]
    public let skipped: [RustFinderSkipped]
    public let totalBytes: UInt64?
    public let summaryText: String?
    public let notice: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case busy
        case accepted
        case skipped
        case totalBytes = "total_bytes"
        case summaryText = "summary_text"
        case notice
    }
}

/// Sanitized filename returned by `totaldrop_mac_sanitize_filename_json`.
public struct RustSanitizedFilename: Codable, Equatable, Sendable {
    public let ok: Bool
    public let sanitized: String
    public let hasHiddenControls: Bool

    enum CodingKeys: String, CodingKey {
        case ok
        case sanitized
        case hasHiddenControls = "has_hidden_controls"
    }
}

/// Sanitized display text returned by `totaldrop_mac_sanitize_text_json`.
public struct RustSanitizedText: Codable, Equatable, Sendable {
    public let ok: Bool
    public let displayText: String
    public let shortened: Bool
    public let hadHiddenControls: Bool

    enum CodingKeys: String, CodingKey {
        case ok
        case displayText = "display_text"
        case shortened
        case hadHiddenControls = "had_hidden_controls"
    }
}

/// Regional progress formatting returned by `totaldrop_mac_format_progress_json`.
public struct RustFormattedProgress: Codable, Equatable, Sendable {
    public let ok: Bool
    public let percentValue: Int
    public let percentText: String
    public let doneBytesText: String
    public let totalBytesText: String
    public let fractionText: String
    public let menuBarLabel: String

    enum CodingKeys: String, CodingKey {
        case ok
        case percentValue = "percent_value"
        case percentText = "percent_text"
        case doneBytesText = "done_bytes_text"
        case totalBytesText = "total_bytes_text"
        case fractionText = "fraction_text"
        case menuBarLabel = "menu_bar_label"
    }
}

/// Localized item-count and byte-size summary from `totaldrop_mac_format_selection_json`.
public struct RustFormattedSelection: Codable, Equatable, Sendable {
    public let ok: Bool
    public let summary: String
}

/// One canonical TotalDrop language descriptor returned by `totaldrop_mac_supported_locales_json`.
public struct RustLocaleDescriptor: Codable, Equatable, Identifiable, Sendable {
    public let tag: String
    public let autonym: String
    public let isRtl: Bool
    public let isDraft: Bool

    public var id: String { tag }

    enum CodingKeys: String, CodingKey {
        case tag
        case autonym
        case isRtl = "is_rtl"
        case isDraft = "is_draft"
    }
}

/// Response envelope from `totaldrop_mac_supported_locales_json`.
public struct RustSupportedLocales: Codable, Equatable, Sendable {
    public let ok: Bool
    public let locales: [RustLocaleDescriptor]
}

/// Result of validating network and privacy settings via `totaldrop_mac_validate_config_json`.
public struct RustConfigValidation: Codable, Equatable, Sendable {
    public let ok: Bool
    public let field: String?
    public let message: String?
}

/// Result of validating a receive destination folder via `totaldrop_mac_validate_destination_json`.
public struct RustDestinationValidation: Codable, Equatable, Sendable {
    public let ok: Bool
    public let normalizedPath: String?
    public let displayPath: String
    public let message: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case normalizedPath = "normalized_path"
        case displayPath = "display_path"
        case message
    }
}

/// Result of inspecting Send text via `totaldrop_mac_inspect_send_text_json`.
public struct RustSendTextCheck: Codable, Equatable, Sendable {
    public let ok: Bool
    public let byteLen: UInt64
    public let maxBytes: UInt64
    public let tooLong: Bool
    public let hasHiddenControls: Bool
    public let shortenedPreview: Bool
    public let tooLongMessage: String?
    public let hiddenControlsMessage: String?
    public let shortenedMessage: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case byteLen = "byte_len"
        case maxBytes = "max_bytes"
        case tooLong = "too_long"
        case hasHiddenControls = "has_hidden_controls"
        case shortenedPreview = "shortened_preview"
        case tooLongMessage = "too_long_message"
        case hiddenControlsMessage = "hidden_controls_message"
        case shortenedMessage = "shortened_message"
    }
}

/// Result of encoding a versioned handoff envelope via `totaldrop_mac_encode_handoff_json`.
public struct RustEncodedHandoff: Codable, Equatable, Sendable {
    public let ok: Bool
    public let envelopeJson: String?
    public let reason: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case envelopeJson = "envelope_json"
        case reason
    }
}

/// Result of validating and routing a handoff envelope via `totaldrop_mac_ingest_handoff_json`.
public struct RustIngestedHandoff: Codable, Equatable, Sendable {
    public let ok: Bool
    public let outcome: String
    public let reason: String?
    public let message: String?
    public let batch: RustFinderBatch?
    public let text: String?
    public let textCheck: RustSendTextCheck?
    public let displayCode: String?
    public let canonicalCode: String?
    public let universalLink: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case outcome
        case reason
        case message
        case batch
        case text
        case textCheck = "text_check"
        case displayCode = "display_code"
        case canonicalCode = "canonical_code"
        case universalLink = "universal_link"
    }
}

/// Privacy-hardened background notification plan from `totaldrop_mac_plan_notification_json`.
public struct RustNotificationPlan: Codable, Equatable, Sendable {
    public let ok: Bool
    public let shouldDeliver: Bool
    public let identifier: String
    public let title: String
    public let body: String

    enum CodingKeys: String, CodingKey {
        case ok
        case shouldDeliver = "should_deliver"
        case identifier
        case title
        case body
    }
}

/// Keep-awake and graceful quit confirmation policy from `totaldrop_mac_lifecycle_policy_json`.
public struct RustLifecyclePolicy: Codable, Equatable, Sendable {
    public let ok: Bool
    public let holdWakeLock: Bool
    public let wakeLockReason: String
    public let confirmOnQuit: Bool
    public let quitTitle: String?
    public let quitBody: String?
    public let keepGoingLabel: String?
    public let stopLabel: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case holdWakeLock = "hold_wake_lock"
        case wakeLockReason = "wake_lock_reason"
        case confirmOnQuit = "confirm_on_quit"
        case quitTitle = "quit_title"
        case quitBody = "quit_body"
        case keepGoingLabel = "keep_going_label"
        case stopLabel = "stop_label"
    }
}

/// Network and security transfer configuration serialized to Rust.
public struct RustTransferConfig: Codable, Equatable, Sendable {
    public let server: String
    public let relay: String
    public let stun: String
    public let privacyMode: Bool
    public let strongerCode: Bool

    public init(
        server: String,
        relay: String,
        stun: String = "stun.cloudflare.com:3478",
        privacyMode: Bool,
        strongerCode: Bool
    ) {
        self.server = server
        self.relay = relay
        self.stun = stun
        self.privacyMode = privacyMode
        self.strongerCode = strongerCode
    }

    enum CodingKeys: String, CodingKey {
        case server
        case relay
        case stun
        case privacyMode = "privacy_mode"
        case strongerCode = "stronger_code"
    }
}

/// Structured NDJSON event emitted by an active Rust transfer session.
public enum RustSessionEvent: Equatable, Sendable {
    case codeReady(
        displayCode: String,
        canonicalCode: String,
        universalLink: String,
        schemeLink: String,
        shareMessage: String,
        entries: Int,
        totalBytes: UInt64,
        formattedTotal: String,
        skipped: Int,
        isText: Bool
    )
    case waiting(headline: String)
    case connected(verificationWords: [String], joinedWordsLtr: String)
    case offerReady(
        files: Int,
        dirs: Int,
        totalBytes: UInt64,
        formattedSize: String,
        isText: Bool,
        headline: String,
        summaryLine: String,
        topLevelNames: [String],
        remainingNames: Int,
        moreNamesLine: String?,
        hasHiddenControls: Bool,
        verificationWords: [String],
        joinedWordsLtr: String
    )
    case progress(
        doneBytes: UInt64,
        totalBytes: UInt64,
        percentValue: Int,
        percentText: String,
        doneBytesText: String,
        totalBytesText: String,
        fractionText: String,
        menuBarLabel: String
    )
    case done(
        filesOk: Int,
        filesFailed: Int,
        bytes: UInt64,
        formattedBytes: String,
        summaryText: String,
        isText: Bool,
        savedTo: String?,
        placed: [String],
        receivedText: String?,
        sanitizedText: String?,
        textShortened: Bool,
        textHadHiddenControls: Bool
    )
    case declined(isText: Bool, headline: String)
    case failed(headlineKey: String, headline: String, cause: String?, technicalDetail: String)
}

private struct RawSessionEventEnvelope: Decodable {
    let event: String
    let displayCode: String?
    let canonicalCode: String?
    let universalLink: String?
    let schemeLink: String?
    let shareMessage: String?
    let entries: Int?
    let totalBytes: UInt64?
    let formattedTotal: String?
    let skipped: Int?
    let isText: Bool?
    let headline: String?
    let verificationWords: [String]?
    let joinedWordsLtr: String?
    let files: Int?
    let dirs: Int?
    let formattedSize: String?
    let summaryLine: String?
    let topLevelNames: [String]?
    let remainingNames: Int?
    let moreNamesLine: String?
    let hasHiddenControls: Bool?
    let doneBytes: UInt64?
    let percentValue: Int?
    let percentText: String?
    let doneBytesText: String?
    let totalBytesText: String?
    let fractionText: String?
    let menuBarLabel: String?
    let filesOk: Int?
    let filesFailed: Int?
    let bytes: UInt64?
    let formattedBytes: String?
    let summaryText: String?
    let savedTo: String?
    let placed: [String]?
    let receivedText: String?
    let sanitizedText: String?
    let textShortened: Bool?
    let textHadHiddenControls: Bool?
    let headlineKey: String?
    let cause: String?
    let technicalDetail: String?

    enum CodingKeys: String, CodingKey {
        case event
        case displayCode = "display_code"
        case canonicalCode = "canonical_code"
        case universalLink = "universal_link"
        case schemeLink = "scheme_link"
        case shareMessage = "share_message"
        case entries
        case totalBytes = "total_bytes"
        case formattedTotal = "formatted_total"
        case skipped
        case isText = "is_text"
        case headline
        case verificationWords = "verification_words"
        case joinedWordsLtr = "joined_words_ltr"
        case files
        case dirs
        case formattedSize = "formatted_size"
        case summaryLine = "summary_line"
        case topLevelNames = "top_level_names"
        case remainingNames = "remaining_names"
        case moreNamesLine = "more_names_line"
        case hasHiddenControls = "has_hidden_controls"
        case doneBytes = "done_bytes"
        case percentValue = "percent_value"
        case percentText = "percent_text"
        case doneBytesText = "done_bytes_text"
        case totalBytesText = "total_bytes_text"
        case fractionText = "fraction_text"
        case menuBarLabel = "menu_bar_label"
        case filesOk = "files_ok"
        case filesFailed = "files_failed"
        case bytes
        case formattedBytes = "formatted_bytes"
        case summaryText = "summary_text"
        case savedTo = "saved_to"
        case placed
        case receivedText = "received_text"
        case sanitizedText = "sanitized_text"
        case textShortened = "text_shortened"
        case textHadHiddenControls = "text_had_hidden_controls"
        case headlineKey = "headline_key"
        case cause
        case technicalDetail = "technical_detail"
    }

    func toEvent() -> RustSessionEvent? {
        switch event {
        case "code_ready":
            let vDisplayCode: String = displayCode ?? ""
            let vCanonicalCode: String = canonicalCode ?? ""
            let vUniversalLink: String = universalLink ?? ""
            let vSchemeLink: String = schemeLink ?? ""
            let vShareMessage: String = shareMessage ?? ""
            let vEntries: Int = entries ?? 0
            let vTotalBytes: UInt64 = totalBytes ?? 0
            let vFormattedTotal: String = formattedTotal ?? ""
            let vSkipped: Int = skipped ?? 0
            let vIsText: Bool = isText ?? false
            return RustSessionEvent.codeReady(
                displayCode: vDisplayCode,
                canonicalCode: vCanonicalCode,
                universalLink: vUniversalLink,
                schemeLink: vSchemeLink,
                shareMessage: vShareMessage,
                entries: vEntries,
                totalBytes: vTotalBytes,
                formattedTotal: vFormattedTotal,
                skipped: vSkipped,
                isText: vIsText
            )
        case "waiting":
            let vHeadline: String = headline ?? ""
            return RustSessionEvent.waiting(headline: vHeadline)
        case "connected":
            let vWords: [String] = verificationWords ?? []
            let vJoined: String = joinedWordsLtr ?? ""
            return RustSessionEvent.connected(
                verificationWords: vWords,
                joinedWordsLtr: vJoined
            )
        case "offer_ready":
            let vFiles: Int = files ?? 0
            let vDirs: Int = dirs ?? 0
            let vTotalBytes: UInt64 = totalBytes ?? 0
            let vFormattedSize: String = formattedSize ?? ""
            let vIsText: Bool = isText ?? false
            let vHeadline: String = headline ?? ""
            let vSummaryLine: String = summaryLine ?? ""
            let vTopLevelNames: [String] = topLevelNames ?? []
            let vRemainingNames: Int = remainingNames ?? 0
            let vHasHiddenControls: Bool = hasHiddenControls ?? false
            let vWords: [String] = verificationWords ?? []
            let vJoined: String = joinedWordsLtr ?? ""
            return RustSessionEvent.offerReady(
                files: vFiles,
                dirs: vDirs,
                totalBytes: vTotalBytes,
                formattedSize: vFormattedSize,
                isText: vIsText,
                headline: vHeadline,
                summaryLine: vSummaryLine,
                topLevelNames: vTopLevelNames,
                remainingNames: vRemainingNames,
                moreNamesLine: moreNamesLine,
                hasHiddenControls: vHasHiddenControls,
                verificationWords: vWords,
                joinedWordsLtr: vJoined
            )
        case "progress":
            let vDoneBytes: UInt64 = doneBytes ?? 0
            let vTotalBytes: UInt64 = totalBytes ?? 0
            let vPercentValue: Int = percentValue ?? 0
            let vPercentText: String = percentText ?? "0%"
            let vDoneBytesText: String = doneBytesText ?? ""
            let vTotalBytesText: String = totalBytesText ?? ""
            let vFractionText: String = fractionText ?? ""
            let vMenuBarLabel: String = menuBarLabel ?? ""
            return RustSessionEvent.progress(
                doneBytes: vDoneBytes,
                totalBytes: vTotalBytes,
                percentValue: vPercentValue,
                percentText: vPercentText,
                doneBytesText: vDoneBytesText,
                totalBytesText: vTotalBytesText,
                fractionText: vFractionText,
                menuBarLabel: vMenuBarLabel
            )
        case "done":
            let vFilesOk: Int = filesOk ?? 0
            let vFilesFailed: Int = filesFailed ?? 0
            let vBytes: UInt64 = bytes ?? 0
            let vFormattedBytes: String = formattedBytes ?? ""
            let vSummaryText: String = summaryText ?? ""
            let vIsText: Bool = isText ?? false
            let vPlaced: [String] = placed ?? []
            let vTextShortened: Bool = textShortened ?? false
            let vTextHadHiddenControls: Bool = textHadHiddenControls ?? false
            return RustSessionEvent.done(
                filesOk: vFilesOk,
                filesFailed: vFilesFailed,
                bytes: vBytes,
                formattedBytes: vFormattedBytes,
                summaryText: vSummaryText,
                isText: vIsText,
                savedTo: savedTo,
                placed: vPlaced,
                receivedText: receivedText,
                sanitizedText: sanitizedText,
                textShortened: vTextShortened,
                textHadHiddenControls: vTextHadHiddenControls
            )
        case "declined":
            let vIsText: Bool = isText ?? false
            let vHeadline: String = headline ?? ""
            return RustSessionEvent.declined(isText: vIsText, headline: vHeadline)
        case "failed":
            let vHeadlineKey: String = headlineKey ?? "errorOther"
            let vHeadline: String = headline ?? "Transfer failed"
            let vTechnicalDetail: String = technicalDetail ?? ""
            return RustSessionEvent.failed(
                headlineKey: vHeadlineKey,
                headline: vHeadline,
                cause: cause,
                technicalDetail: vTechnicalDetail
            )
        default:
            return nil
        }
    }
}

/// Abstract bridge boundary allowing both live Rust FFI execution and
/// deterministic unit tests.
public protocol MacBridgeProtocol: Sendable {
    func versionInfo() -> RustVersionInfo?
    func loadUIBundle(preferredLanguages: [String], numericLocale: String?) -> RustUIBundle
    func supportedLocales() -> [RustLocaleDescriptor]
    func handleURL(
        rawURL: String,
        activity: String,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustHandleURLResult?
    func extractClipboardCode(_ rawText: String) -> RustExtractedCode?
    func validateFinderURLs(
        _ urls: [String],
        activity: String,
        verifyOnDisk: Bool,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustFinderBatch?
    func sanitizeFilename(_ rawName: String) -> RustSanitizedFilename?
    func sanitizeText(_ rawText: String) -> RustSanitizedText?
    func formatProgress(
        doneBytes: UInt64,
        totalBytes: UInt64,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustFormattedProgress?
    func formatSelection(
        itemCount: UInt64,
        totalBytes: UInt64,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustFormattedSelection?
    func validateConfig(
        _ config: RustTransferConfig,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustConfigValidation?
    func validateDestination(
        _ destPath: String,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustDestinationValidation?
    func inspectSendText(
        _ rawText: String,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustSendTextCheck?
    func encodeHandoff(
        kind: String,
        items: [String],
        text: String?,
        url: String?,
        nowUnixSecs: UInt64
    ) -> RustEncodedHandoff?
    func ingestHandoff(
        envelopeJson: String,
        activity: String,
        nowUnixSecs: UInt64,
        verifyOnDisk: Bool,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustIngestedHandoff?
    func planNotification(
        eventKind: String,
        isSender: Bool,
        isText: Bool,
        filesFailed: UInt64,
        headline: String?,
        summary: String?,
        appIsActive: Bool,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustNotificationPlan?
    func lifecyclePolicy(
        phase: String,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustLifecyclePolicy?
    func startSendFiles(
        paths: [String],
        config: RustTransferConfig,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> UInt64
    func startSendText(
        text: String,
        config: RustTransferConfig,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> UInt64
    func startReceive(
        codeOrLink: String,
        config: RustTransferConfig,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> UInt64
    func acceptOffer(handle: UInt64, destDir: String?) -> Int32
    func declineOffer(handle: UInt64) -> Int32
    func stopSession(handle: UInt64) -> Int32
    func pollEvents(handle: UInt64) -> [RustSessionEvent]
    func destroySession(handle: UInt64) -> Int32
    func pollDestroySession(handle: UInt64, forceAbort: Bool) -> Int32
}

/// Production Swift 6 bridge backed directly by `libtotaldrop_macos_ffi.a`.
public struct LiveRustMacBridge: MacBridgeProtocol, Sendable {
    public init() {}

    public func versionInfo() -> RustVersionInfo? {
        decodeJSON(takeRustString(totaldrop_mac_version_json()))
    }

    public func loadUIBundle(preferredLanguages: [String], numericLocale: String?) -> RustUIBundle {
        let langsJSON = encodeJSONString(preferredLanguages) ?? "[\"en\"]"
        let raw = withOptionalCString(langsJSON) { langsPtr in
            withOptionalCString(numericLocale) { numPtr in
                takeRustString(totaldrop_mac_ui_bundle_json(langsPtr, numPtr))
            }
        }
        if let decoded: RustUIBundle = decodeJSON(raw) {
            return decoded
        }
        return RustUIBundle(locale: "en", isRtl: false, isDraft: false, strings: [:])
    }

    public func supportedLocales() -> [RustLocaleDescriptor] {
        let raw = takeRustString(totaldrop_mac_supported_locales_json())
        if let decoded: RustSupportedLocales = decodeJSON(raw), decoded.ok {
            return decoded.locales
        }
        return [RustLocaleDescriptor(tag: "en", autonym: "English", isRtl: false, isDraft: false)]
    }

    public func handleURL(
        rawURL: String,
        activity: String,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustHandleURLResult? {
        let langsJSON = encodeJSONString(preferredLanguages) ?? "[\"en\"]"
        let raw = rawURL.withCString { urlPtr in
            activity.withCString { actPtr in
                langsJSON.withCString { langsPtr in
                    withOptionalCString(numericLocale) { numPtr in
                        takeRustString(
                            totaldrop_mac_handle_url_json(urlPtr, actPtr, langsPtr, numPtr)
                        )
                    }
                }
            }
        }
        return decodeJSON(raw)
    }

    public func extractClipboardCode(_ rawText: String) -> RustExtractedCode? {
        let raw = rawText.withCString { ptr in
            takeRustString(totaldrop_mac_extract_clipboard_code_json(ptr))
        }
        return decodeJSON(raw)
    }

    public func validateFinderURLs(
        _ urls: [String],
        activity: String,
        verifyOnDisk: Bool,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustFinderBatch? {
        guard let urlsJSON = encodeJSONString(urls) else { return nil }
        let langsJSON = encodeJSONString(preferredLanguages) ?? "[\"en\"]"
        let raw = urlsJSON.withCString { urlsPtr in
            activity.withCString { actPtr in
                langsJSON.withCString { langsPtr in
                    withOptionalCString(numericLocale) { numPtr in
                        takeRustString(
                            totaldrop_mac_validate_finder_urls_json(
                                urlsPtr,
                                actPtr,
                                verifyOnDisk,
                                langsPtr,
                                numPtr
                            )
                        )
                    }
                }
            }
        }
        return decodeJSON(raw)
    }

    public func sanitizeFilename(_ rawName: String) -> RustSanitizedFilename? {
        let raw = rawName.withCString { ptr in
            takeRustString(totaldrop_mac_sanitize_filename_json(ptr))
        }
        return decodeJSON(raw)
    }

    public func sanitizeText(_ rawText: String) -> RustSanitizedText? {
        let raw = rawText.withCString { ptr in
            takeRustString(totaldrop_mac_sanitize_text_json(ptr))
        }
        return decodeJSON(raw)
    }

    public func formatProgress(
        doneBytes: UInt64,
        totalBytes: UInt64,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustFormattedProgress? {
        let langsJSON = encodeJSONString(preferredLanguages) ?? "[\"en\"]"
        let raw = langsJSON.withCString { langsPtr in
            withOptionalCString(numericLocale) { numPtr in
                takeRustString(
                    totaldrop_mac_format_progress_json(doneBytes, totalBytes, langsPtr, numPtr)
                )
            }
        }
        return decodeJSON(raw)
    }

    public func formatSelection(
        itemCount: UInt64,
        totalBytes: UInt64,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustFormattedSelection? {
        let langsJSON = encodeJSONString(preferredLanguages) ?? "[\"en\"]"
        let raw = langsJSON.withCString { langsPtr in
            withOptionalCString(numericLocale) { numPtr in
                takeRustString(
                    totaldrop_mac_format_selection_json(itemCount, totalBytes, langsPtr, numPtr)
                )
            }
        }
        return decodeJSON(raw)
    }

    public func validateConfig(
        _ config: RustTransferConfig,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustConfigValidation? {
        let cfgJSON = encodeJSONString(config)
        let langsJSON = encodeJSONString(preferredLanguages) ?? "[\"en\"]"
        let raw = withOptionalCString(cfgJSON) { cfgPtr in
            langsJSON.withCString { langsPtr in
                withOptionalCString(numericLocale) { numPtr in
                    takeRustString(
                        totaldrop_mac_validate_config_json(cfgPtr, langsPtr, numPtr)
                    )
                }
            }
        }
        return decodeJSON(raw)
    }

    public func validateDestination(
        _ destPath: String,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustDestinationValidation? {
        let langsJSON = encodeJSONString(preferredLanguages) ?? "[\"en\"]"
        let raw = destPath.withCString { pathPtr in
            langsJSON.withCString { langsPtr in
                withOptionalCString(numericLocale) { numPtr in
                    takeRustString(
                        totaldrop_mac_validate_destination_json(pathPtr, langsPtr, numPtr)
                    )
                }
            }
        }
        return decodeJSON(raw)
    }

    public func inspectSendText(
        _ rawText: String,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustSendTextCheck? {
        let utf8Bytes = Array(rawText.utf8)
        let langsJSON = encodeJSONString(preferredLanguages) ?? "[\"en\"]"
        let raw: String? = utf8Bytes.withUnsafeBufferPointer { rawBuf in
            langsJSON.withCString { langsPtr in
                withOptionalCString(numericLocale) { numPtr in
                    if let base = rawBuf.baseAddress, !rawBuf.isEmpty {
                        return base.withMemoryRebound(to: CChar.self, capacity: rawBuf.count) { textPtr in
                            takeRustString(
                                totaldrop_mac_inspect_send_text_json(
                                    textPtr,
                                    UInt64(rawBuf.count),
                                    langsPtr,
                                    numPtr
                                )
                            )
                        }
                    }
                    return takeRustString(
                        totaldrop_mac_inspect_send_text_json(nil, 0, langsPtr, numPtr)
                    )
                }
            }
        }
        return decodeJSON(raw)
    }

    public func encodeHandoff(
        kind: String,
        items: [String],
        text: String?,
        url: String?,
        nowUnixSecs: UInt64
    ) -> RustEncodedHandoff? {
        let itemsJSON = items.isEmpty ? nil : encodeJSONString(items)
        let textBytes = text.map { Array($0.utf8) } ?? []
        let raw = kind.withCString { kindPtr in
            withOptionalCString(itemsJSON) { itemsPtr in
                textBytes.withUnsafeBufferPointer { textBuf in
                    withOptionalCString(url) { urlPtr in
                        if let base = textBuf.baseAddress, !textBuf.isEmpty {
                            return base.withMemoryRebound(to: CChar.self, capacity: textBuf.count) { textPtr in
                                takeRustString(
                                    totaldrop_mac_encode_handoff_json(
                                        kindPtr,
                                        itemsPtr,
                                        textPtr,
                                        UInt64(textBuf.count),
                                        urlPtr,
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
                                urlPtr,
                                nowUnixSecs
                            )
                        )
                    }
                }
            }
        }
        return decodeJSON(raw)
    }

    public func ingestHandoff(
        envelopeJson: String,
        activity: String,
        nowUnixSecs: UInt64,
        verifyOnDisk: Bool,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustIngestedHandoff? {
        let langsJSON = encodeJSONString(preferredLanguages) ?? "[\"en\"]"
        let raw = envelopeJson.withCString { envPtr in
            activity.withCString { actPtr in
                langsJSON.withCString { langsPtr in
                    withOptionalCString(numericLocale) { numPtr in
                        takeRustString(
                            totaldrop_mac_ingest_handoff_json(
                                envPtr,
                                actPtr,
                                nowUnixSecs,
                                verifyOnDisk,
                                langsPtr,
                                numPtr
                            )
                        )
                    }
                }
            }
        }
        return decodeJSON(raw)
    }

    public func planNotification(
        eventKind: String,
        isSender: Bool,
        isText: Bool,
        filesFailed: UInt64,
        headline: String?,
        summary: String?,
        appIsActive: Bool,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustNotificationPlan? {
        let langsJSON = encodeJSONString(preferredLanguages) ?? "[\"en\"]"
        let raw = eventKind.withCString { kindPtr in
            withOptionalCString(headline) { headPtr in
                withOptionalCString(summary) { sumPtr in
                    langsJSON.withCString { langsPtr in
                        withOptionalCString(numericLocale) { numPtr in
                            takeRustString(
                                totaldrop_mac_plan_notification_json(
                                    kindPtr,
                                    isSender,
                                    isText,
                                    filesFailed,
                                    headPtr,
                                    sumPtr,
                                    appIsActive,
                                    langsPtr,
                                    numPtr
                                )
                            )
                        }
                    }
                }
            }
        }
        return decodeJSON(raw)
    }

    public func lifecyclePolicy(
        phase: String,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustLifecyclePolicy? {
        let langsJSON = encodeJSONString(preferredLanguages) ?? "[\"en\"]"
        let raw = phase.withCString { phasePtr in
            langsJSON.withCString { langsPtr in
                withOptionalCString(numericLocale) { numPtr in
                    takeRustString(
                        totaldrop_mac_lifecycle_policy_json(phasePtr, langsPtr, numPtr)
                    )
                }
            }
        }
        return decodeJSON(raw)
    }

    public func startSendFiles(
        paths: [String],
        config: RustTransferConfig,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> UInt64 {
        guard let pathsJSON = encodeJSONString(paths) else { return 0 }
        let cfgJSON = encodeJSONString(config)
        let langsJSON = encodeJSONString(preferredLanguages) ?? "[\"en\"]"
        return pathsJSON.withCString { pathsPtr in
            withOptionalCString(cfgJSON) { cfgPtr in
                langsJSON.withCString { langsPtr in
                    withOptionalCString(numericLocale) { numPtr in
                        totaldrop_mac_session_start_send_files(pathsPtr, cfgPtr, langsPtr, numPtr)
                    }
                }
            }
        }
    }

    public func startSendText(
        text: String,
        config: RustTransferConfig,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> UInt64 {
        let utf8Bytes = Array(text.utf8)
        guard !utf8Bytes.isEmpty else { return 0 }
        let cfgJSON = encodeJSONString(config)
        let langsJSON = encodeJSONString(preferredLanguages) ?? "[\"en\"]"
        return utf8Bytes.withUnsafeBufferPointer { rawBuf in
            guard let base = rawBuf.baseAddress else { return UInt64(0) }
            return base.withMemoryRebound(to: CChar.self, capacity: rawBuf.count) { textPtr in
                withOptionalCString(cfgJSON) { cfgPtr in
                    langsJSON.withCString { langsPtr in
                        withOptionalCString(numericLocale) { numPtr in
                            totaldrop_mac_session_start_send_text(
                                textPtr,
                                UInt64(rawBuf.count),
                                cfgPtr,
                                langsPtr,
                                numPtr
                            )
                        }
                    }
                }
            }
        }
    }

    public func startReceive(
        codeOrLink: String,
        config: RustTransferConfig,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> UInt64 {
        let cfgJSON = encodeJSONString(config)
        let langsJSON = encodeJSONString(preferredLanguages) ?? "[\"en\"]"
        return codeOrLink.withCString { codePtr in
            withOptionalCString(cfgJSON) { cfgPtr in
                langsJSON.withCString { langsPtr in
                    withOptionalCString(numericLocale) { numPtr in
                        totaldrop_mac_session_start_receive(codePtr, cfgPtr, langsPtr, numPtr)
                    }
                }
            }
        }
    }

    public func acceptOffer(handle: UInt64, destDir: String?) -> Int32 {
        withOptionalCString(destDir) { dirPtr in
            totaldrop_mac_session_accept_offer(handle, dirPtr)
        }
    }

    public func declineOffer(handle: UInt64) -> Int32 {
        totaldrop_mac_session_decline_offer(handle)
    }

    public func stopSession(handle: UInt64) -> Int32 {
        totaldrop_mac_session_stop(handle)
    }

    public func pollEvents(handle: UInt64) -> [RustSessionEvent] {
        guard let ndjson = takeRustString(totaldrop_mac_session_poll_events_ndjson(handle)) else {
            return [Self.makeDecodeFailureEvent(reason: "FFI returned a null event stream pointer.")]
        }
        if ndjson.isEmpty {
            return []
        }
        return Self.decodeNDJSONEvents(ndjson)
    }

    /// Decodes an NDJSON chunk from `totaldrop_mac_session_poll_events_ndjson`.
    /// Any malformed line or unrecognized event emits a terminal `.failed` event
    /// (without logging raw payload contents) so the UI never stalls in progress.
    public static func decodeNDJSONEvents(_ ndjson: String) -> [RustSessionEvent] {
        let decoder = JSONDecoder()
        var events: [RustSessionEvent] = []
        for line in ndjson.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard let data = trimmed.data(using: .utf8) else {
                events.append(makeDecodeFailureEvent(reason: "Event line was not valid UTF-8."))
                break
            }
            do {
                let raw = try decoder.decode(RawSessionEventEnvelope.self, from: data)
                if let ev = raw.toEvent() {
                    events.append(ev)
                } else {
                    events.append(makeDecodeFailureEvent(reason: "Unrecognized Rust FFI session event type."))
                    break
                }
            } catch {
                events.append(makeDecodeFailureEvent(reason: "Failed to decode Rust FFI session event JSON."))
                break
            }
        }
        return events
    }

    private static func makeDecodeFailureEvent(reason: String) -> RustSessionEvent {
        .failed(
            headlineKey: "errorOther",
            headline: "Something went wrong",
            cause: nil,
            technicalDetail: reason
        )
    }

    public func destroySession(handle: UInt64) -> Int32 {
        totaldrop_mac_session_destroy(handle)
    }

    public func pollDestroySession(handle: UInt64, forceAbort: Bool) -> Int32 {
        totaldrop_mac_session_poll_destroy(handle, forceAbort)
    }

    private func takeRustString(_ ptr: UnsafeMutablePointer<CChar>?) -> String? {
        guard let ptr else { return nil }
        defer { totaldrop_mac_string_free(ptr) }
        return String(cString: ptr)
    }

    private func withOptionalCString<R>(_ value: String?, _ body: (UnsafePointer<CChar>?) -> R) -> R {
        guard let value else {
            return body(nil)
        }
        return value.withCString { ptr in
            body(ptr)
        }
    }

    private func encodeJSONString<T: Encodable>(_ value: T) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func decodeJSON<T: Decodable>(_ raw: String?) -> T? {
        guard let raw, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
