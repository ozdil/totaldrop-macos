// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import TotalDropMac

struct ReceiveQRDropTests {
    @Test("ReceiveView.firstSupportedQRImageURL accepts only local non-directory image file URLs")
    func receiveViewFiltersSupportedQRImageURLs() throws {
        let remotePNG = try #require(URL(string: "https://example.com/code.png"))
        let dirWithExt = URL(fileURLWithPath: "/tmp/folder.png", isDirectory: true)
        let textFile = URL(fileURLWithPath: "/tmp/notes.txt", isDirectory: false)
        let pdfFile = URL(fileURLWithPath: "/tmp/report.pdf", isDirectory: false)
        let noExtFile = URL(fileURLWithPath: "/tmp/image", isDirectory: false)
        let validPNG = URL(fileURLWithPath: "/tmp/code.PNG", isDirectory: false)
        let validHEIC = URL(fileURLWithPath: "/tmp/photo.heic", isDirectory: false)

        #expect(ReceiveView.firstSupportedQRImageURL(from: [remotePNG, dirWithExt, textFile, pdfFile, noExtFile]) == nil)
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
}
