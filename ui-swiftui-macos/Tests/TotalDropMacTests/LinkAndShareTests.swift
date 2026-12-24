// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CTotalDropMacFFI
import Darwin
import Foundation
import SwiftUI
import Testing
@testable import TotalDropMac

/// Deterministic mock bridge delegating stateless helpers to `LiveRustMacBridge`
/// while capturing session lifecycle calls without opening external sockets.
final class MockSessionBridge: MacBridgeProtocol, @unchecked Sendable {
    private let live = LiveRustMacBridge()
    private let lock = NSLock()
    private var nextHandle: UInt64 = 100
    var startedSendFiles: [[String]] = []
    var startedSendTexts: [String] = []
    var startedReceives: [String] = []
    var acceptedHandles: [(UInt64, String?)] = []
    var declinedHandles: [UInt64] = []
    var stoppedHandles: [UInt64] = []
    var destroyedHandles: [UInt64] = []
    var queuedEvents: [UInt64: [RustSessionEvent]] = [:]

    func versionInfo() -> RustVersionInfo? { live.versionInfo() }

    func loadUIBundle(preferredLanguages: [String], numericLocale: String?) -> RustUIBundle {
        live.loadUIBundle(preferredLanguages: preferredLanguages, numericLocale: numericLocale)
    }

    func supportedLocales() -> [RustLocaleDescriptor] {
        live.supportedLocales()
    }

    func handleURL(
        rawURL: String,
        activity: String,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustHandleURLResult? {
        live.handleURL(
            rawURL: rawURL,
            activity: activity,
            preferredLanguages: preferredLanguages,
            numericLocale: numericLocale
        )
    }

    func extractClipboardCode(_ rawText: String) -> RustExtractedCode? {
        live.extractClipboardCode(rawText)
    }

    func validateFinderURLs(
        _ urls: [String],
        activity: String,
        verifyOnDisk: Bool,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustFinderBatch? {
        live.validateFinderURLs(
            urls,
            activity: activity,
            verifyOnDisk: verifyOnDisk,
            preferredLanguages: preferredLanguages,
            numericLocale: numericLocale
        )
    }

    func sanitizeFilename(_ rawName: String) -> RustSanitizedFilename? {
        live.sanitizeFilename(rawName)
    }

    func sanitizeText(_ rawText: String) -> RustSanitizedText? {
        live.sanitizeText(rawText)
    }

    func formatProgress(
        doneBytes: UInt64,
        totalBytes: UInt64,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustFormattedProgress? {
        live.formatProgress(
            doneBytes: doneBytes,
            totalBytes: totalBytes,
            preferredLanguages: preferredLanguages,
            numericLocale: numericLocale
        )
    }

    func formatSelection(
        itemCount: UInt64,
        totalBytes: UInt64,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustFormattedSelection? {
        live.formatSelection(
            itemCount: itemCount,
            totalBytes: totalBytes,
            preferredLanguages: preferredLanguages,
            numericLocale: numericLocale
        )
    }

    func validateConfig(
        _ config: RustTransferConfig,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustConfigValidation? {
        live.validateConfig(
            config,
            preferredLanguages: preferredLanguages,
            numericLocale: numericLocale
        )
    }

    func validateDestination(
        _ destPath: String,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustDestinationValidation? {
        live.validateDestination(
            destPath,
            preferredLanguages: preferredLanguages,
            numericLocale: numericLocale
        )
    }

    func inspectSendText(
        _ rawText: String,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustSendTextCheck? {
        live.inspectSendText(
            rawText,
            preferredLanguages: preferredLanguages,
            numericLocale: numericLocale
        )
    }

    func encodeHandoff(
        kind: String,
        items: [String],
        text: String?,
        url: String?,
        nowUnixSecs: UInt64
    ) -> RustEncodedHandoff? {
        live.encodeHandoff(
            kind: kind,
            items: items,
            text: text,
            url: url,
            nowUnixSecs: nowUnixSecs
        )
    }

    func ingestHandoff(
        envelopeJson: String,
        activity: String,
        nowUnixSecs: UInt64,
        verifyOnDisk: Bool,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustIngestedHandoff? {
        live.ingestHandoff(
            envelopeJson: envelopeJson,
            activity: activity,
            nowUnixSecs: nowUnixSecs,
            verifyOnDisk: verifyOnDisk,
            preferredLanguages: preferredLanguages,
            numericLocale: numericLocale
        )
    }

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
    ) -> RustNotificationPlan? {
        live.planNotification(
            eventKind: eventKind,
            isSender: isSender,
            isText: isText,
            filesFailed: filesFailed,
            headline: headline,
            summary: summary,
            appIsActive: appIsActive,
            preferredLanguages: preferredLanguages,
            numericLocale: numericLocale
        )
    }

    func lifecyclePolicy(
        phase: String,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> RustLifecyclePolicy? {
        live.lifecyclePolicy(
            phase: phase,
            preferredLanguages: preferredLanguages,
            numericLocale: numericLocale
        )
    }

    func startSendFiles(
        paths: [String],
        config: RustTransferConfig,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> UInt64 {
        lock.withLock {
            let h = nextHandle
            nextHandle += 1
            startedSendFiles.append(paths)
            return h
        }
    }

    func startSendText(
        text: String,
        config: RustTransferConfig,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> UInt64 {
        lock.withLock {
            let h = nextHandle
            nextHandle += 1
            startedSendTexts.append(text)
            return h
        }
    }

    func startReceive(
        codeOrLink: String,
        config: RustTransferConfig,
        preferredLanguages: [String],
        numericLocale: String?
    ) -> UInt64 {
        lock.withLock {
            let h = nextHandle
            nextHandle += 1
            startedReceives.append(codeOrLink)
            return h
        }
    }

    func acceptOffer(handle: UInt64, destDir: String?) -> Int32 {
        lock.withLock {
            acceptedHandles.append((handle, destDir))
            return 0
        }
    }

    func declineOffer(handle: UInt64) -> Int32 {
        lock.withLock {
            declinedHandles.append(handle)
            return 0
        }
    }

    func stopSession(handle: UInt64) -> Int32 {
        lock.withLock {
            stoppedHandles.append(handle)
            return 0
        }
    }

    func pollEvents(handle: UInt64) -> [RustSessionEvent] {
        lock.withLock {
            let evs = queuedEvents[handle] ?? []
            queuedEvents[handle] = []
            return evs
        }
    }

    func destroySession(handle: UInt64) -> Int32 {
        lock.withLock {
            destroyedHandles.append(handle)
            return 0
        }
    }

    var destroyPollRemaining: [UInt64: Int] = [:]
    var pollDestroyForceFlags: [Bool] = []

    func pollDestroySession(handle: UInt64, forceAbort: Bool) -> Int32 {
        lock.withLock {
            pollDestroyForceFlags.append(forceAbort)
            let rem = destroyPollRemaining[handle] ?? 0
            if rem > 0 {
                destroyPollRemaining[handle] = rem - 1
                return 0
            }
            return 1
        }
    }
}

private func makeIsolatedStore() -> MacSettingsStore {
    let suite = "app.totaldrop.mac.tests.\(UUID().uuidString)"
    let store = MacSettingsStore(suiteName: suite)
    store.resetAll()
    return store
}

@Suite("TotalDropMac Rust FFI, Link, Finder, Persistence, L10n & Beam Drop Tests")
struct LinkAndShareTests {
    @Test("Live Rust FFI reports aligned version and numeric CFBundleVersion")
    func rustVersionParity() throws {
        let bridge = LiveRustMacBridge()
        let info = try #require(bridge.versionInfo())
        #expect(info.ok)
        #expect(info.appVersion == "0.3.0-beta.6")
        #expect(info.coreVersion == "0.2.0-beta.5")
        #expect(info.bundleVersion == "6")
        let isNumericBuild = info.bundleVersion.allSatisfy(\.isNumber)
        #expect(isNumericBuild)
    }

    @Test("Live Rust FFI negotiates 35-language bundles, supported locales, and Arabic RTL")
    func rustLocalizationAndRTL() {
        let bridge = LiveRustMacBridge()
        let supported = bridge.supportedLocales()
        #expect(supported.count == 35)
        let rtlTags = supported.filter(\.isRtl).map(\.tag)
        #expect(rtlTags == ["ar", "fa", "he", "ur"])

        let en = bridge.loadUIBundle(preferredLanguages: ["en-US"], numericLocale: "en_US")
        #expect(en.locale == "en")
        #expect(!en.isRtl)
        #expect(en.strings["verificationTitle"] == "Verification words")
        #expect((en.versionLabel ?? "").contains("0.3.0-beta.6"))

        let tr = bridge.loadUIBundle(preferredLanguages: ["tr-TR", "en-US"], numericLocale: "tr_TR")
        #expect(tr.locale == "tr")
        #expect(!tr.isRtl)
        #expect(!(tr.strings["verificationTitle"] ?? "").isEmpty)

        let ar = bridge.loadUIBundle(preferredLanguages: ["ar-SA"], numericLocale: "ar_SA")
        #expect(ar.locale == "ar")
        #expect(ar.isRtl)
    }

    @Test("Live Rust FFI sanitizes Bidi filenames, text, and floor-rounds progress")
    func rustSanitizationAndProgress() throws {
        let bridge = LiveRustMacBridge()
        let file = try #require(bridge.sanitizeFilename("invoice\u{202E}fdp.app"))
        #expect(file.hasHiddenControls)
        #expect(file.sanitized == "invoice<U+202E>fdp.app")

        let text = try #require(bridge.sanitizeText("hello\u{202E}world\r\nline2"))
        #expect(text.hadHiddenControls)
        #expect(!text.shortened)
        #expect(text.displayText == "hello<U+202E>world\nline2")

        let progress = try #require(
            bridge.formatProgress(
                doneBytes: 999_999,
                totalBytes: 1_000_000,
                preferredLanguages: ["de-DE"],
                numericLocale: "de_DE"
            )
        )
        #expect(progress.percentValue == 99)
        #expect(progress.doneBytesText.contains(","))
    }

    @Test("BeamDrop shapes and 2.4 s Beam Pulse motion curve match ADR 0030")
    @MainActor
    func beamDropMarkGeometryAndMotion() {
        let box = CGRect(x: 0, y: 0, width: 112, height: 112)
        let upper = BeamDropUpperHalfShape().path(in: box)
        let lower = BeamDropLowerHalfShape().path(in: box)
        let solid = BeamDropSolidShape().path(in: box)

        // Upper-left sender half covers apex and upper-left belly, excluding beam and lower half.
        #expect(upper.contains(CGPoint(x: 56, y: 30)))
        #expect(upper.contains(CGPoint(x: 35, y: 55)))
        #expect(!upper.contains(CGPoint(x: 56, y: 62.5)))
        #expect(!upper.contains(CGPoint(x: 70, y: 75)))

        // Lower-right receiver half covers lower-right belly, excluding beam and apex.
        #expect(lower.contains(CGPoint(x: 70, y: 75)))
        #expect(!lower.contains(CGPoint(x: 56, y: 62.5)))
        #expect(!lower.contains(CGPoint(x: 56, y: 30)))

        // Completed solid droplet unites both halves across the beam center.
        #expect(solid.contains(CGPoint(x: 56, y: 30)))
        #expect(solid.contains(CGPoint(x: 56, y: 62.5)))
        #expect(solid.contains(CGPoint(x: 35, y: 55)))
        #expect(solid.contains(CGPoint(x: 70, y: 75)))
        #expect(!solid.contains(CGPoint(x: 10, y: 10)))
        #expect(!solid.contains(CGPoint(x: 102, y: 102)))

        // Strictly stationary when resting or when Reduce Motion is enabled.
        #expect(BeamDropMotionCurve.beamOffset(elapsed: 0.4, active: false, reduceMotion: false) == 0.0)
        #expect(BeamDropMotionCurve.beamOffset(elapsed: 0.4, active: true, reduceMotion: true) == 0.0)

        // Exact 2.4 s Beam Pulse checkpoints: 0.8 s open -> 0.8 s close -> 0.8 s rest.
        #expect(abs(BeamDropMotionCurve.beamOffset(elapsed: 0.0, active: true, reduceMotion: false) - 0.0) < 0.01)
        #expect(abs(BeamDropMotionCurve.beamOffset(elapsed: 0.4, active: true, reduceMotion: false) - 1.0) < 0.05)
        #expect(abs(BeamDropMotionCurve.beamOffset(elapsed: 0.8, active: true, reduceMotion: false) - 2.0) < 0.01)
        #expect(abs(BeamDropMotionCurve.beamOffset(elapsed: 1.2, active: true, reduceMotion: false) - 1.0) < 0.05)
        #expect(abs(BeamDropMotionCurve.beamOffset(elapsed: 1.6, active: true, reduceMotion: false) - 0.0) < 0.01)
        #expect(abs(BeamDropMotionCurve.beamOffset(elapsed: 2.0, active: true, reduceMotion: false) - 0.0) < 0.01)
        #expect(abs(BeamDropMotionCurve.beamOffset(elapsed: 2.4, active: true, reduceMotion: false) - 0.0) < 0.01)
    }

    @Test("MacSettingsStore persists server, privacy, destination, and 35-language override")
    @MainActor
    func settingsPersistenceAndRustValidation() {
        let suite = "app.totaldrop.mac.tests.\(UUID().uuidString)"
        let storeA = MacSettingsStore(suiteName: suite)
        storeA.resetAll()
        defer { storeA.resetAll() }

        let mock = MockSessionBridge()
        let modelA = MacAppModel(
            bridge: mock,
            settingsStore: storeA,
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )
        #expect(modelA.localeTag == "en")
        #expect(modelA.layoutDirection == .leftToRight)

        // Invalid non-TLS server rejected strictly by Rust.
        #expect(!modelA.saveServerSettings(
            rendezvous: "http://example.org",
            relay: "wss://relay.totaldrop.app/v0/relay",
            stun: "stun.cloudflare.com:3478"
        ))
        #expect(modelA.settingsErrorField == "server")

        // Valid custom endpoints and privacy mode persist across instances.
        #expect(modelA.saveServerSettings(
            rendezvous: "wss://custom-rv.example.org",
            relay: "wss://custom-relay.example.org",
            stun: "stun.example.org:3478"
        ))
        #expect(modelA.setPrivacyMode(true))
        modelA.strongerCode = true

        // Invalid traversal destination rejected strictly by Rust.
        #expect(!modelA.setDestinationFolder(URL(fileURLWithPath: "/tmp/../etc", isDirectory: true)))

        // Valid writable temp destination persists cleanly.
        let tempDir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        #expect(modelA.setDestinationFolder(tempDir))

        // Live 35-language switch to Arabic flips layoutDirection to RTL immediately.
        modelA.setLanguageOverride("ar")
        #expect(modelA.localeTag == "ar")
        #expect(modelA.layoutDirection == .rightToLeft)

        // Reload in a brand-new MacAppModel pointing to the same UserDefaults suite.
        let storeB = MacSettingsStore(suiteName: suite)
        let modelB = MacAppModel(
            bridge: mock,
            settingsStore: storeB,
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )
        #expect(modelB.rendezvousServer == "wss://custom-rv.example.org")
        #expect(modelB.relayServer == "wss://custom-relay.example.org")
        #expect(modelB.stunServer == "stun.example.org:3478")
        #expect(modelB.privacyMode)
        #expect(modelB.strongerCode)
        #expect(modelB.preferredLanguageOverride == "ar")
        #expect(modelB.localeTag == "ar")
        #expect(modelB.layoutDirection == .rightToLeft)
        #expect(modelB.destinationFolder.path == tempDir.path)

        // Switching back to System Default restores English LTR.
        modelB.setLanguageOverride(nil)
        #expect(modelB.localeTag == "en")
        #expect(modelB.layoutDirection == .leftToRight)
    }

    @Test("Inspects Send text length limits and hidden Bidi characters via Rust")
    @MainActor
    func sendTextValidationAndLimits() {
        let store = makeIsolatedStore()
        defer { store.resetAll() }
        let mock = MockSessionBridge()
        let model = MacAppModel(
            bridge: mock,
            settingsStore: store,
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )
        model.sendTextMode = true
        #expect(!model.canStartSend)

        model.textPayload = "hello\u{202E}world"
        #expect(model.canStartSend)
        #expect(model.sendTextCheck?.hasHiddenControls == true)
        #expect(model.sendTextCheck?.hiddenControlsMessage != nil)

        model.textPayload = String(repeating: "a", count: 1_048_577)
        #expect(model.sendTextCheck?.tooLong == true)
        #expect(model.sendTextCheck?.tooLongMessage != nil)
        #expect(!model.canStartSend)
    }

    @Test("Extracts code from Universal Link fragment via Rust")
    func universalLinkFragment() throws {
        let url = try #require(URL(string: "https://totaldrop.app/r#7-harbor-rocket"))
        #expect(MacAppModel.extractTransferCode(from: url) == "7-harbor-rocket")
    }

    @Test("Extracts code from custom totaldrop scheme via Rust")
    func customScheme() throws {
        let url = try #require(URL(string: "totaldrop://r/12-harbor-rocket-meadow"))
        #expect(MacAppModel.extractTransferCode(from: url) == "12-harbor-rocket-meadow")
    }

    @Test("Rejects non-TotalDrop host via Rust")
    func untrustedHost() throws {
        let url = try #require(URL(string: "https://example.org/r#7-harbor-rocket"))
        #expect(MacAppModel.extractTransferCode(from: url) == nil)
    }

    @Test("Deduplicates APFS NFD and case-colliding Finder file URLs via Rust")
    @MainActor
    func finderBatchCollisionAndNFD() {
        let store = makeIsolatedStore()
        defer { store.resetAll() }
        let mock = MockSessionBridge()
        let model = MacAppModel(
            bridge: mock,
            settingsStore: store,
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )
        let urls = [
            URL(string: "file:///Users/ada/A/Cafe%CC%81.pdf")!,
            URL(string: "file:///Users/ada/B/caf%C3%A9.pdf")!,
        ]
        model.addSharedFileURLs(urls, verifyOnDisk: false)
        #expect(model.selectedFiles.count == 1)
        #expect(!model.selectionSummaryText.isEmpty)
        #expect(model.transientBanner != nil)
    }

    @Test("Routes incoming URL to Receive when idle without auto-connecting (T19) and preserves active send when busy")
    @MainActor
    func incomingURLIdleAndBusyRouting() throws {
        let store1 = makeIsolatedStore()
        let store2 = makeIsolatedStore()
        defer {
            store1.resetAll()
            store2.resetAll()
        }

        let mock = MockSessionBridge()
        let idleModel = MacAppModel(
            bridge: mock,
            settingsStore: store1,
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )
        let firstLink = try #require(URL(string: "https://totaldrop.app/r#7-harbor-rocket"))
        idleModel.handleIncomingURL(firstLink)
        #expect(idleModel.selectedTab == .receive)
        #expect(idleModel.receiveInputCode == "7-harbor-rocket")
        #expect(idleModel.phase == .idle)
        #expect(idleModel.phase.beamDropMarkState == .resting)
        #expect(mock.startedReceives.isEmpty)

        let busyMock = MockSessionBridge()
        let busyModel = MacAppModel(
            bridge: busyMock,
            settingsStore: store2,
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )
        busyModel.selectedFiles = [URL(fileURLWithPath: "/Users/ada/Documents/Notes.txt")]
        busyModel.beginSend()
        busyModel.applySessionEvent(
            .codeReady(
                displayCode: "7-harbor-rocket",
                canonicalCode: "7-840-1499",
                universalLink: "https://totaldrop.app/r#7-harbor-rocket",
                schemeLink: "totaldrop://r/7-harbor-rocket",
                shareMessage: "Get my files with TotalDrop. Code: 7-harbor-rocket",
                entries: 1,
                totalBytes: 128,
                formattedTotal: "128 B",
                skipped: 0,
                isText: false
            )
        )
        #expect(busyModel.phase.isBusy)
        #expect(busyModel.phase.beamDropMarkState == .resting)
        #expect(busyModel.menuBarStatusTitle == "7-harbor-rocket")

        // Peer connects -> waitingForAccept surfaces 4 verification words.
        busyModel.applySessionEvent(
            .connected(
                verificationWords: ["able", "acid", "aged", "also"],
                joinedWordsLtr: "\u{2066}able · acid · aged · also\u{2069}"
            )
        )
        #expect(busyModel.phase == .waitingForAccept(words: ["able", "acid", "aged", "also"]))

        let competingLink = try #require(URL(string: "totaldrop://r/9-harbor-rocket"))
        busyModel.handleIncomingURL(competingLink)
        #expect(busyModel.selectedTab == .send)
        #expect(busyModel.receiveInputCode.isEmpty)
        #expect(busyModel.transientBanner != nil)
        busyModel.stopActiveTransfer()
        #expect(busyModel.phase == .idle)
        #expect(busyModel.menuBarStatusTitle == "TotalDrop")
    }

    @Test("Projects offer_ready -> acceptOffer -> progress -> done lifecycle")
    @MainActor
    func receiveOfferAcceptAndCompletionLifecycle() {
        let store = makeIsolatedStore()
        defer { store.resetAll() }
        let mock = MockSessionBridge()
        let model = MacAppModel(
            bridge: mock,
            settingsStore: store,
            preferredLanguages: ["ar-SA"],
            numericLocale: "ar_SA"
        )
        #expect(model.layoutDirection == .rightToLeft)
        #expect(model.setDestinationFolder(FileManager.default.temporaryDirectory.resolvingSymlinksInPath()))

        model.receiveInputCode = "7-harbor-rocket"
        model.startReceiveConnection()
        #expect(model.phase == .connecting(code: "7-harbor-rocket"))

        model.applySessionEvent(
            .offerReady(
                files: 1,
                dirs: 0,
                totalBytes: 2048,
                formattedSize: "2 kB",
                isText: false,
                headline: "Incoming files",
                summaryLine: "1 file · 2 kB",
                topLevelNames: ["report<U+202E>fdp.app"],
                remainingNames: 0,
                moreNamesLine: nil,
                hasHiddenControls: true,
                verificationWords: ["able", "acid", "aged", "also"],
                joinedWordsLtr: "\u{2066}able · acid · aged · also\u{2069}"
            )
        )
        #expect(model.phase.bridgeActivityName == "offer_pending")

        model.acceptPendingOffer()
        #expect(mock.acceptedHandles.count == 1)

        model.applySessionEvent(
            .progress(
                doneBytes: 1024,
                totalBytes: 2048,
                percentValue: 50,
                percentText: "50%",
                doneBytesText: "1 kB",
                totalBytesText: "2 kB",
                fractionText: "1 kB / 2 kB",
                menuBarLabel: "50% · 1 kB"
            )
        )
        #expect(model.menuBarStatusTitle == "50% · 1 kB")
        #expect(model.phase.beamDropMarkState == .active)

        model.applySessionEvent(
            .done(
                filesOk: 1,
                filesFailed: 0,
                bytes: 2048,
                formattedBytes: "2 kB",
                summaryText: "Saved to TotalDrop",
                isText: false,
                savedTo: "/Users/ada/Downloads/TotalDrop",
                placed: ["report.pdf"],
                receivedText: nil,
                sanitizedText: nil,
                textShortened: false,
                textHadHiddenControls: false
            )
        )
        #expect(!model.phase.isBusy)
        #expect(model.phase.beamDropMarkState == .completed)
        #expect(model.menuBarStatusTitle == "TotalDrop")
        #expect(mock.destroyedHandles.count == 1)
    }

    @Test("Rejects non-file HTTPS URLs in addSharedFileURLs via Rust")
    @MainActor
    func rejectsNonFileURLsInSharedBatch() throws {
        let store = makeIsolatedStore()
        defer { store.resetAll() }
        let mock = MockSessionBridge()
        let model = MacAppModel(
            bridge: mock,
            settingsStore: store,
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )
        let remoteOne = try #require(URL(string: "https://totaldrop.app/r#7-harbor-rocket"))
        let localFile = URL(fileURLWithPath: "/Users/ada/Documents/Notes.txt")
        model.addSharedFileURLs([remoteOne, localFile], verifyOnDisk: false)
        #expect(model.selectedFiles == [localFile])
        #expect(model.transientBanner != nil)
    }

    @Test("Handoff store writes 0600 single-use files and enforces Rust TTL, text, and busy guards")
    @MainActor
    func handoffStoreAtomicPermissionsAndRustRouting() throws {
        let store = makeIsolatedStore()
        defer { store.resetAll() }

        let tempDir = FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("totaldrop-handoff-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let handoffFile = tempDir.appendingPathComponent("handoff.json", isDirectory: false)
        let handoffStore = MacHandoffStore(fileURL: handoffFile, appGroupSuite: nil)
        let mock = MockSessionBridge()
        let model = MacAppModel(
            bridge: mock,
            settingsStore: store,
            handoffStore: handoffStore,
            notificationService: MacNotificationService(bridge: mock, isAppBundleRuntime: false),
            isAppForegroundProvider: { false },
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )

        let now: UInt64 = 1_760_000_500
        let encodedFiles = try #require(
            mock.encodeHandoff(
                kind: "files",
                items: [
                    "file:///Users/ada/A/Cafe%CC%81.pdf",
                    "file:///Users/ada/B/caf%C3%A9.pdf",
                ],
                text: nil,
                url: nil,
                nowUnixSecs: now
            )
        )
        #expect(encodedFiles.ok)
        let rawEnvelope = try #require(encodedFiles.envelopeJson)
        #expect(handoffStore.writeEnvelope(rawEnvelope))

        // Verify strict owner-only 0600 permissions on handoff.json.
        let attrs = try FileManager.default.attributesOfItem(atPath: handoffFile.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        // Single-use consumption deletes handoff.json and applies Rust APFS NFD deduplication.
        model.ingestPendingFinderShareHandoff(nowUnixSecs: now + 5, verifyOnDisk: false)
        #expect(!FileManager.default.fileExists(atPath: handoffFile.path))
        #expect(model.selectedTab == .send)
        #expect(!model.sendTextMode)
        #expect(model.selectedFiles.count == 1)
        #expect(model.transientBanner != nil)

        // Expired handoff envelope (> 120s TTL) is discarded without modifying files and shows a notice.
        #expect(handoffStore.writeEnvelope(rawEnvelope))
        model.clearSelectedFiles()
        model.transientBanner = nil
        model.ingestPendingFinderShareHandoff(nowUnixSecs: now + 300, verifyOnDisk: false)
        #expect(model.selectedFiles.isEmpty)
        #expect(model.transientBanner == model.t("sendAddFailed", fallback: "The files could not be added."))

        // External text handoff via Services switches cleanly to Send Text mode and flags Bidi.
        model.handleExternalSharedText("hello\u{202E}service")
        #expect(model.selectedTab == .send)
        #expect(model.sendTextMode)
        #expect(model.textPayload == "hello\u{202E}service")
        #expect(model.sendTextCheck?.hasHiddenControls == true)

        // Busy session preserves active transfer and surfaces localized shareBusy notice.
        model.beginSend()
        #expect(model.phase.isBusy)
        model.handleExternalSharedText("should-not-overwrite")
        #expect(model.textPayload == "hello\u{202E}service")
        #expect(model.transientBanner != nil)
        model.stopActiveTransfer()
    }

    @Test("Notification service suppresses foreground, never leaks plaintext or technical errors, and sanitizes Bidi")
    @MainActor
    func privacyHardenedBackgroundNotifications() throws {
        @MainActor
        final class PlanRecorder {
            var plans: [RustNotificationPlan] = []
            var appIsForeground: Bool = true
        }

        let store = makeIsolatedStore()
        defer { store.resetAll() }
        let mock = MockSessionBridge()
        let recorder = PlanRecorder()
        let notifService = MacNotificationService(
            bridge: mock,
            isAppBundleRuntime: false,
            onPlanEvaluated: { plan in
                recorder.plans.append(plan)
            }
        )
        let model = MacAppModel(
            bridge: mock,
            settingsStore: store,
            notificationService: notifService,
            isAppForegroundProvider: { recorder.appIsForeground },
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )

        // 1. Foreground app suppresses notifications completely.
        recorder.appIsForeground = true
        model.receiveInputCode = "7-harbor-rocket"
        model.startReceiveConnection()
        model.applySessionEvent(
            .offerReady(
                files: 1,
                dirs: 0,
                totalBytes: 512,
                formattedSize: "512 B",
                isText: false,
                headline: "Incoming files",
                summaryLine: "invoice\u{202E}fdp.app · 512 B",
                topLevelNames: ["invoice<U+202E>fdp.app"],
                remainingNames: 0,
                moreNamesLine: nil,
                hasHiddenControls: true,
                verificationWords: ["able", "acid", "aged", "also"],
                joinedWordsLtr: "\u{2066}able · acid · aged · also\u{2069}"
            )
        )
        #expect(recorder.plans.count == 1)
        #expect(recorder.plans[0].shouldDeliver == false)

        // 2. Background received text NEVER leaks secret plaintext into Notification Center.
        recorder.appIsForeground = false
        model.applySessionEvent(
            .done(
                filesOk: 1,
                filesFailed: 0,
                bytes: 32,
                formattedBytes: "32 B",
                summaryText: "Text received and verified",
                isText: true,
                savedTo: nil,
                placed: [],
                receivedText: "TOP_SECRET_PASSPHRASE_999",
                sanitizedText: "TOP_SECRET_PASSPHRASE_999",
                textShortened: false,
                textHadHiddenControls: false
            )
        )
        #expect(recorder.plans.count == 2)
        #expect(recorder.plans[1].shouldDeliver == true)
        #expect(recorder.plans[1].identifier == "totaldrop.mac.done")
        #expect(!recorder.plans[1].body.contains("TOP_SECRET_PASSPHRASE"))
        #expect(!recorder.plans[1].title.contains("TOP_SECRET_PASSPHRASE"))

        // 3. Background failure NEVER leaks English technical detail.
        model.receiveInputCode = "7-harbor-rocket"
        model.startReceiveConnection()
        model.applySessionEvent(
            .failed(
                headlineKey: "errorOther",
                headline: "Something went wrong.",
                cause: nil,
                technicalDetail: "QUIC_INTERNAL_SOCKET_PANIC_42"
            )
        )
        #expect(recorder.plans.count == 3)
        #expect(recorder.plans[2].shouldDeliver == true)
        #expect(recorder.plans[2].identifier == "totaldrop.mac.failed")
        #expect(!recorder.plans[2].body.contains("QUIC_INTERNAL_SOCKET_PANIC_42"))

        // 4. Background file offer sanitizes Bidi spoofing in notification body.
        model.receiveInputCode = "7-harbor-rocket"
        model.startReceiveConnection()
        model.applySessionEvent(
            .offerReady(
                files: 1,
                dirs: 0,
                totalBytes: 512,
                formattedSize: "512 B",
                isText: false,
                headline: "Incoming files",
                summaryLine: "invoice\u{202E}fdp.app · 512 B",
                topLevelNames: ["invoice<U+202E>fdp.app"],
                remainingNames: 0,
                moreNamesLine: nil,
                hasHiddenControls: true,
                verificationWords: ["able", "acid", "aged", "also"],
                joinedWordsLtr: "\u{2066}able · acid · aged · also\u{2069}"
            )
        )
        #expect(recorder.plans.count == 4)
        #expect(recorder.plans[3].shouldDeliver == true)
        #expect(recorder.plans[3].body.contains("<U+202E>"))
        model.stopActiveTransfer()
    }

    @Test("Rust lifecycle policy enforces keep-awake and quit confirmation across all 9 phases")
    @MainActor
    func rustLifecyclePolicyAllPhases() {
        let store = makeIsolatedStore()
        defer { store.resetAll() }
        let mock = MockSessionBridge()
        let model = MacAppModel(
            bridge: mock,
            settingsStore: store,
            notificationService: MacNotificationService(bridge: mock, isAppBundleRuntime: false),
            isAppForegroundProvider: { true },
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )

        let activePhases: [MacTransferPhase] = [
            .preparing,
            .waitingForReceiver(code: "7-harbor-rocket", universalLink: "https://totaldrop.app/r#7-harbor-rocket", shareMessage: "Code"),
            .waitingForAccept(words: ["able", "acid", "aged", "also"]),
            .connecting(code: "7-harbor-rocket"),
            .offerPending(
                files: 1,
                dirs: 0,
                totalBytes: 100,
                formattedSize: "100 B",
                isText: false,
                headline: "Incoming files",
                summaryLine: "1 file",
                words: ["able", "acid", "aged", "also"],
                topLevelNames: ["a.txt"],
                moreNamesLine: nil,
                hasHiddenControls: false
            ),
            .declining,
            .transferring(
                doneBytes: 50,
                totalBytes: 100,
                percent: 50,
                percentText: "50%",
                fractionText: "50 B / 100 B",
                menuBarLabel: "50%",
                words: ["able", "acid", "aged", "also"]
            ),
        ]

        for active in activePhases {
            model.phase = active
            let policy = model.evaluateLifecyclePolicy()
            #expect(policy.ok)
            #expect(policy.holdWakeLock)
            #expect(policy.confirmOnQuit)
            #expect(policy.quitTitle != nil)
            #expect(policy.keepGoingLabel != nil)
            #expect(policy.stopLabel != nil)
        }

        let idlePhases: [MacTransferPhase] = [
            .idle,
            .completed(
                summaryText: "Done",
                filesFailed: 0,
                savedFolder: nil,
                receivedText: nil,
                sanitizedText: nil,
                textShortened: false,
                textHadHiddenControls: false
            ),
            .failed(headline: "Failed", cause: nil, technicalDetail: ""),
        ]

        for idle in idlePhases {
            model.phase = idle
            let policy = model.evaluateLifecyclePolicy()
            #expect(policy.ok)
            #expect(!policy.holdWakeLock)
            #expect(!policy.confirmOnQuit)
            #expect(policy.quitTitle == nil)
        }
    }

    @Test("stopActiveTransfer awaits bounded stop-notice window before calling destroySession")
    @MainActor
    func stopActiveTransferAwaitsBoundedStopNoticeBeforeDestroy() async {
        let store = makeIsolatedStore()
        defer { store.resetAll() }
        let mock = MockSessionBridge()
        let model = MacAppModel(
            bridge: mock,
            settingsStore: store,
            notificationService: MacNotificationService(bridge: mock, isAppBundleRuntime: false),
            isAppForegroundProvider: { true },
            preferredLanguages: ["en-US"],
            numericLocale: "en_US",
            stopNoticeGraceDuration: .milliseconds(120)
        )
        model.receiveInputCode = "7-harbor-rocket"
        model.startReceiveConnection()
        #expect(model.phase == .connecting(code: "7-harbor-rocket"))

        model.stopActiveTransfer()
        #expect(model.phase == .idle)
        #expect(mock.stoppedHandles == [100])
        #expect(mock.destroyedHandles.isEmpty)

        mock.queuedEvents[100] = [
            .failed(
                headlineKey: "errorStopped",
                headline: "Stopped.",
                cause: nil,
                technicalDetail: "stopped"
            ),
        ]
        await model.awaitPendingTeardowns()
        #expect(mock.destroyedHandles == [100])
        #expect(mock.pollDestroyForceFlags == [false])
    }

    @Test("stopActiveTransfer waits for pollDestroySession and force-aborts on timeout path")
    @MainActor
    func stopActiveTransferWaitsForPollDestroyAndForceAbortsOnTimeout() async {
        let mock = MockSessionBridge()
        mock.destroyPollRemaining[100] = 2
        let model = MacAppModel(
            bridge: mock,
            preferredLanguages: ["en-US"],
            numericLocale: "en_US",
            stopNoticeGraceDuration: .milliseconds(60)
        )
        model.receiveInputCode = "7-harbor-rocket"
        model.startReceiveConnection()

        model.stopActiveTransfer()
        await model.awaitPendingTeardowns()
        #expect(mock.destroyedHandles == [100])
        #expect(mock.pollDestroyForceFlags == [true, true, true])
    }

    @Test("stopActiveTransfer escalates to forced abort at deadline and awaits cleanup ack")
    @MainActor
    func stopActiveTransferAwaitsForcedCleanupAcknowledgmentPastGraceDeadline() async {
        let mock = MockSessionBridge()
        mock.destroyPollRemaining[100] = 5
        let model = MacAppModel(
            bridge: mock,
            preferredLanguages: ["en-US"],
            numericLocale: "en_US",
            stopNoticeGraceDuration: .milliseconds(25)
        )
        model.receiveInputCode = "7-harbor-rocket"
        model.startReceiveConnection()

        mock.queuedEvents[100] = [
            .failed(
                headlineKey: "errorStopped",
                headline: "Stopped.",
                cause: nil,
                technicalDetail: "stopped"
            ),
        ]
        model.stopActiveTransfer()
        await model.awaitPendingTeardowns()
        #expect(mock.destroyedHandles == [100])
        #expect(mock.pollDestroyForceFlags.first == false)
        #expect(mock.pollDestroyForceFlags.contains(true))
        #expect(mock.pollDestroyForceFlags.count == 6)
    }

    @Test("Default relay URL matches core /v0/relay path")
    @MainActor
    func defaultRelayMatchesCorePath() {
        let store = makeIsolatedStore()
        defer { store.resetAll() }
        let mock = MockSessionBridge()
        let model = MacAppModel(
            bridge: mock,
            settingsStore: store,
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )
        #expect(model.relayServer == "wss://relay.totaldrop.app/v0/relay")
        #expect(MacAppModel.defaultRelayServer == "wss://relay.totaldrop.app/v0/relay")
        #expect(MacSettingsSnapshot.defaultRelayServer == "wss://relay.totaldrop.app/v0/relay")
    }

    @Test("NDJSON decode errors emit a terminal failed event without leaking raw payload")
    func malformedNDJSONEmitsTerminalFailedEvent() {
        let secret = "TOP-SECRET-TOKEN-12345"
        let malformed = "{\"event\":\"done\",\"received_text\":\"\(secret)\"\n"
        let events = LiveRustMacBridge.decodeNDJSONEvents(malformed)
        #expect(events.count == 1)
        if case .failed(let key, _, _, let detail) = events.first {
            #expect(key == "errorOther")
            #expect(!detail.contains(secret))
        } else {
            Issue.record("expected .failed event for malformed NDJSON, got \(events)")
        }

        let unknown = "{\"event\":\"unknown_future_event\",\"payload\":\"\(secret)\"}\n"
        let unknownEvents = LiveRustMacBridge.decodeNDJSONEvents(unknown)
        #expect(unknownEvents.count == 1)
        if case .failed(_, _, _, let detail) = unknownEvents.first {
            #expect(!detail.contains(secret))
        } else {
            Issue.record("expected .failed event for unrecognized event type")
        }
    }

    @Test("Offer accept and decline actions are single-use and ignore double taps")
    @MainActor
    func offerDecisionsAreSingleUse() {
        let store1 = makeIsolatedStore()
        let store2 = makeIsolatedStore()
        defer {
            store1.resetAll()
            store2.resetAll()
        }
        let mock = MockSessionBridge()
        let model = MacAppModel(
            bridge: mock,
            settingsStore: store1,
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )
        #expect(model.setDestinationFolder(FileManager.default.temporaryDirectory.resolvingSymlinksInPath()))
        model.receiveInputCode = "7-harbor-rocket"
        model.startReceiveConnection()
        model.applySessionEvent(
            .offerReady(
                files: 1,
                dirs: 0,
                totalBytes: 512,
                formattedSize: "512 B",
                isText: false,
                headline: "Incoming files",
                summaryLine: "1 file · 512 B",
                topLevelNames: ["a.txt"],
                remainingNames: 0,
                moreNamesLine: nil,
                hasHiddenControls: false,
                verificationWords: ["able", "acid", "aged", "also"],
                joinedWordsLtr: "\u{2066}able · acid · aged · also\u{2069}"
            )
        )
        model.acceptPendingOffer()
        if case .transferring = model.phase {
            // Expected immediate transition out of .offerPending.
        } else {
            Issue.record("expected .transferring immediately after acceptPendingOffer, got \(model.phase)")
        }
        // Second tap on Accept or Decline must be a no-op and must not fail/cancel.
        model.acceptPendingOffer()
        model.declinePendingOffer()
        #expect(mock.acceptedHandles.count == 1)
        #expect(mock.declinedHandles.isEmpty)
        #expect(mock.stoppedHandles.isEmpty)
        model.stopActiveTransfer()

        // Decline path is also single-use.
        let declineMock = MockSessionBridge()
        let declineModel = MacAppModel(
            bridge: declineMock,
            settingsStore: store2,
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )
        declineModel.receiveInputCode = "8-harbor-rocket"
        declineModel.startReceiveConnection()
        declineModel.applySessionEvent(
            .offerReady(
                files: 1,
                dirs: 0,
                totalBytes: 12,
                formattedSize: "12 B",
                isText: true,
                headline: "Incoming text",
                summaryLine: "12 B",
                topLevelNames: [],
                remainingNames: 0,
                moreNamesLine: nil,
                hasHiddenControls: false,
                verificationWords: ["able", "acid", "aged", "also"],
                joinedWordsLtr: "\u{2066}able · acid · aged · also\u{2069}"
            )
        )
        declineModel.declinePendingOffer()
        #expect(declineModel.phase == .declining)
        declineModel.declinePendingOffer()
        declineModel.acceptPendingOffer()
        #expect(declineMock.declinedHandles.count == 1)
        #expect(declineMock.acceptedHandles.isEmpty)
        declineModel.stopActiveTransfer()
    }

    @Test("Done event distinguishes full success, localized partial failure, and total verification failure")
    @MainActor
    func doneEventHandlesFilesFailed() {
        let store = makeIsolatedStore()
        defer { store.resetAll() }
        let mock = MockSessionBridge()
        let model = MacAppModel(
            bridge: mock,
            settingsStore: store,
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )

        // Partial file transfer: 2 ok, 1 failed -> completed with filesFailed == 1,
        // preserving Rust-localized summaryText and savedFolder access.
        model.receiveInputCode = "7-harbor-rocket"
        model.startReceiveConnection()
        let localizedPartial = "2 items · 4.1 kB · One file did not arrive intact and was discarded."
        model.applySessionEvent(
            .done(
                filesOk: 2,
                filesFailed: 1,
                bytes: 4096,
                formattedBytes: "4 kB",
                summaryText: localizedPartial,
                isText: false,
                savedTo: "/Users/ada/Downloads/TotalDrop",
                placed: ["a.txt", "b.txt"],
                receivedText: nil,
                sanitizedText: nil,
                textShortened: false,
                textHadHiddenControls: false
            )
        )
        if case .completed(let summary, let failed, let folder, _, _, _, _) = model.phase {
            #expect(failed == 1)
            #expect(summary == localizedPartial)
            #expect(folder?.path == "/Users/ada/Downloads/TotalDrop")
            #expect(model.phase.beamDropMarkState == .resting)
        } else {
            Issue.record("expected partial .completed phase, got \(model.phase)")
        }

        // All entries failed (including failed single text): must enter .failed, never .completed.
        model.receiveInputCode = "8-harbor-rocket"
        model.startReceiveConnection()
        model.applySessionEvent(
            .done(
                filesOk: 0,
                filesFailed: 1,
                bytes: 64,
                formattedBytes: "64 B",
                summaryText: "",
                isText: true,
                savedTo: nil,
                placed: [],
                receivedText: nil,
                sanitizedText: nil,
                textShortened: false,
                textHadHiddenControls: false
            )
        )
        if case .failed = model.phase {
            // Expected failure state.
        } else {
            Issue.record("expected .failed phase when filesOk == 0 and filesFailed == 1, got \(model.phase)")
        }
    }

    @Test("beginSend checks Rust MAX_TEXT boundary and shows localized limit message when oversized")
    @MainActor
    func beginSendChecksRustMaxTextLimit() throws {
        let store = makeIsolatedStore()
        defer { store.resetAll() }
        let mock = MockSessionBridge()
        let model = MacAppModel(
            bridge: mock,
            settingsStore: store,
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )
        let maxBytes = try #require(model.l10n.maxTextBytes)
        #expect(maxBytes == 1_048_576)

        model.sendTextMode = true
        // Oversized by 1 byte -> localized limit message, no FFI send started.
        model.textPayload = String(repeating: "a", count: Int(maxBytes) + 1)
        model.beginSend()
        if case .failed(let headline, _, _) = model.phase {
            #expect(headline == model.l10n.textTooLongMessage)
            #expect(headline.contains("1.0 MB"))
            #expect(mock.startedSendTexts.isEmpty)
        } else {
            Issue.record("expected .failed for oversized text, got \(model.phase)")
        }

        // Exact MAX_TEXT bytes remains valid and starts send.
        model.resetCompletedOrFailed()
        model.textPayload = String(repeating: "a", count: Int(maxBytes))
        model.beginSend()
        #expect(model.phase == .preparing)
        #expect(mock.startedSendTexts.count == 1)
        model.stopActiveTransfer()
    }

    @Test("FinderShareExtension bundle payload decodes live Rust totaldrop_mac_ui_bundle_json with camelCase isRtl for ar, tr, and en")
    func finderShareExtensionBundleDecodesLiveRustArabicTurkishEnglish() throws {
        struct ShareExtensionBundleTestPayload: Decodable, Sendable {
            let locale: String
            let isRtl: Bool
            let strings: [String: String]

            enum CodingKeys: String, CodingKey {
                case locale
                case isRtl
                case strings
            }
        }

        func fetchRawBundle(languages: [String], numericLocale: String) throws -> String {
            let langsData = try JSONEncoder().encode(languages)
            let langsJSON = try #require(String(data: langsData, encoding: .utf8))
            let raw: String? = langsJSON.withCString { langsPtr in
                numericLocale.withCString { numPtr in
                    guard let ptr = totaldrop_mac_ui_bundle_json(langsPtr, numPtr) else { return nil }
                    defer { totaldrop_mac_string_free(ptr) }
                    return String(cString: ptr)
                }
            }
            return try #require(raw)
        }

        let arRaw = try fetchRawBundle(languages: ["ar-SA"], numericLocale: "ar_SA")
        #expect(arRaw.contains("\"isRtl\""))
        #expect(!arRaw.contains("\"is_rtl\""))
        let arBundle = try JSONDecoder().decode(ShareExtensionBundleTestPayload.self, from: Data(arRaw.utf8))
        #expect(arBundle.locale == "ar")
        #expect(arBundle.isRtl == true)
        #expect(arBundle.strings["sendTitle"] != nil)
        #expect(arBundle.strings["sendTitle"] != "Send files")

        let trRaw = try fetchRawBundle(languages: ["tr-TR"], numericLocale: "tr_TR")
        let trBundle = try JSONDecoder().decode(ShareExtensionBundleTestPayload.self, from: Data(trRaw.utf8))
        #expect(trBundle.locale == "tr")
        #expect(trBundle.isRtl == false)
        #expect(trBundle.strings["sendTitle"] != nil)
        #expect(trBundle.strings["sendTitle"] != "Send files")

        let enRaw = try fetchRawBundle(languages: ["en-US"], numericLocale: "en_US")
        let enBundle = try JSONDecoder().decode(ShareExtensionBundleTestPayload.self, from: Data(enRaw.utf8))
        #expect(enBundle.locale == "en")
        #expect(enBundle.isRtl == false)
        #expect(enBundle.strings["sendTitle"] != nil)
    }

    @Test("MacHandoffStore enforces 0700/0600 permissions, O_NOFOLLOW symlink rejection, and 1 MiB size cap")
    func handoffStoreRejectsSymlinksAndOversizedPayloads() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("totaldrop-handoff-sec-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempDir) }

        let targetDir = tempDir.appendingPathComponent("TotalDrop", isDirectory: true)
        let handoffFile = targetDir.appendingPathComponent("handoff.json", isDirectory: false)
        let handoffStore = MacHandoffStore(fileURL: handoffFile)

        // 1. Atomic write enforces 0700 directory and 0600 file permissions.
        #expect(handoffStore.writeEnvelope("{\"ok\":true}"))
        let dirAttrs = try fm.attributesOfItem(atPath: targetDir.path)
        let dirPerm = (dirAttrs[.posixPermissions] as? NSNumber)?.intValue ?? -1
        #expect((dirPerm & 0o777) == 0o700)
        let fileAttrs = try fm.attributesOfItem(atPath: handoffFile.path)
        let filePerm = (fileAttrs[.posixPermissions] as? NSNumber)?.intValue ?? -1
        #expect((filePerm & 0o777) == 0o600)
        #expect(handoffStore.consumeEnvelope() == "{\"ok\":true}")
        #expect(handoffStore.consumeEnvelope() == nil)

        // 2. Symlink at handoff.json is rejected (O_NOFOLLOW) and never reads target.
        let secret = tempDir.appendingPathComponent("secret.txt", isDirectory: false)
        try Data("DO_NOT_READ_SECRET".utf8).write(to: secret)
        try fm.createSymbolicLink(at: handoffFile, withDestinationURL: secret)
        #expect(handoffStore.consumeEnvelope() == nil)
        #expect(fm.fileExists(atPath: secret.path))

        // 3. Oversized (> 1 MiB) handoff file is rejected and unlinked.
        let oversized = Data(repeating: 0x41, count: MacHandoffStore.maxEnvelopeBytes + 64)
        try oversized.write(to: handoffFile)
        #expect(handoffStore.consumeEnvelope() == nil)
        #expect(!fm.fileExists(atPath: handoffFile.path))
    }

    @Test("handleIncomingURL ignores file:// URLs without showing a false invalid-code banner")
    @MainActor
    func handleIncomingURLIgnoresFileURLs() {
        let store = makeIsolatedStore()
        defer { store.resetAll() }
        let mock = MockSessionBridge()
        let model = MacAppModel(
            bridge: mock,
            settingsStore: store,
            notificationService: MacNotificationService(bridge: mock, isAppBundleRuntime: false),
            isAppForegroundProvider: { true },
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )
        let droppedFile = URL(fileURLWithPath: "/Users/ada/Desktop/Report.pdf")
        model.handleIncomingURL(droppedFile)
        #expect(model.transientBanner == nil)
        #expect(model.phase == .idle)
    }

    @Test("Handoff open_receive fills code without auto-connecting (T19) and file/text handoffs never auto-start send")
    @MainActor
    func handoffNeverAutoStartsReceiveOrSend() throws {
        let store = makeIsolatedStore()
        defer { store.resetAll() }
        let mock = MockSessionBridge()
        let model = MacAppModel(
            bridge: mock,
            settingsStore: store,
            notificationService: MacNotificationService(bridge: mock, isAppBundleRuntime: false),
            isAppForegroundProvider: { true },
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )
        let now: UInt64 = 1_760_000_500

        // 1. URL handoff fills receiveInputCode only; zero network connect (T19).
        let encodedURL = try #require(
            mock.encodeHandoff(
                kind: "url",
                items: [],
                text: nil,
                url: "https://totaldrop.app/r#7-harbor-rocket",
                nowUnixSecs: now
            )
        )
        let urlEnvelope = try #require(encodedURL.envelopeJson)
        model.ingestHandoffEnvelope(urlEnvelope, nowUnixSecs: now + 1, verifyOnDisk: false)
        #expect(model.selectedTab == .receive)
        #expect(model.receiveInputCode == "7-harbor-rocket")
        #expect(model.phase == .idle)
        #expect(mock.startedReceives.isEmpty)

        // 2. Files handoff only populates selectedFiles; never starts a send.
        let encodedFiles = try #require(
            mock.encodeHandoff(
                kind: "files",
                items: ["file:///Users/ada/Documents/Notes.txt"],
                text: nil,
                url: nil,
                nowUnixSecs: now
            )
        )
        let filesEnvelope = try #require(encodedFiles.envelopeJson)
        model.ingestHandoffEnvelope(filesEnvelope, nowUnixSecs: now + 1, verifyOnDisk: false)
        #expect(model.selectedTab == .send)
        #expect(!model.sendTextMode)
        #expect(model.selectedFiles.count == 1)
        #expect(model.phase == .idle)
        #expect(mock.startedSendFiles.isEmpty)

        // 3. Text handoff only fills textPayload; never starts a send.
        let encodedText = try #require(
            mock.encodeHandoff(
                kind: "text",
                items: [],
                text: "Hello from Share Extension",
                url: nil,
                nowUnixSecs: now
            )
        )
        let textEnvelope = try #require(encodedText.envelopeJson)
        model.ingestHandoffEnvelope(textEnvelope, nowUnixSecs: now + 1, verifyOnDisk: false)
        #expect(model.selectedTab == .send)
        #expect(model.sendTextMode)
        #expect(model.textPayload == "Hello from Share Extension")
        #expect(model.phase == .idle)
        #expect(mock.startedSendTexts.isEmpty)
    }

    @Test("Handoff permission refusal surfaces a localized banner instead of silently dropping the share")
    @MainActor
    func handoffPermissionRefusalSurfacesUserNotice() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("totaldrop-handoff-perm-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let primaryFile = tempDir.appendingPathComponent("primary.json", isDirectory: false)
        let restrictedFile = tempDir.appendingPathComponent("restricted.json", isDirectory: false)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: restrictedFile.path)
            try? fm.removeItem(at: tempDir)
        }

        try Data("{\"version\":1}".utf8).write(to: restrictedFile)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: restrictedFile.path)

        let handoffStore = MacHandoffStore(
            fileURL: primaryFile,
            appGroupSuite: nil,
            fallbackURLs: [restrictedFile]
        )
        #expect(handoffStore.consumeEnvelopeDetailed() == .permissionDenied(path: restrictedFile.path))

        let store = makeIsolatedStore()
        defer { store.resetAll() }
        let mock = MockSessionBridge()
        let model = MacAppModel(
            bridge: mock,
            settingsStore: store,
            handoffStore: handoffStore,
            notificationService: MacNotificationService(bridge: mock, isAppBundleRuntime: false),
            isAppForegroundProvider: { true },
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )
        model.ingestPendingFinderShareHandoff(nowUnixSecs: 1_760_000_500, verifyOnDisk: false)
        #expect(model.transientBanner != nil)
        #expect(!(model.transientBanner ?? "").isEmpty)
        #expect(model.phase == .idle)
    }

    @Test("MacHandoffStore claims atomically so a new envelope published during consumption is preserved")
    func handoffStoreAtomicClaimPreservesConcurrentEnvelope() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("totaldrop-handoff-race-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempDir) }

        let targetDir = tempDir.appendingPathComponent("TotalDrop", isDirectory: true)
        let handoffFile = targetDir.appendingPathComponent("handoff.json", isDirectory: false)
        let hostStore = MacHandoffStore(fileURL: handoffFile)
        let extensionStore = MacHandoffStore(fileURL: handoffFile)

        let envelopeA = "{\"version\":1,\"kind\":\"text\",\"text\":\"first\"}"
        let envelopeB = "{\"version\":1,\"kind\":\"text\",\"text\":\"second\"}"

        #expect(extensionStore.writeEnvelope(envelopeA))

        var publishedSecond = false
        let firstResult = hostStore.consumeEnvelopeDetailed(afterClaimForTesting: {
            publishedSecond = extensionStore.writeEnvelope(envelopeB)
        })

        #expect(publishedSecond)
        #expect(firstResult == .envelope(envelopeA))
        #expect(fm.fileExists(atPath: handoffFile.path))

        let secondResult = hostStore.consumeEnvelopeDetailed()
        #expect(secondResult == .envelope(envelopeB))
        #expect(hostStore.consumeEnvelopeDetailed() == .empty)
        #expect(try fm.contentsOfDirectory(atPath: targetDir.path).isEmpty)
    }

    @Test("MacHandoffStore returns permissionDenied without consuming when parent directory denies removal")
    func handoffStoreReturnsPermissionDeniedWhenParentDeniesRemoval() throws {
        guard Darwin.geteuid() != 0 else { return }

        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("totaldrop-handoff-dirperm-\(UUID().uuidString)", isDirectory: true)
        let targetDir = tempDir.appendingPathComponent("TotalDrop", isDirectory: true)
        let handoffFile = targetDir.appendingPathComponent("handoff.json", isDirectory: false)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: targetDir.path)
            try? fm.removeItem(at: tempDir)
        }

        let handoffStore = MacHandoffStore(fileURL: handoffFile)
        let envelope = "{\"version\":1,\"kind\":\"text\",\"text\":\"protected\"}"
        #expect(handoffStore.writeEnvelope(envelope))

        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: targetDir.path)
        #expect(handoffStore.consumeEnvelopeDetailed() == .permissionDenied(path: handoffFile.path))
        #expect(handoffStore.consumeEnvelope() == nil)
        #expect(fm.fileExists(atPath: handoffFile.path))

        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: targetDir.path)
        #expect(handoffStore.consumeEnvelopeDetailed() == .envelope(envelope))
        #expect(handoffStore.consumeEnvelopeDetailed() == .empty)
        #expect(try fm.contentsOfDirectory(atPath: targetDir.path).isEmpty)
    }

    @Test("handleOpenedURL routes file URLs to Send and totaldrop URLs to Receive")
    @MainActor
    func handleOpenedURLRoutesFileAndSchemeURLs() throws {
        let store = makeIsolatedStore()
        defer { store.resetAll() }
        let mock = MockSessionBridge()
        let model = MacAppModel(
            bridge: mock,
            settingsStore: store,
            handoffStore: MacHandoffStore(
                fileURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("td-openurl-\(UUID().uuidString).json"),
                appGroupSuite: nil
            ),
            notificationService: MacNotificationService(bridge: mock, isAppBundleRuntime: false),
            isAppForegroundProvider: { true },
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )

        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("totaldrop-openurl-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }
        let sampleFile = tempDir.appendingPathComponent("dock-drop.txt")
        try Data("hello".utf8).write(to: sampleFile)

        model.handleOpenedURL(sampleFile, verifyOnDisk: true)
        #expect(model.selectedTab == .send)
        #expect(!model.sendTextMode)
        #expect(model.selectedFiles.map(\.lastPathComponent) == ["dock-drop.txt"])
        #expect(model.phase == .idle)

        let receiveURL = try #require(URL(string: "totaldrop://r#7-harbor-rocket"))
        model.handleOpenedURL(receiveURL, verifyOnDisk: true)
        #expect(model.selectedTab == .receive)
        #expect(model.receiveInputCode == "7-harbor-rocket")
    }

    @Test("TotalDropAppDelegate queues file URLs received before attach and opens main window on attach")
    @MainActor
    func appDelegateQueuesOpenedFileURLsBeforeAttach() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("totaldrop-delegate-open-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }
        let sampleFile = tempDir.appendingPathComponent("open-with.txt")
        try Data("payload".utf8).write(to: sampleFile)

        let delegate = TotalDropAppDelegate()
        var openedWindowCount = 0
        var activateCount = 0
        delegate.setMainWindowOpener { openedWindowCount += 1 }
        delegate.setActivateAppHandlerForTesting { activateCount += 1 }

        delegate.application(NSApplication.shared, open: [sampleFile])
        #expect(openedWindowCount == 0)

        let store = makeIsolatedStore()
        defer { store.resetAll() }
        let mock = MockSessionBridge()
        let model = MacAppModel(
            bridge: mock,
            settingsStore: store,
            handoffStore: MacHandoffStore(
                fileURL: tempDir.appendingPathComponent("handoff.json"),
                appGroupSuite: nil
            ),
            notificationService: MacNotificationService(bridge: mock, isAppBundleRuntime: false),
            isAppForegroundProvider: { true },
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )
        delegate.attach(model: model)

        #expect(model.selectedTab == .send)
        #expect(model.selectedFiles.map(\.lastPathComponent) == ["open-with.txt"])
        #expect(openedWindowCount == 1)
        #expect(activateCount == 1)
    }

    @Test("TotalDropServicesProvider queues file and text services before attach and reopens window when attached")
    @MainActor
    func servicesProviderQueuesBeforeAttachAndReopensMainWindow() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("totaldrop-services-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }
        let sampleFile = tempDir.appendingPathComponent("service-file.txt")
        try Data("service-payload".utf8).write(to: sampleFile)

        let filePasteboard = NSPasteboard(name: NSPasteboard.Name("app.totaldrop.mac.tests.files.\(UUID().uuidString)"))
        defer { filePasteboard.releaseGlobally() }
        filePasteboard.clearContents()
        #expect(filePasteboard.writeObjects([sampleFile as NSURL]))

        let textPasteboard = NSPasteboard(name: NSPasteboard.Name("app.totaldrop.mac.tests.text.\(UUID().uuidString)"))
        defer { textPasteboard.releaseGlobally() }
        textPasteboard.clearContents()
        #expect(textPasteboard.setString("Shared via Services", forType: .string))

        var showWindowCount = 0
        var activateCount = 0
        let fileService = TotalDropServicesProvider(model: nil, activateApp: { activateCount += 1 })
        fileService.setShowMainWindowHandler { showWindowCount += 1 }
        var serviceError: NSString?
        fileService.sendFilesFromService(filePasteboard, userData: nil, error: &serviceError)
        #expect(showWindowCount == 0)

        let store = makeIsolatedStore()
        defer { store.resetAll() }
        let mock = MockSessionBridge()
        let fileModel = MacAppModel(
            bridge: mock,
            settingsStore: store,
            handoffStore: MacHandoffStore(
                fileURL: tempDir.appendingPathComponent("handoff-files.json"),
                appGroupSuite: nil
            ),
            notificationService: MacNotificationService(bridge: mock, isAppBundleRuntime: false),
            isAppForegroundProvider: { true },
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )
        fileService.attach(model: fileModel)
        #expect(fileModel.selectedTab == .send)
        #expect(!fileModel.sendTextMode)
        #expect(fileModel.selectedFiles.map(\.lastPathComponent) == ["service-file.txt"])
        #expect(showWindowCount == 1)
        #expect(activateCount == 1)

        // Calling again while attached (menu bar app with main window closed) reopens the window.
        var textShowCount = 0
        var textActivateCount = 0
        let textService = TotalDropServicesProvider(model: nil, activateApp: { textActivateCount += 1 })
        textService.setShowMainWindowHandler { textShowCount += 1 }
        textService.sendTextFromService(textPasteboard, userData: nil, error: &serviceError)

        let textStore = makeIsolatedStore()
        defer { textStore.resetAll() }
        let textModel = MacAppModel(
            bridge: mock,
            settingsStore: textStore,
            handoffStore: MacHandoffStore(
                fileURL: tempDir.appendingPathComponent("handoff-text.json"),
                appGroupSuite: nil
            ),
            notificationService: MacNotificationService(bridge: mock, isAppBundleRuntime: false),
            isAppForegroundProvider: { true },
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )
        textService.attach(model: textModel)
        #expect(textModel.selectedTab == .send)
        #expect(textModel.sendTextMode)
        #expect(textModel.textPayload == "Shared via Services")
        #expect(textShowCount == 1)
        #expect(textActivateCount == 1)

        textService.sendTextFromService(textPasteboard, userData: nil, error: &serviceError)
        #expect(textShowCount == 2)
        #expect(textActivateCount == 2)
        #expect(textModel.textPayload == "Shared via Services")
        #expect(textModel.transientBanner == textModel.t("sendClipboardKept", fallback: "The text already typed is kept; the clipboard was not used."))
    }

    @Test("Partial-failure notifications, idle open_send_text draft protection, and expired handoff notices behave correctly")
    @MainActor
    func partialFailureDraftGuardAndExpiredNotice() {
        let bridge = MockSessionBridge()
        let service = MacNotificationService(bridge: bridge, isAppBundleRuntime: false)
        let partial = service.notifyIfAppropriate(
            eventKind: "done",
            isSender: false,
            isText: false,
            filesFailed: 1,
            summary: "1 saved, 1 failed",
            appIsActive: false,
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )
        #expect(partial?.shouldDeliver == true)
        #expect(partial?.title == "Something went wrong.")
        #expect(partial?.body == "1 saved, 1 failed")

        let store = makeIsolatedStore()
        defer { store.resetAll() }
        let model = MacAppModel(
            bridge: bridge,
            settingsStore: store,
            notificationService: service,
            isAppForegroundProvider: { true },
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )

        // Idle non-empty draft is preserved when fresh shared text arrives.
        model.textPayload = "unsent draft"
        model.handleExternalSharedText("incoming share")
        #expect(model.selectedTab == .send)
        #expect(model.sendTextMode)
        #expect(model.textPayload == "unsent draft")
        #expect(model.transientBanner == model.t("sendClipboardKept", fallback: "The text already typed is kept; the clipboard was not used."))

        // Completed session does not treat leftover textPayload as an active unsent draft.
        model.phase = .completed(
            summaryText: "Sent",
            filesFailed: 0,
            savedFolder: nil,
            receivedText: nil,
            sanitizedText: nil,
            textShortened: false,
            textHadHiddenControls: false
        )
        model.handleExternalSharedText("fresh share after completion")
        #expect(model.phase == .idle)
        #expect(model.textPayload == "fresh share after completion")
        #expect(model.transientBanner == nil)

        // Expired handoff sets a localized notice banner.
        let now = MacAppModel.currentUnixSeconds()
        let stale = bridge.encodeHandoff(
            kind: "text",
            items: [],
            text: "stale",
            url: nil,
            nowUnixSecs: now > 600 ? now - 600 : 0
        )
        #expect(stale?.ok == true)
        if let envelope = stale?.envelopeJson {
            model.ingestHandoffEnvelope(envelope, nowUnixSecs: now, verifyOnDisk: false)
        }
        #expect(model.transientBanner == model.t("sendAddFailed", fallback: "The files could not be added."))
    }
}
