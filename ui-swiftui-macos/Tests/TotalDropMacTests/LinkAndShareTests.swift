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
}
