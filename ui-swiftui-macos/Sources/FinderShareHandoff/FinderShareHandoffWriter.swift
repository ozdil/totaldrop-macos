// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

/// Atomic `0600` handoff envelope writer shared by `FinderShareExtension` and unit tests.
///
/// Prefers the App Group container only when it exists as a real directory (not a symlink)
/// and is writable/searchable; otherwise falls back to Application Support.
public enum FinderShareHandoffWriter {
    /// Security application group identifier shared with the host macOS app.
    public static let appGroupIdentifier = "group.app.totaldrop.mac"

    /// Hard upper bound matching Rust `MAX_HANDOFF_BYTES` (`2 MiB`).
    public static let maxEnvelopeBytes: Int = 2_097_152

    private static let handoffDirectoryName = "TotalDrop"
    private static let handoffFileName = "handoff.json"

    /// Injectable POSIX operations so `@testable` unit tests can verify cleanup
    /// on `openat`, `fchmod`, `write` (including `EINTR`), `close`, and `renameat` failures.
    struct Syscalls: Sendable {
        let openBaseDir: @Sendable (String) -> Int32
        let openDirAt: @Sendable (Int32, String) -> Int32
        let isDirectoryAt: @Sendable (Int32, String) -> Bool
        let mkdirAt: @Sendable (Int32, String, mode_t) -> Int32
        let fchmodDirAt: @Sendable (Int32, String, mode_t) -> Int32
        let fchmod: @Sendable (Int32, mode_t) -> Int32
        let openTempAt: @Sendable (Int32, String, mode_t) -> Int32
        let writeBytes: @Sendable (Int32, UnsafeRawPointer, Int) -> Int
        let lastErrno: @Sendable () -> Int32
        let closeFd: @Sendable (Int32) -> Int32
        let renameAt: @Sendable (Int32, String, String) -> Int32
        let unlinkAt: @Sendable (Int32, String) -> Int32

        static let live = Syscalls(
            openBaseDir: { path in
                Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            },
            openDirAt: { parentFd, name in
                Darwin.openat(parentFd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            },
            isDirectoryAt: { parentFd, name in
                var st = stat()
                return Darwin.fstatat(parentFd, name, &st, AT_SYMLINK_NOFOLLOW) == 0
                    && (st.st_mode & S_IFMT) == S_IFDIR
            },
            mkdirAt: { parentFd, name, mode in
                Darwin.mkdirat(parentFd, name, mode)
            },
            fchmodDirAt: { parentFd, name, mode in
                Darwin.fchmodat(parentFd, name, mode, AT_SYMLINK_NOFOLLOW)
            },
            fchmod: { fd, mode in
                Darwin.fchmod(fd, mode)
            },
            openTempAt: { dirFd, name, mode in
                Darwin.openat(dirFd, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
            },
            writeBytes: { fd, ptr, count in
                Darwin.write(fd, ptr, count)
            },
            lastErrno: {
                Darwin.errno
            },
            closeFd: { fd in
                Darwin.close(fd)
            },
            renameAt: { dirFd, srcName, dstName in
                Darwin.renameat(dirFd, srcName, dirFd, dstName)
            },
            unlinkAt: { dirFd, name in
                Darwin.unlinkat(dirFd, name, 0)
            }
        )
    }

    /// Writes `envelopeJSON` atomically to the shared App Group container when it exists
    /// as a writable non-symlink directory, otherwise falls back to Application Support.
    public static func writeHandoffEnvelope(
        _ envelopeJSON: String,
        groupContainerURL: URL? = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier),
        appSupportURL: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    ) -> Bool {
        writeHandoffEnvelopeReturningURL(
            envelopeJSON,
            groupContainerURL: groupContainerURL,
            appSupportURL: appSupportURL,
            syscalls: .live
        ) != nil
    }

    /// Writes `envelopeJSON` atomically and returns the destination `handoff.json` URL on success.
    public static func writeHandoffEnvelopeReturningURL(
        _ envelopeJSON: String,
        groupContainerURL: URL? = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier),
        appSupportURL: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    ) -> URL? {
        writeHandoffEnvelopeReturningURL(
            envelopeJSON,
            groupContainerURL: groupContainerURL,
            appSupportURL: appSupportURL,
            syscalls: .live
        )
    }

    static func writeHandoffEnvelopeReturningURL(
        _ envelopeJSON: String,
        groupContainerURL: URL?,
        appSupportURL: URL?,
        syscalls: Syscalls
    ) -> URL? {
        let data = Data(envelopeJSON.utf8)
        guard !data.isEmpty, data.count <= maxEnvelopeBytes else { return nil }

        let fm = FileManager.default
        let fallbackBase = appSupportURL
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)

        var candidates: [(url: URL, allowCreateBase: Bool)] = []
        if let groupContainerURL {
            var groupStat = stat()
            if Darwin.lstat(groupContainerURL.path, &groupStat) == 0,
               (groupStat.st_mode & S_IFMT) == S_IFDIR,
               Darwin.access(groupContainerURL.path, W_OK | X_OK) == 0
            {
                candidates.append((groupContainerURL, false))
            }
        }
        candidates.append((fallbackBase, true))

        for candidate in candidates {
            if let target = writeEnvelopeData(
                data,
                under: candidate.url,
                allowCreateBase: candidate.allowCreateBase,
                fileManager: fm,
                syscalls: syscalls
            ) {
                return target
            }
        }
        return nil
    }

    private static func writeEnvelopeData(
        _ data: Data,
        under base: URL,
        allowCreateBase: Bool,
        fileManager fm: FileManager,
        syscalls: Syscalls
    ) -> URL? {
        // Pin the base directory inode before creating or repairing `TotalDrop` relative to it.
        var baseFd = syscalls.openBaseDir(base.path)
        if baseFd < 0 {
            guard allowCreateBase, syscalls.lastErrno() == ENOENT else { return nil }
            do {
                try fm.createDirectory(
                    at: base,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch {
                return nil
            }
            baseFd = syscalls.openBaseDir(base.path)
            guard baseFd >= 0 else { return nil }
        }
        defer { _ = syscalls.closeFd(baseFd) }

        // Open, create, or repair `TotalDrop` strictly relative to `baseFd` without following symlinks.
        var dirFd = syscalls.openDirAt(baseFd, handoffDirectoryName)
        if dirFd < 0 {
            let err = syscalls.lastErrno()
            if err == ENOENT {
                let created = syscalls.mkdirAt(baseFd, handoffDirectoryName, mode_t(0o700))
                if created != 0 && syscalls.lastErrno() != EEXIST {
                    return nil
                }
            } else if err == EACCES {
                // Repair user-owned non-readable directories (e.g., mode 0300) without following symlinks.
                guard syscalls.isDirectoryAt(baseFd, handoffDirectoryName),
                      syscalls.fchmodDirAt(baseFd, handoffDirectoryName, mode_t(0o700)) == 0
                else {
                    return nil
                }
            } else {
                return nil
            }
            dirFd = syscalls.openDirAt(baseFd, handoffDirectoryName)
            guard dirFd >= 0 else { return nil }
        }
        defer { _ = syscalls.closeFd(dirFd) }
        guard syscalls.fchmod(dirFd, mode_t(0o700)) == 0 else { return nil }

        // Perform temp creation, rename, and cleanup strictly via leaf names relative to `dirFd`.
        let tempName = ".handoff-\(UUID().uuidString).tmp"
        let fd = syscalls.openTempAt(dirFd, tempName, mode_t(0o600))
        guard fd >= 0 else { return nil }

        guard syscalls.fchmod(fd, mode_t(0o600)) == 0 else {
            _ = syscalls.closeFd(fd)
            _ = syscalls.unlinkAt(dirFd, tempName)
            return nil
        }

        var written = 0
        let writeOK = data.withUnsafeBytes { rawBuf -> Bool in
            guard let basePtr = rawBuf.baseAddress else { return false }
            while written < rawBuf.count {
                let n = syscalls.writeBytes(fd, basePtr.advanced(by: written), rawBuf.count - written)
                if n > 0 {
                    written += n
                } else if n < 0 && syscalls.lastErrno() == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
        let closeOK = syscalls.closeFd(fd) == 0
        guard writeOK && closeOK else {
            _ = syscalls.unlinkAt(dirFd, tempName)
            return nil
        }
        if syscalls.renameAt(dirFd, tempName, handoffFileName) != 0 {
            _ = syscalls.unlinkAt(dirFd, tempName)
            return nil
        }

        return base
            .appendingPathComponent(handoffDirectoryName, isDirectory: true)
            .appendingPathComponent(handoffFileName, isDirectory: false)
    }
}
