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

    /// Injectable POSIX operations so `@testable` unit tests can verify cleanup
    /// on `open`, `fchmod`, `write` (including `EINTR`), `close`, and `rename` failures.
    struct Syscalls: Sendable {
        let openDir: @Sendable (String) -> Int32
        let fchmod: @Sendable (Int32, mode_t) -> Int32
        let openTemp: @Sendable (String, mode_t) -> Int32
        let writeBytes: @Sendable (Int32, UnsafeRawPointer, Int) -> Int
        let lastErrno: @Sendable () -> Int32
        let closeFd: @Sendable (Int32) -> Int32
        let renamePath: @Sendable (String, String) -> Int32
        let unlinkPath: @Sendable (String) -> Int32

        static let live = Syscalls(
            openDir: { path in
                Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            },
            fchmod: { fd, mode in
                Darwin.fchmod(fd, mode)
            },
            openTemp: { path, mode in
                Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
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
            renamePath: { src, dst in
                Darwin.rename(src, dst)
            },
            unlinkPath: { path in
                Darwin.unlink(path)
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
            if let target = writeEnvelopeData(data, under: base, fileManager: fm, syscalls: syscalls) {
                return target
            }
        }
        return nil
    }

    private static func writeEnvelopeData(
        _ data: Data,
        under base: URL,
        fileManager fm: FileManager,
        syscalls: Syscalls
    ) -> URL? {
        let dir = base.appendingPathComponent("TotalDrop", isDirectory: true)
        let target = dir.appendingPathComponent("handoff.json", isDirectory: false)

        // Open directory with O_DIRECTORY | O_NOFOLLOW so symlink checks and fchmod are race-free.
        var dirFd = syscalls.openDir(dir.path)
        if dirFd < 0 {
            guard syscalls.lastErrno() == ENOENT else { return nil }
            do {
                try fm.createDirectory(
                    at: dir,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch {
                return nil
            }
            dirFd = syscalls.openDir(dir.path)
            guard dirFd >= 0 else { return nil }
        }
        defer { _ = syscalls.closeFd(dirFd) }
        guard syscalls.fchmod(dirFd, mode_t(0o700)) == 0 else { return nil }

        let tmp = dir.appendingPathComponent(".handoff-\(UUID().uuidString).tmp", isDirectory: false)
        let fd = syscalls.openTemp(tmp.path, mode_t(0o600))
        guard fd >= 0 else { return nil }

        guard syscalls.fchmod(fd, mode_t(0o600)) == 0 else {
            _ = syscalls.closeFd(fd)
            _ = syscalls.unlinkPath(tmp.path)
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
            _ = syscalls.unlinkPath(tmp.path)
            return nil
        }
        if syscalls.renamePath(tmp.path, target.path) != 0 {
            _ = syscalls.unlinkPath(tmp.path)
            return nil
        }
        return target
    }
}
