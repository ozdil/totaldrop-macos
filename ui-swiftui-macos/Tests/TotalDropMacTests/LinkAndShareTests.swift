// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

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
}

private func makeIsolatedStore() -> MacSettingsStore {
    let suite = "app.totaldrop.mac.tests.\(UUID().uuidString)"
    let store = MacSettingsStore(suiteName: suite)
    store.resetAll()
    return store
}

@Suite("TotalDropMac Rust FFI, Link, Finder, Persistence, L10n & Kose Tests")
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

    @Test("KoseMarkShape geometry and KoseMotionCurve match docs/design.md")
    @MainActor
    func koseMarkGeometryAndMotion() {
        let path = KoseMarkShape().path(in: CGRect(x: 0, y: 0, width: 112, height: 112))
        // Inside the square top-right corner (55..97, 15..57).
        #expect(path.contains(CGPoint(x: 95, y: 17)))
        // Inside the lower-left circular body around (55, 57) with radius 42.
        #expect(path.contains(CGPoint(x: 55, y: 97)))
        #expect(path.contains(CGPoint(x: 15, y: 57)))
        // Outside the top-left and bottom-right corners of the bounding square.
        #expect(!path.contains(CGPoint(x: 14, y: 16)))
        #expect(!path.contains(CGPoint(x: 96, y: 98)))

        // Stationary when idle or when Reduce Motion is active.
        #expect(KoseMotionCurve.rotationDegrees(elapsed: 0.3, active: false, reduceMotion: false) == 0.0)
        #expect(KoseMotionCurve.rotationDegrees(elapsed: 0.3, active: true, reduceMotion: true) == 0.0)

        // Exact 3.2s cycle checkpoints: 0.6s turn + 0.2s pause per 90-degree quarter.
        #expect(abs(KoseMotionCurve.rotationDegrees(elapsed: 0.0, active: true, reduceMotion: false) - 0.0) < 0.01)
        #expect(abs(KoseMotionCurve.rotationDegrees(elapsed: 0.3, active: true, reduceMotion: false) - 45.0) < 0.5)
        #expect(abs(KoseMotionCurve.rotationDegrees(elapsed: 0.6, active: true, reduceMotion: false) - 90.0) < 0.01)
        #expect(abs(KoseMotionCurve.rotationDegrees(elapsed: 0.75, active: true, reduceMotion: false) - 90.0) < 0.01)
        #expect(abs(KoseMotionCurve.rotationDegrees(elapsed: 1.4, active: true, reduceMotion: false) - 180.0) < 0.01)
        #expect(abs(KoseMotionCurve.rotationDegrees(elapsed: 2.2, active: true, reduceMotion: false) - 270.0) < 0.01)
        #expect(abs(KoseMotionCurve.rotationDegrees(elapsed: 3.2, active: true, reduceMotion: false) - 0.0) < 0.01)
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
            relay: "wss://relay.totaldrop.app",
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

    @Test("Routes incoming URL to Receive when idle and preserves active send when busy")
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
        #expect(idleModel.phase == .connecting(code: "7-harbor-rocket"))
        #expect(idleModel.phase.koseMarkState == .active)
        #expect(mock.startedReceives == ["7-harbor-rocket"])
        idleModel.stopActiveTransfer()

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
        #expect(busyModel.phase.koseMarkState == .resting)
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
        #expect(model.phase.koseMarkState == .active)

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
        #expect(model.phase.koseMarkState == .completed)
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

    @Test("stopActiveTransfer awaits bounded stop-notice window before calling destroySession")
    @MainActor
    func stopActiveTransferAwaitsBoundedStopNoticeBeforeDestroy() async {
        let store = makeIsolatedStore()
        defer { store.resetAll() }
        let mock = MockSessionBridge()
        let model = MacAppModel(
            bridge: mock,
            settingsStore: store,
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
    }
}
