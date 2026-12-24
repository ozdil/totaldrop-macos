// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation
import Testing
@testable import TotalDropMac

struct ReceiveQRDropTests {
    @Test("ReceiveView.firstSupportedQRImageURL skips non-images, remote URLs, directories, and symlinks")
    func receiveViewFiltersSupportedQRImageURLs() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("totaldrop-qr-select-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let dirDisguisedPath = tempDir.appendingPathComponent("folder.png", isDirectory: true).path
        try fm.createDirectory(atPath: dirDisguisedPath, withIntermediateDirectories: true)
        let dirWithoutSlash = URL(fileURLWithPath: dirDisguisedPath, isDirectory: false)

        let realCodePNG = tempDir.appendingPathComponent("code.png", isDirectory: false)
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]).write(to: realCodePNG)

        let symlinkPNG = tempDir.appendingPathComponent("link.png", isDirectory: false)
        try fm.createSymbolicLink(at: symlinkPNG, withDestinationURL: realCodePNG)

        let remotePNG = try #require(URL(string: "https://example.com/code.png"))
        let dirWithExt = URL(fileURLWithPath: "/tmp/folder.png", isDirectory: true)
        let textFile = URL(fileURLWithPath: "/tmp/notes.txt", isDirectory: false)
        let pdfFile = URL(fileURLWithPath: "/tmp/report.pdf", isDirectory: false)
        let noExtFile = URL(fileURLWithPath: "/tmp/image", isDirectory: false)
        let validPNG = URL(fileURLWithPath: "/tmp/code.PNG", isDirectory: false)
        let validHEIC = URL(fileURLWithPath: "/tmp/photo.heic", isDirectory: false)

        #expect(ReceiveView.firstSupportedQRImageURL(from: [remotePNG, dirWithExt, dirWithoutSlash, symlinkPNG, textFile, pdfFile, noExtFile]) == nil)
        #expect(ReceiveView.firstSupportedQRImageURL(from: [dirWithoutSlash, symlinkPNG, realCodePNG]) == realCodePNG)
        #expect(ReceiveView.firstSupportedQRImageURL(from: [remotePNG, textFile, validPNG, validHEIC]) == validPNG)
        #expect(ReceiveView.firstSupportedQRImageURL(from: [validHEIC]) == validHEIC)
    }

    @Test("ReceiveView.readBoundedQRImageData rejects symlinks, directories, empty files, and oversized files")
    func receiveViewReadBoundedQRImageDataEnforcesSafetyLimits() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("totaldrop-qr-read-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let validFile = tempDir.appendingPathComponent("valid.png", isDirectory: false)
        let payload = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        try payload.write(to: validFile)
        #expect(ReceiveView.readBoundedQRImageData(from: validFile, maxBytes: 16) == payload)

        let emptyFile = tempDir.appendingPathComponent("empty.png", isDirectory: false)
        try Data().write(to: emptyFile)
        #expect(ReceiveView.readBoundedQRImageData(from: emptyFile, maxBytes: 16) == nil)

        let oversizedFile = tempDir.appendingPathComponent("large.png", isDirectory: false)
        try Data(repeating: 0x42, count: 32).write(to: oversizedFile)
        #expect(ReceiveView.readBoundedQRImageData(from: oversizedFile, maxBytes: 16) == nil)

        let dirDisguised = tempDir.appendingPathComponent("dir.png", isDirectory: false)
        try fm.createDirectory(at: dirDisguised, withIntermediateDirectories: true)
        #expect(ReceiveView.readBoundedQRImageData(from: dirDisguised, maxBytes: 64) == nil)

        let symlink = tempDir.appendingPathComponent("link.png", isDirectory: false)
        try fm.createSymbolicLink(at: symlink, withDestinationURL: validFile)
        #expect(ReceiveView.readBoundedQRImageData(from: symlink, maxBytes: 64) == nil)
    }

    @Test("ReceiveView.readAllBytesBounded enforces in-loop byte cap on streaming descriptors")
    func receiveViewReadAllBytesBoundedEnforcesLoopCap() throws {
        var oversizedFds = [Int32](repeating: -1, count: 2)
        #expect(Darwin.pipe(&oversizedFds) == 0)
        var oversizedWriteClosed = false
        defer {
            _ = Darwin.close(oversizedFds[0])
            if !oversizedWriteClosed { _ = Darwin.close(oversizedFds[1]) }
        }
        let oversized = Data(repeating: 0x41, count: 32)
        let oversizedWritten = oversized.withUnsafeBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return Darwin.write(oversizedFds[1], base, raw.count)
        }
        #expect(oversizedWritten == oversized.count)
        _ = Darwin.close(oversizedFds[1])
        oversizedWriteClosed = true
        #expect(ReceiveView.readAllBytesBounded(fd: oversizedFds[0], maxBytes: 16) == nil)

        var okFds = [Int32](repeating: -1, count: 2)
        #expect(Darwin.pipe(&okFds) == 0)
        var okWriteClosed = false
        defer {
            _ = Darwin.close(okFds[0])
            if !okWriteClosed { _ = Darwin.close(okFds[1]) }
        }
        let valid = Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08])
        let validWritten = valid.withUnsafeBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return Darwin.write(okFds[1], base, raw.count)
        }
        #expect(validWritten == valid.count)
        _ = Darwin.close(okFds[1])
        okWriteClosed = true
        #expect(ReceiveView.readAllBytesBounded(fd: okFds[0], maxBytes: 16) == valid)
    }

    @Test("MacAppModel rejects superseded QR imports, draft edits, phase bounces, and duplicate completions")
    @MainActor
    func qrImportRejectsSupersededDraftEditAndPhaseBounce() {
        let suite = "app.totaldrop.mac.tests.\(UUID().uuidString)"
        let store = MacSettingsStore(suiteName: suite)
        store.resetAll()
        defer { store.resetAll() }

        let model = MacAppModel(
            bridge: MockSessionBridge(),
            settingsStore: store,
            preferredLanguages: ["en-US"],
            numericLocale: "en_US"
        )

        // Overlapping imports: B wins, stale A (success or failure) is ignored.
        let genA = model.beginQRImport()
        let genB = model.beginQRImport()
        #expect(model.completeQRImport(generation: genB, payload: "9-harbor-rocket"))
        #expect(model.receiveInputCode == "9-harbor-rocket")
        #expect(model.transientBanner == nil)

        #expect(!model.completeQRImport(generation: genA, payload: "7-harbor-rocket"))
        #expect(model.receiveInputCode == "9-harbor-rocket")
        #expect(!model.completeQRImport(generation: genA, payload: nil))
        #expect(model.transientBanner == nil)

        // Each token is single-use.
        #expect(!model.completeQRImport(generation: genB, payload: "7-harbor-rocket"))
        #expect(model.receiveInputCode == "9-harbor-rocket")

        // Editing the draft invalidates an in-flight QR decode.
        let genC = model.beginQRImport()
        model.receiveInputCode = "7-harbor-rocket"
        #expect(!model.completeQRImport(generation: genC, payload: "9-harbor-rocket"))
        #expect(model.receiveInputCode == "7-harbor-rocket")

        // Leaving and returning to idle invalidates an in-flight QR decode.
        let genD = model.beginQRImport()
        model.phase = .connecting(code: "7-harbor-rocket")
        model.phase = .idle
        #expect(!model.completeQRImport(generation: genD, payload: "9-harbor-rocket"))
        #expect(model.receiveInputCode == "7-harbor-rocket")

        // Explicit invalidation (e.g., empty Paste or unsupported drop) preserves the banner.
        let genE = model.beginQRImport()
        model.invalidateQRImports()
        model.transientBanner = "empty"
        #expect(!model.completeQRImport(generation: genE, payload: "9-harbor-rocket"))
        #expect(model.receiveInputCode == "7-harbor-rocket")
        #expect(model.transientBanner == "empty")
    }
}
