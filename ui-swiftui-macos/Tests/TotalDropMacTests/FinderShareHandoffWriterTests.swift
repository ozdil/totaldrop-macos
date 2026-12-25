// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation
import Testing
@testable import FinderShareHandoff

private final class SyscallRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _dirFds: Set<Int32> = []
    private var _tempFd: Int32 = -1
    private var _writeCalls = 0
    private var _tempCloseCalls = 0
    private var _renameCalls = 0
    private var _unlinkedNames: [String] = []
    private var _errnoOverride: Int32?

    func recordDirFd(_ fd: Int32) {
        lock.lock()
        defer { lock.unlock() }
        if fd >= 0 {
            _dirFds.insert(fd)
        }
    }

    func isDirFd(_ fd: Int32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return _dirFds.contains(fd)
    }

    func setTempFd(_ fd: Int32) {
        lock.lock()
        defer { lock.unlock() }
        _tempFd = fd
    }

    func tempFd() -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        return _tempFd
    }

    func nextWriteCall() -> Int {
        lock.lock()
        defer { lock.unlock() }
        _writeCalls += 1
        return _writeCalls
    }

    func writeCalls() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return _writeCalls
    }

    func recordTempClose() {
        lock.lock()
        defer { lock.unlock() }
        _tempCloseCalls += 1
    }

    func tempCloseCalls() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return _tempCloseCalls
    }

    func recordRename() {
        lock.lock()
        defer { lock.unlock() }
        _renameCalls += 1
    }

    func renameCalls() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return _renameCalls
    }

    func recordUnlink(_ name: String) {
        lock.lock()
        defer { lock.unlock() }
        _unlinkedNames.append(name)
    }

    func unlinkedNames() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return _unlinkedNames
    }

    func setErrnoOverride(_ code: Int32?) {
        lock.lock()
        defer { lock.unlock() }
        _errnoOverride = code
    }

    func consumeErrnoOverride() -> Int32? {
        lock.lock()
        defer { lock.unlock() }
        let current = _errnoOverride
        _errnoOverride = nil
        return current
    }
}

@Suite("FinderShareHandoffWriter tests")
struct FinderShareHandoffWriterTests {
    private func makeTempRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("totaldrop-share-handoff-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return root
    }

    private func posixMode(of path: String) -> Int32? {
        var st = stat()
        guard Darwin.lstat(path, &st) == 0 else { return nil }
        return Int32(st.st_mode & 0o777)
    }

    private func fileType(of path: String) -> mode_t? {
        var st = stat()
        guard Darwin.lstat(path, &st) == 0 else { return nil }
        return st.st_mode & S_IFMT
    }

    private func remainingTempFiles(in dir: URL) -> [String] {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return entries.filter { $0.hasPrefix(".handoff-") && $0.hasSuffix(".tmp") }
    }

    @Test("Prefers writable App Group container with 0700 dir and 0600 file permissions")
    func prefersWritableAppGroupOverAppSupport() throws {
        let fm = FileManager.default
        let root = try makeTempRoot()
        defer { try? fm.removeItem(at: root) }

        let groupDir = root.appendingPathComponent("group", isDirectory: true)
        let appSupportDir = root.appendingPathComponent("app-support", isDirectory: true)
        try fm.createDirectory(at: groupDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: appSupportDir, withIntermediateDirectories: true)

        let payload = "{\"kind\":\"files\",\"items\":[]}"
        let writtenURL = FinderShareHandoffWriter.writeHandoffEnvelopeReturningURL(
            payload,
            groupContainerURL: groupDir,
            appSupportURL: appSupportDir
        )

        let expectedDir = groupDir.appendingPathComponent("TotalDrop", isDirectory: true)
        let expectedFile = expectedDir.appendingPathComponent("handoff.json", isDirectory: false)
        #expect(writtenURL == expectedFile)
        #expect(posixMode(of: expectedDir.path) == 0o700)
        #expect(posixMode(of: expectedFile.path) == 0o600)
        #expect(fileType(of: expectedFile.path) == S_IFREG)
        #expect(try String(contentsOf: expectedFile, encoding: .utf8) == payload)
        #expect(!fm.fileExists(atPath: appSupportDir.appendingPathComponent("TotalDrop").path))
        #expect(remainingTempFiles(in: expectedDir).isEmpty)

        #expect(
            FinderShareHandoffWriter.writeHandoffEnvelope(
                "{\"ok\":true}",
                groupContainerURL: groupDir,
                appSupportURL: appSupportDir
            )
        )
        #expect(try String(contentsOf: expectedFile, encoding: .utf8) == "{\"ok\":true}")
    }

    @Test("Tightens pre-existing TotalDrop directory permissions to 0700")
    func tightensExistingDirectoryPermissions() throws {
        let fm = FileManager.default
        let root = try makeTempRoot()
        defer { try? fm.removeItem(at: root) }

        let groupDir = root.appendingPathComponent("group", isDirectory: true)
        let totalDropDir = groupDir.appendingPathComponent("TotalDrop", isDirectory: true)
        try fm.createDirectory(
            at: totalDropDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o755]
        )
        #expect(Darwin.chmod(totalDropDir.path, mode_t(0o755)) == 0)
        #expect(posixMode(of: totalDropDir.path) == 0o755)

        let writtenURL = try #require(
            FinderShareHandoffWriter.writeHandoffEnvelopeReturningURL(
                "{\"ok\":true}",
                groupContainerURL: groupDir,
                appSupportURL: root.appendingPathComponent("app-support", isDirectory: true)
            )
        )
        #expect(writtenURL == totalDropDir.appendingPathComponent("handoff.json", isDirectory: false))
        #expect(posixMode(of: totalDropDir.path) == 0o700)
        #expect(posixMode(of: writtenURL.path) == 0o600)
    }

    @Test("Repairs mode-0300 owner-writable TotalDrop directory to 0700 and uses App Group")
    func repairsMode0300TotalDropDirectory() throws {
        // Root bypasses POSIX EACCES checks on mode-0300 directories.
        guard Darwin.geteuid() != 0 else { return }

        let fm = FileManager.default
        let root = try makeTempRoot()
        let groupDir = root.appendingPathComponent("group", isDirectory: true)
        let totalDropDir = groupDir.appendingPathComponent("TotalDrop", isDirectory: true)
        defer {
            _ = Darwin.chmod(totalDropDir.path, mode_t(0o700))
            try? fm.removeItem(at: root)
        }

        let appSupportDir = root.appendingPathComponent("app-support", isDirectory: true)
        try fm.createDirectory(at: totalDropDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
        #expect(Darwin.chmod(totalDropDir.path, mode_t(0o300)) == 0)
        #expect(posixMode(of: totalDropDir.path) == 0o300)

        let writtenURL = try #require(
            FinderShareHandoffWriter.writeHandoffEnvelopeReturningURL(
                "{\"repaired\":true}",
                groupContainerURL: groupDir,
                appSupportURL: appSupportDir
            )
        )
        let expectedFile = totalDropDir.appendingPathComponent("handoff.json", isDirectory: false)
        #expect(writtenURL == expectedFile)
        #expect(posixMode(of: totalDropDir.path) == 0o700)
        #expect(posixMode(of: expectedFile.path) == 0o600)
        #expect(try String(contentsOf: expectedFile, encoding: .utf8) == "{\"repaired\":true}")
        #expect(!fm.fileExists(atPath: appSupportDir.appendingPathComponent("TotalDrop").path))
    }

    @Test("Falls back to Application Support when App Group container is nil, missing, or a regular file")
    func fallsBackWhenAppGroupMissingOrNotDirectory() throws {
        let fm = FileManager.default
        let root = try makeTempRoot()
        defer { try? fm.removeItem(at: root) }

        let appSupportDir = root.appendingPathComponent("app-support", isDirectory: true)
        try fm.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
        let expectedFile = appSupportDir
            .appendingPathComponent("TotalDrop", isDirectory: true)
            .appendingPathComponent("handoff.json", isDirectory: false)

        // nil App Group
        let fromNil = FinderShareHandoffWriter.writeHandoffEnvelopeReturningURL(
            "{\"case\":\"nil\"}",
            groupContainerURL: nil,
            appSupportURL: appSupportDir
        )
        #expect(fromNil == expectedFile)
        #expect(try String(contentsOf: expectedFile, encoding: .utf8) == "{\"case\":\"nil\"}")

        // missing App Group path
        let missingGroup = root.appendingPathComponent("does-not-exist", isDirectory: true)
        let fromMissing = FinderShareHandoffWriter.writeHandoffEnvelopeReturningURL(
            "{\"case\":\"missing\"}",
            groupContainerURL: missingGroup,
            appSupportURL: appSupportDir
        )
        #expect(fromMissing == expectedFile)
        #expect(try String(contentsOf: expectedFile, encoding: .utf8) == "{\"case\":\"missing\"}")

        // regular file at App Group path
        let groupFile = root.appendingPathComponent("group-file", isDirectory: false)
        try Data("not a dir".utf8).write(to: groupFile)
        let fromFile = FinderShareHandoffWriter.writeHandoffEnvelopeReturningURL(
            "{\"case\":\"file\"}",
            groupContainerURL: groupFile,
            appSupportURL: appSupportDir
        )
        #expect(fromFile == expectedFile)
        #expect(try String(contentsOf: expectedFile, encoding: .utf8) == "{\"case\":\"file\"}")
        #expect(posixMode(of: appSupportDir.appendingPathComponent("TotalDrop").path) == 0o700)
        #expect(posixMode(of: expectedFile.path) == 0o600)
    }

    @Test("Rejects symlinked App Group container and falls back to Application Support")
    func rejectsSymlinkAppGroupAndFallsBack() throws {
        let fm = FileManager.default
        let root = try makeTempRoot()
        defer { try? fm.removeItem(at: root) }

        let decoyTarget = root.appendingPathComponent("decoy-target", isDirectory: true)
        let groupLink = root.appendingPathComponent("group-link", isDirectory: true)
        let appSupportDir = root.appendingPathComponent("app-support", isDirectory: true)
        try fm.createDirectory(at: decoyTarget, withIntermediateDirectories: true)
        try fm.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: groupLink, withDestinationURL: decoyTarget)

        let writtenURL = FinderShareHandoffWriter.writeHandoffEnvelopeReturningURL(
            "{\"safe\":true}",
            groupContainerURL: groupLink,
            appSupportURL: appSupportDir
        )

        let expectedFallback = appSupportDir
            .appendingPathComponent("TotalDrop", isDirectory: true)
            .appendingPathComponent("handoff.json", isDirectory: false)
        #expect(writtenURL == expectedFallback)
        #expect(!fm.fileExists(atPath: decoyTarget.appendingPathComponent("TotalDrop").path))
    }

    @Test("Falls back to Application Support when App Group container is unwritable")
    func fallsBackWhenAppGroupUnwritable() throws {
        // Root bypasses POSIX W_OK/X_OK checks on Darwin.
        guard Darwin.geteuid() != 0 else { return }

        let fm = FileManager.default
        let root = try makeTempRoot()
        let readOnlyGroup = root.appendingPathComponent("ro-group", isDirectory: true)
        defer {
            _ = Darwin.chmod(readOnlyGroup.path, mode_t(0o700))
            try? fm.removeItem(at: root)
        }

        let appSupportDir = root.appendingPathComponent("app-support", isDirectory: true)
        try fm.createDirectory(at: readOnlyGroup, withIntermediateDirectories: true)
        try fm.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
        #expect(Darwin.chmod(readOnlyGroup.path, mode_t(0o500)) == 0)

        let writtenURL = FinderShareHandoffWriter.writeHandoffEnvelopeReturningURL(
            "{\"fallback\":true}",
            groupContainerURL: readOnlyGroup,
            appSupportURL: appSupportDir
        )

        let expectedFallback = appSupportDir
            .appendingPathComponent("TotalDrop", isDirectory: true)
            .appendingPathComponent("handoff.json", isDirectory: false)
        #expect(writtenURL == expectedFallback)
        #expect(!fm.fileExists(atPath: readOnlyGroup.appendingPathComponent("TotalDrop").path))
    }

    @Test("Rejects symlinked TotalDrop directories without writing to symlink targets")
    func rejectsSymlinkTotalDropDirectory() throws {
        let fm = FileManager.default
        let root = try makeTempRoot()
        defer { try? fm.removeItem(at: root) }

        let groupDir = root.appendingPathComponent("group", isDirectory: true)
        let appSupportDir = root.appendingPathComponent("app-support", isDirectory: true)
        let secretTarget = root.appendingPathComponent("secret-target", isDirectory: true)
        try fm.createDirectory(at: groupDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: secretTarget, withIntermediateDirectories: true)

        try fm.createSymbolicLink(
            at: groupDir.appendingPathComponent("TotalDrop", isDirectory: true),
            withDestinationURL: secretTarget
        )

        let writtenFallback = FinderShareHandoffWriter.writeHandoffEnvelopeReturningURL(
            "{\"fallback\":true}",
            groupContainerURL: groupDir,
            appSupportURL: appSupportDir
        )
        let fallbackFile = appSupportDir
            .appendingPathComponent("TotalDrop", isDirectory: true)
            .appendingPathComponent("handoff.json", isDirectory: false)
        #expect(writtenFallback == fallbackFile)
        #expect(!fm.fileExists(atPath: secretTarget.appendingPathComponent("handoff.json").path))

        try fm.removeItem(at: appSupportDir.appendingPathComponent("TotalDrop"))
        try fm.createSymbolicLink(
            at: appSupportDir.appendingPathComponent("TotalDrop", isDirectory: true),
            withDestinationURL: secretTarget
        )

        let rejectedBoth = FinderShareHandoffWriter.writeHandoffEnvelopeReturningURL(
            "{\"blocked\":true}",
            groupContainerURL: groupDir,
            appSupportURL: appSupportDir
        )
        #expect(rejectedBoth == nil)
        #expect(!fm.fileExists(atPath: secretTarget.appendingPathComponent("handoff.json").path))
    }

    @Test("Replaces symlinked handoff.json atomically without following or modifying victim")
    func replacesSymlinkTargetAtomically() throws {
        let fm = FileManager.default
        let root = try makeTempRoot()
        defer { try? fm.removeItem(at: root) }

        let groupDir = root.appendingPathComponent("group", isDirectory: true)
        let totalDropDir = groupDir.appendingPathComponent("TotalDrop", isDirectory: true)
        try fm.createDirectory(at: totalDropDir, withIntermediateDirectories: true)

        let victim = root.appendingPathComponent("victim.txt", isDirectory: false)
        try Data("KEEP_ME".utf8).write(to: victim)
        let target = totalDropDir.appendingPathComponent("handoff.json", isDirectory: false)
        try fm.createSymbolicLink(at: target, withDestinationURL: victim)

        let writtenURL = FinderShareHandoffWriter.writeHandoffEnvelopeReturningURL(
            "{\"replaced\":true}",
            groupContainerURL: groupDir,
            appSupportURL: root.appendingPathComponent("unused", isDirectory: true)
        )
        #expect(writtenURL == target)
        #expect(fileType(of: target.path) == S_IFREG)
        #expect(posixMode(of: target.path) == 0o600)
        #expect(try String(contentsOf: target, encoding: .utf8) == "{\"replaced\":true}")
        #expect(try String(contentsOf: victim, encoding: .utf8) == "KEEP_ME")
    }

    @Test("Enforces non-empty and exact 2 MiB size bounds")
    func enforcesEmptyAndTwoMiBBoundary() throws {
        let fm = FileManager.default
        let root = try makeTempRoot()
        defer { try? fm.removeItem(at: root) }

        let groupDir = root.appendingPathComponent("group", isDirectory: true)
        let appSupportDir = root.appendingPathComponent("app-support", isDirectory: true)
        try fm.createDirectory(at: groupDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: appSupportDir, withIntermediateDirectories: true)

        let expectedDir = groupDir.appendingPathComponent("TotalDrop", isDirectory: true)
        let expectedFile = expectedDir.appendingPathComponent("handoff.json", isDirectory: false)

        // Empty payload is rejected without creating TotalDrop directory.
        #expect(
            FinderShareHandoffWriter.writeHandoffEnvelopeReturningURL(
                "",
                groupContainerURL: groupDir,
                appSupportURL: appSupportDir
            ) == nil
        )
        #expect(!fm.fileExists(atPath: expectedDir.path))

        // Oversized payload (2 MiB + 1 byte) is rejected without leaving files.
        let oversized = String(repeating: "a", count: FinderShareHandoffWriter.maxEnvelopeBytes + 1)
        #expect(
            FinderShareHandoffWriter.writeHandoffEnvelopeReturningURL(
                oversized,
                groupContainerURL: groupDir,
                appSupportURL: appSupportDir
            ) == nil
        )
        #expect(!fm.fileExists(atPath: expectedDir.path))

        // Multi-byte UTF-8 payload whose String.count is under 2 MiB but UTF-8 byte count exceeds 2 MiB.
        let multibyteOversized = String(repeating: "é", count: (FinderShareHandoffWriter.maxEnvelopeBytes / 2) + 1)
        #expect(multibyteOversized.count < FinderShareHandoffWriter.maxEnvelopeBytes)
        #expect(multibyteOversized.utf8.count > FinderShareHandoffWriter.maxEnvelopeBytes)
        #expect(
            FinderShareHandoffWriter.writeHandoffEnvelopeReturningURL(
                multibyteOversized,
                groupContainerURL: groupDir,
                appSupportURL: appSupportDir
            ) == nil
        )
        #expect(!fm.fileExists(atPath: expectedDir.path))

        // Exact 2 MiB boundary succeeds with 0600 permissions.
        let exactLimit = String(repeating: "b", count: FinderShareHandoffWriter.maxEnvelopeBytes)
        let writtenURL = FinderShareHandoffWriter.writeHandoffEnvelopeReturningURL(
            exactLimit,
            groupContainerURL: groupDir,
            appSupportURL: appSupportDir
        )
        #expect(writtenURL == expectedFile)
        #expect(posixMode(of: expectedFile.path) == 0o600)
        #expect(try Data(contentsOf: expectedFile).count == FinderShareHandoffWriter.maxEnvelopeBytes)
        #expect(remainingTempFiles(in: expectedDir).isEmpty)
    }

    @Test("Cleans up temp file when renameat fails against a non-empty directory")
    func cleansUpTempFileOnRenameFailure() throws {
        let fm = FileManager.default
        let root = try makeTempRoot()
        defer { try? fm.removeItem(at: root) }

        let groupDir = root.appendingPathComponent("group", isDirectory: true)
        let totalDropDir = groupDir.appendingPathComponent("TotalDrop", isDirectory: true)
        let blockingDir = totalDropDir.appendingPathComponent("handoff.json", isDirectory: true)
        try fm.createDirectory(at: blockingDir, withIntermediateDirectories: true)
        try Data("block".utf8).write(to: blockingDir.appendingPathComponent("marker", isDirectory: false))

        let badFallback = root.appendingPathComponent("bad-fallback", isDirectory: false)
        try Data("not a dir".utf8).write(to: badFallback)

        let result = FinderShareHandoffWriter.writeHandoffEnvelopeReturningURL(
            "{\"rename\":\"fail\"}",
            groupContainerURL: groupDir,
            appSupportURL: badFallback
        )
        #expect(result == nil)
        #expect(remainingTempFiles(in: totalDropDir).isEmpty)
    }

    @Test("Retries EINTR writes and cleans up temp files on openat, fchmod, write, and close failures")
    func cleansUpOnOpenWriteFchmodCloseFailures() throws {
        let fm = FileManager.default
        let root = try makeTempRoot()
        defer { try? fm.removeItem(at: root) }

        let base = root.appendingPathComponent("group", isDirectory: true)
        let badFallback = root.appendingPathComponent("bad-fallback", isDirectory: false)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        try Data("not a dir".utf8).write(to: badFallback)
        let totalDropDir = base.appendingPathComponent("TotalDrop", isDirectory: true)
        let expectedFile = totalDropDir.appendingPathComponent("handoff.json", isDirectory: false)
        let live = FinderShareHandoffWriter.Syscalls.live

        // 1. EINTR + partial write succeeds cleanly.
        let retryRec = SyscallRecorder()
        let retryOps = FinderShareHandoffWriter.Syscalls(
            openBaseDir: live.openBaseDir,
            openDirAt: live.openDirAt,
            isDirectoryAt: live.isDirectoryAt,
            mkdirAt: live.mkdirAt,
            fchmodDirAt: live.fchmodDirAt,
            fchmod: live.fchmod,
            openTempAt: live.openTempAt,
            writeBytes: { fd, ptr, count in
                let call = retryRec.nextWriteCall()
                if call == 1 {
                    retryRec.setErrnoOverride(EINTR)
                    return -1
                }
                if call == 2 && count > 2 {
                    return live.writeBytes(fd, ptr, 2)
                }
                return live.writeBytes(fd, ptr, count)
            },
            lastErrno: { retryRec.consumeErrnoOverride() ?? live.lastErrno() },
            closeFd: live.closeFd,
            renameAt: live.renameAt,
            unlinkAt: live.unlinkAt
        )
        let retried = FinderShareHandoffWriter.writeHandoffEnvelopeReturningURL(
            "{\"retry\":true}",
            groupContainerURL: base,
            appSupportURL: badFallback,
            syscalls: retryOps
        )
        #expect(retried == expectedFile)
        #expect(retryRec.writeCalls() >= 3)
        #expect(try String(contentsOf: expectedFile, encoding: .utf8) == "{\"retry\":true}")
        #expect(remainingTempFiles(in: totalDropDir).isEmpty)

        // 2. openTempAt failure returns nil without writing, closing a temp fd, renaming, or unlinking.
        let openRec = SyscallRecorder()
        let openFailOps = FinderShareHandoffWriter.Syscalls(
            openBaseDir: { path in
                let fd = live.openBaseDir(path)
                openRec.recordDirFd(fd)
                return fd
            },
            openDirAt: { parentFd, name in
                let fd = live.openDirAt(parentFd, name)
                openRec.recordDirFd(fd)
                return fd
            },
            isDirectoryAt: live.isDirectoryAt,
            mkdirAt: live.mkdirAt,
            fchmodDirAt: live.fchmodDirAt,
            fchmod: live.fchmod,
            openTempAt: { _, _, _ in -1 },
            writeBytes: { fd, ptr, count in
                _ = openRec.nextWriteCall()
                return live.writeBytes(fd, ptr, count)
            },
            lastErrno: live.lastErrno,
            closeFd: { fd in
                if !openRec.isDirFd(fd) {
                    openRec.recordTempClose()
                }
                return live.closeFd(fd)
            },
            renameAt: { dirFd, srcName, dstName in
                openRec.recordRename()
                return live.renameAt(dirFd, srcName, dstName)
            },
            unlinkAt: { dirFd, name in
                openRec.recordUnlink(name)
                return live.unlinkAt(dirFd, name)
            }
        )
        #expect(
            FinderShareHandoffWriter.writeHandoffEnvelopeReturningURL(
                "{\"open\":\"fail\"}",
                groupContainerURL: base,
                appSupportURL: badFallback,
                syscalls: openFailOps
            ) == nil
        )
        #expect(openRec.writeCalls() == 0)
        #expect(openRec.tempCloseCalls() == 0)
        #expect(openRec.renameCalls() == 0)
        #expect(openRec.unlinkedNames().isEmpty)
        #expect(remainingTempFiles(in: totalDropDir).isEmpty)

        // 3. fchmod failure on temp fd closes fd and unlinks leaf temp name without writing or renaming.
        let fchmodRec = SyscallRecorder()
        let fchmodFailOps = FinderShareHandoffWriter.Syscalls(
            openBaseDir: live.openBaseDir,
            openDirAt: live.openDirAt,
            isDirectoryAt: live.isDirectoryAt,
            mkdirAt: live.mkdirAt,
            fchmodDirAt: live.fchmodDirAt,
            fchmod: { fd, mode in
                if fd == fchmodRec.tempFd() {
                    return -1
                }
                return live.fchmod(fd, mode)
            },
            openTempAt: { dirFd, name, mode in
                let fd = live.openTempAt(dirFd, name, mode)
                fchmodRec.setTempFd(fd)
                return fd
            },
            writeBytes: { fd, ptr, count in
                _ = fchmodRec.nextWriteCall()
                return live.writeBytes(fd, ptr, count)
            },
            lastErrno: live.lastErrno,
            closeFd: { fd in
                if fd == fchmodRec.tempFd() {
                    fchmodRec.recordTempClose()
                }
                return live.closeFd(fd)
            },
            renameAt: { dirFd, srcName, dstName in
                fchmodRec.recordRename()
                return live.renameAt(dirFd, srcName, dstName)
            },
            unlinkAt: { dirFd, name in
                fchmodRec.recordUnlink(name)
                return live.unlinkAt(dirFd, name)
            }
        )
        #expect(
            FinderShareHandoffWriter.writeHandoffEnvelopeReturningURL(
                "{\"fchmod\":\"fail\"}",
                groupContainerURL: base,
                appSupportURL: badFallback,
                syscalls: fchmodFailOps
            ) == nil
        )
        #expect(fchmodRec.writeCalls() == 0)
        #expect(fchmodRec.tempCloseCalls() == 1)
        #expect(fchmodRec.renameCalls() == 0)
        #expect(fchmodRec.unlinkedNames().count == 1)
        #expect(fchmodRec.unlinkedNames().first?.hasPrefix(".handoff-") == true)
        #expect(fchmodRec.unlinkedNames().first?.contains("/") == false)
        #expect(remainingTempFiles(in: totalDropDir).isEmpty)

        // 4. write failure (EIO) unlinks temp file and skips rename.
        let writeRec = SyscallRecorder()
        let writeFailOps = FinderShareHandoffWriter.Syscalls(
            openBaseDir: live.openBaseDir,
            openDirAt: live.openDirAt,
            isDirectoryAt: live.isDirectoryAt,
            mkdirAt: live.mkdirAt,
            fchmodDirAt: live.fchmodDirAt,
            fchmod: live.fchmod,
            openTempAt: { dirFd, name, mode in
                let fd = live.openTempAt(dirFd, name, mode)
                writeRec.setTempFd(fd)
                return fd
            },
            writeBytes: { _, _, _ in
                _ = writeRec.nextWriteCall()
                writeRec.setErrnoOverride(EIO)
                return -1
            },
            lastErrno: { writeRec.consumeErrnoOverride() ?? live.lastErrno() },
            closeFd: { fd in
                if fd == writeRec.tempFd() {
                    writeRec.recordTempClose()
                }
                return live.closeFd(fd)
            },
            renameAt: { dirFd, srcName, dstName in
                writeRec.recordRename()
                return live.renameAt(dirFd, srcName, dstName)
            },
            unlinkAt: { dirFd, name in
                writeRec.recordUnlink(name)
                return live.unlinkAt(dirFd, name)
            }
        )
        #expect(
            FinderShareHandoffWriter.writeHandoffEnvelopeReturningURL(
                "{\"write\":\"fail\"}",
                groupContainerURL: base,
                appSupportURL: badFallback,
                syscalls: writeFailOps
            ) == nil
        )
        #expect(writeRec.writeCalls() == 1)
        #expect(writeRec.tempCloseCalls() == 1)
        #expect(writeRec.renameCalls() == 0)
        #expect(writeRec.unlinkedNames().count == 1)
        #expect(remainingTempFiles(in: totalDropDir).isEmpty)

        // 5. write returning 0 terminates cleanly and unlinks temp file without looping.
        let zeroRec = SyscallRecorder()
        let zeroWriteOps = FinderShareHandoffWriter.Syscalls(
            openBaseDir: live.openBaseDir,
            openDirAt: live.openDirAt,
            isDirectoryAt: live.isDirectoryAt,
            mkdirAt: live.mkdirAt,
            fchmodDirAt: live.fchmodDirAt,
            fchmod: live.fchmod,
            openTempAt: { dirFd, name, mode in
                let fd = live.openTempAt(dirFd, name, mode)
                zeroRec.setTempFd(fd)
                return fd
            },
            writeBytes: { _, _, _ in
                _ = zeroRec.nextWriteCall()
                return 0
            },
            lastErrno: live.lastErrno,
            closeFd: { fd in
                if fd == zeroRec.tempFd() {
                    zeroRec.recordTempClose()
                }
                return live.closeFd(fd)
            },
            renameAt: { dirFd, srcName, dstName in
                zeroRec.recordRename()
                return live.renameAt(dirFd, srcName, dstName)
            },
            unlinkAt: { dirFd, name in
                zeroRec.recordUnlink(name)
                return live.unlinkAt(dirFd, name)
            }
        )
        #expect(
            FinderShareHandoffWriter.writeHandoffEnvelopeReturningURL(
                "{\"write\":\"zero\"}",
                groupContainerURL: base,
                appSupportURL: badFallback,
                syscalls: zeroWriteOps
            ) == nil
        )
        #expect(zeroRec.writeCalls() == 1)
        #expect(zeroRec.tempCloseCalls() == 1)
        #expect(zeroRec.renameCalls() == 0)
        #expect(zeroRec.unlinkedNames().count == 1)
        #expect(remainingTempFiles(in: totalDropDir).isEmpty)

        // 6. close failure on temp fd unlinks temp file and skips rename.
        let closeRec = SyscallRecorder()
        let closeFailOps = FinderShareHandoffWriter.Syscalls(
            openBaseDir: live.openBaseDir,
            openDirAt: live.openDirAt,
            isDirectoryAt: live.isDirectoryAt,
            mkdirAt: live.mkdirAt,
            fchmodDirAt: live.fchmodDirAt,
            fchmod: live.fchmod,
            openTempAt: { dirFd, name, mode in
                let fd = live.openTempAt(dirFd, name, mode)
                closeRec.setTempFd(fd)
                return fd
            },
            writeBytes: live.writeBytes,
            lastErrno: live.lastErrno,
            closeFd: { fd in
                if fd == closeRec.tempFd() {
                    closeRec.recordTempClose()
                    _ = live.closeFd(fd)
                    return -1
                }
                return live.closeFd(fd)
            },
            renameAt: { dirFd, srcName, dstName in
                closeRec.recordRename()
                return live.renameAt(dirFd, srcName, dstName)
            },
            unlinkAt: { dirFd, name in
                closeRec.recordUnlink(name)
                return live.unlinkAt(dirFd, name)
            }
        )
        #expect(
            FinderShareHandoffWriter.writeHandoffEnvelopeReturningURL(
                "{\"close\":\"fail\"}",
                groupContainerURL: base,
                appSupportURL: badFallback,
                syscalls: closeFailOps
            ) == nil
        )
        #expect(closeRec.tempCloseCalls() == 1)
        #expect(closeRec.renameCalls() == 0)
        #expect(closeRec.unlinkedNames().count == 1)
        #expect(remainingTempFiles(in: totalDropDir).isEmpty)

        // Existing valid handoff.json must remain intact after all failed attempts.
        #expect(try String(contentsOf: expectedFile, encoding: .utf8) == "{\"retry\":true}")
    }
}
