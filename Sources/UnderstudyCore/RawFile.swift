// Thin POSIX file layer. Reads bypass the page cache where the OS allows it
// (F_NOCACHE on macOS), so a verify read really goes back to the disk instead of
// re-reading the bytes we just wrote out of memory.
import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public struct FileError: Error, CustomStringConvertible, Sendable {
    public let path: String
    public let op: String
    public let code: Int32
    public var description: String {
        let msg = String(cString: strerror(code))
        return "\(op) failed for \(path): \(msg) (errno \(code))"
    }
}

public enum RawFile {
    public static func openRead(_ path: String, noCache: Bool) throws -> Int32 {
        let fd = open(path, O_RDONLY)
        if fd < 0 { throw FileError(path: path, op: "open", code: errno) }
        if noCache { dropCache(fd) }
        return fd
    }

    /// Creates a new file. Fails if something is already there.
    public static func createExclusive(_ path: String) throws -> Int32 {
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        if fd < 0 { throw FileError(path: path, op: "create", code: errno) }
        #if canImport(Darwin)
        _ = fcntl(fd, F_NOCACHE, 1)
        #endif
        return fd
    }

    public static func dropCache(_ fd: Int32) {
        #if canImport(Darwin)
        _ = fcntl(fd, F_NOCACHE, 1)
        #else
        _ = posix_fadvise(fd, 0, 0, Int32(POSIX_FADV_DONTNEED))
        #endif
    }

    /// Reads up to `count` bytes; returns 0 at end of file. Retries on EINTR.
    public static func read(_ fd: Int32, _ buf: UnsafeMutableRawPointer, _ count: Int, path: String) throws -> Int {
        var got = 0
        while got < count {
            #if canImport(Darwin)
            let n = Darwin.read(fd, buf + got, count - got)
            #else
            let n = Glibc.read(fd, buf + got, count - got)
            #endif
            if n < 0 {
                if errno == EINTR { continue }
                throw FileError(path: path, op: "read", code: errno)
            }
            if n == 0 { break }
            got += n
        }
        return got
    }

    public static func writeAll(_ fd: Int32, _ buf: UnsafeRawPointer, _ count: Int, path: String) throws {
        var done = 0
        while done < count {
            #if canImport(Darwin)
            let n = Darwin.write(fd, buf + done, count - done)
            #else
            let n = Glibc.write(fd, buf + done, count - done)
            #endif
            if n < 0 {
                if errno == EINTR { continue }
                throw FileError(path: path, op: "write", code: errno)
            }
            done += n
        }
    }

    /// Pushes the file to the physical disk (F_FULLFSYNC on macOS; plain fsync elsewhere).
    public static func sync(_ fd: Int32, path: String) throws {
        #if canImport(Darwin)
        if fcntl(fd, F_FULLFSYNC) == 0 { return }
        #endif
        if fsync(fd) != 0 { throw FileError(path: path, op: "sync", code: errno) }
    }

    public static func setModificationDate(_ path: String, _ date: Date) {
        let t = date.timeIntervalSince1970
        let us = suseconds_t((t - floor(t)) * 1_000_000)
        var times = [timeval(tv_sec: Int(t), tv_usec: us), timeval(tv_sec: Int(t), tv_usec: us)]
        _ = utimes(path, &times)
    }

    public static func rename(_ from: String, _ to: String) throws {
        #if canImport(Darwin)
        // renamex_np with RENAME_EXCL: never replace a file that appeared in the meantime.
        if renamex_np(from, to, UInt32(RENAME_EXCL)) != 0 { throw FileError(path: to, op: "rename", code: errno) }
        #else
        if link(from, to) != 0 { throw FileError(path: to, op: "rename", code: errno) }
        unlink(from)
        #endif
    }

    public static func remove(_ path: String) { unlink(path) }

    /// Device number of the volume holding a path (used to share disk lanes between windows).
    public static func deviceID(_ path: String) -> UInt64 {
        var st = stat()
        var p = path
        while stat(p, &st) != 0 {
            let parent = (p as NSString).deletingLastPathComponent
            if parent == p || parent.isEmpty { return 0 }
            p = parent
        }
        return UInt64(st.st_dev)
    }

    public static func freeBytes(_ path: String) -> UInt64? {
        var s = statvfs()
        guard statvfs(path, &s) == 0 else { return nil }
        return UInt64(s.f_bavail) * UInt64(s.f_frsize)
    }

    public static func totalBytes(_ path: String) -> UInt64? {
        var s = statvfs()
        guard statvfs(path, &s) == 0 else { return nil }
        return UInt64(s.f_blocks) * UInt64(s.f_frsize)
    }

    /// An extended attribute as a string (Codex VFS publishes size estimates this way).
    public static func xattr(_ path: String, _ name: String) -> String? {
        #if canImport(Darwin)
        let n = getxattr(path, name, nil, 0, 0, 0)
        guard n > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: n)
        let got = getxattr(path, name, &buf, n, 0, 0)
        guard got > 0 else { return nil }
        return String(decoding: buf.prefix(got), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
        #else
        return nil
        #endif
    }
}
