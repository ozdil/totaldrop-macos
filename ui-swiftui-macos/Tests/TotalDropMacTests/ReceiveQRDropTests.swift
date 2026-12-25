// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import CoreImage
import Darwin
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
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

    @Test("MacAppModel rejects superseded QR imports, cancels tasks, skips non-TotalDrop payloads, and handles phase bounces")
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

        // Overlapping imports: B wins, A's task is cancelled, stale A (success or failure) is ignored.
        let genA = model.beginQRImport()
        let taskA = Task<Void, Never> {
            try? await Task.sleep(for: .seconds(10))
        }
        model.registerQRImportTask(taskA, generation: genA)
        let genB = model.beginQRImport()
        #expect(taskA.isCancelled)
        #expect(model.completeQRImport(generation: genB, payloads: ["https://example.com", "totaldrop://r/9-harbor-rocket"]))
        #expect(model.receiveInputCode == "9-harbor-rocket")
        #expect(model.transientBanner == nil)

        #expect(!model.completeQRImport(generation: genA, payloads: ["7-harbor-rocket"]))
        #expect(model.receiveInputCode == "9-harbor-rocket")
        #expect(!model.completeQRImport(generation: genA, payloads: []))
        #expect(model.transientBanner == nil)

        // Registering a task for an already-stale generation cancels it immediately.
        let staleTask = Task<Void, Never> {
            try? await Task.sleep(for: .seconds(10))
        }
        model.registerQRImportTask(staleTask, generation: genA)
        #expect(staleTask.isCancelled)

        // Each token is single-use.
        #expect(!model.completeQRImport(generation: genB, payloads: ["7-harbor-rocket"]))
        #expect(model.receiveInputCode == "9-harbor-rocket")

        // Editing the draft invalidates and cancels an in-flight QR decode.
        let genC = model.beginQRImport()
        let taskC = Task<Void, Never> {
            try? await Task.sleep(for: .seconds(10))
        }
        model.registerQRImportTask(taskC, generation: genC)
        model.receiveInputCode = "7-harbor-rocket"
        #expect(taskC.isCancelled)
        #expect(!model.completeQRImport(generation: genC, payloads: ["9-harbor-rocket"]))
        #expect(model.receiveInputCode == "7-harbor-rocket")

        // Leaving and returning to idle invalidates an in-flight QR decode.
        let genD = model.beginQRImport()
        model.phase = .connecting(code: "7-harbor-rocket")
        model.phase = .idle
        #expect(!model.completeQRImport(generation: genD, payloads: ["9-harbor-rocket"]))
        #expect(model.receiveInputCode == "7-harbor-rocket")

        // Explicit invalidation (e.g., empty Paste or unsupported drop) preserves the banner.
        let genE = model.beginQRImport()
        model.invalidateQRImports()
        model.transientBanner = "empty"
        #expect(!model.completeQRImport(generation: genE, payloads: ["9-harbor-rocket"]))
        #expect(model.receiveInputCode == "7-harbor-rocket")
        #expect(model.transientBanner == "empty")

        // Starting a new QR import clears any prior banner so repeated failures re-announce in VoiceOver.
        let genF = model.beginQRImport()
        #expect(model.transientBanner == nil)
        model.invalidateQRImports()
        #expect(!model.completeQRImport(generation: genF, payloads: ["9-harbor-rocket"]))

        taskA.cancel()
        staleTask.cancel()
        taskC.cancel()
    }

    @Test("ReceiveView validates QR pixel bounds before Vision (accepts 24 MP / 6K, rejects bombs)")
    func receiveViewRejectsHugePixelDimensionsBeforeVision() throws {
        // Real compressed PNGs (including IDAT) so ImageIO actually parses header dimensions
        // instead of failing early on a truncated file.
        let bombPNG = try #require(Self.makeBlankGrayPNG(width: 12_000, height: 12_000))
        #expect(bombPNG.count < 1_000_000)
        let bombDims = try #require(Self.readImageDimensions(from: bombPNG))
        #expect(bombDims.width == 12_000 && bombDims.height == 12_000)
        #expect(!ReceiveView.validateQRImageDimensions(data: bombPNG))
        #expect(ReceiveView.decodeQRPayloads(from: bombPNG).isEmpty)

        // Exact boundary and overflow guard.
        let tallInvalid = try #require(Self.makeBlankGrayPNG(width: 1, height: 9_000))
        let tallDims = try #require(Self.readImageDimensions(from: tallInvalid))
        #expect(tallDims.width == 1 && tallDims.height == 9_000)
        #expect(!ReceiveView.validateQRImageDimensions(data: tallInvalid))

        let iphone24MP = try #require(Self.makeBlankGrayPNG(width: 5_712, height: 4_284))
        let iphoneDims = try #require(Self.readImageDimensions(from: iphone24MP))
        #expect(iphoneDims.width == 5_712 && iphoneDims.height == 4_284)
        #expect(ReceiveView.validateQRImageDimensions(data: iphone24MP))

        let screenshot6K = try #require(Self.makeBlankGrayPNG(width: 6_016, height: 3_384))
        let screenshotDims = try #require(Self.readImageDimensions(from: screenshot6K))
        #expect(screenshotDims.width == 6_016 && screenshotDims.height == 3_384)
        #expect(ReceiveView.validateQRImageDimensions(data: screenshot6K))

        let overPixels = try #require(Self.makeBlankGrayPNG(width: 8_000, height: 8_000))
        let overDims = try #require(Self.readImageDimensions(from: overPixels))
        #expect(overDims.width == 8_000 && overDims.height == 8_000)
        #expect(!ReceiveView.validateQRImageDimensions(data: overPixels))

        let emptyData = Data()
        #expect(!ReceiveView.validateQRImageDimensions(data: emptyData))
    }

    @Test("ReceiveView decodes single QR, selects TotalDrop QR among multiple codes, and handles blank images")
    @MainActor
    func receiveViewDecodesRealCoreImageQRCodes() throws {
        let singleQR = try #require(Self.makeQRPNG(payload: "totaldrop://r/7-harbor-rocket"))
        #expect(ReceiveView.validateQRImageDimensions(data: singleQR))
        let singlePayloads = ReceiveView.decodeQRPayloads(from: singleQR)
        #expect(singlePayloads.contains("totaldrop://r/7-harbor-rocket"))

        let dualQR = try #require(
            Self.makeDualQRPNG(leftPayload: "https://example.com/not-totaldrop", rightPayload: "totaldrop://r/9-harbor-rocket")
        )
        let dualPayloads = ReceiveView.decodeQRPayloads(from: dualQR)
        #expect(dualPayloads.count >= 2)
        #expect(dualPayloads.contains("totaldrop://r/9-harbor-rocket"))

        let blankPNG = try #require(Self.makeBlankWhitePNG(width: 256, height: 256))
        #expect(ReceiveView.decodeQRPayloads(from: blankPNG).isEmpty)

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
        let genDual = model.beginQRImport()
        #expect(model.completeQRImport(generation: genDual, payloads: dualPayloads))
        #expect(model.receiveInputCode == "9-harbor-rocket")
        #expect(model.transientBanner == nil)

        let genBlank = model.beginQRImport()
        #expect(!model.completeQRImport(generation: genBlank, payloads: []))
        #expect(model.transientBanner == model.t("receiveQrNotFound", fallback: "There is no TotalDrop code in that image."))
    }

    private static func readImageDimensions(from data: Data) -> (width: Int, height: Int)? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldCacheImmediately: false,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(
                  source,
                  0,
                  sourceOptions as CFDictionary
              ) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        else {
            return nil
        }
        return (width: width, height: height)
    }

    private static func makeBlankGrayPNG(width: Int, height: Int) -> Data? {
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage().flatMap(encodeCGImageAsPNG)
    }

    private static func encodeCGImageAsPNG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    private static func makeQRImage(payload: String) -> CGImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(payload.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let raw = filter.outputImage else { return nil }
        return CIContext().createCGImage(raw, from: raw.extent)
    }

    private static func makeQRPNG(payload: String) -> Data? {
        guard let qr = makeQRImage(payload: payload) else { return nil }
        let scale = 8
        let margin = 32
        let qrWidth = qr.width * scale
        let qrHeight = qr.height * scale
        let width = qrWidth + margin * 2
        let height = qrHeight + margin * 2
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.interpolationQuality = .none
        ctx.draw(qr, in: CGRect(x: margin, y: margin, width: qrWidth, height: qrHeight))
        return ctx.makeImage().flatMap(encodeCGImageAsPNG)
    }

    private static func makeDualQRPNG(leftPayload: String, rightPayload: String) -> Data? {
        guard let left = makeQRImage(payload: leftPayload),
              let right = makeQRImage(payload: rightPayload)
        else {
            return nil
        }
        let scale = 8
        let margin = 36
        let gap = 72
        let leftWidth = left.width * scale
        let leftHeight = left.height * scale
        let rightWidth = right.width * scale
        let rightHeight = right.height * scale
        let width = margin + leftWidth + gap + rightWidth + margin
        let height = max(leftHeight, rightHeight) + margin * 2
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.interpolationQuality = .none
        ctx.draw(left, in: CGRect(x: margin, y: margin, width: leftWidth, height: leftHeight))
        ctx.draw(right, in: CGRect(x: margin + leftWidth + gap, y: margin, width: rightWidth, height: rightHeight))
        return ctx.makeImage().flatMap(encodeCGImageAsPNG)
    }

    private static func makeBlankWhitePNG(width: Int, height: Int) -> Data? {
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage().flatMap(encodeCGImageAsPNG)
    }
}
