import Darwin
import DictationKit
import DictationOwnership
import Foundation

enum SharedDictionaryUnavailableReason: Error, Equatable, Sendable {
    case sandboxed
    case lockUnsupported
    case lockBusy
    case corruptFile
    case newerVersion(Int)
    case ioError
    /// Sharing was turned off before the write landed.
    case cancelled
}

/// Which version of the shared file a sync saw. Every write replaces the file, so a new one has a new identity.
enum SharedDictionaryFileVersion: Equatable, Sendable {
    case missing
    case present(device: dev_t, inode: ino_t, size: off_t, seconds: Int, nanoseconds: Int)

    fileprivate init(_ info: stat) {
        self = .present(
            device: info.st_dev, inode: info.st_ino, size: info.st_size,
            seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec)
    }
}

/// Owner-only, locked, atomic file store for the dictionary shared with Portavoz.
struct DictationSharedDictionaryStore: Sendable {
    static let folderName = "com.johnny4young.shared-dictionary"
    static let fileName = "dictionary.json"
    static let lockFileName = "dictionary.lock"
    static let damagedFileName = "dictionary.damaged.json"
    static let defaultLockTimeoutSeconds: TimeInterval = 1.0
    private static let readChunkBytes = 64 * 1_024

    let root: URL
    let isSandboxed: Bool
    let maximumBytes: Int
    let lockTimeoutSeconds: TimeInterval
    let damagedFileRetention: TimeInterval
    let flush: @Sendable (Int32) -> Bool
    let beforeUnlock: (@Sendable () -> Void)?

    var stateFile: URL { root.appendingPathComponent(Self.fileName) }
    var lockFile: URL { root.appendingPathComponent(Self.lockFileName) }
    var damagedFile: URL { root.appendingPathComponent(Self.damagedFileName) }

    /// The default folder, resolved from the account entry so `CFFIXED_USER_HOME` cannot redirect it.
    static var defaultRoot: URL {
        DictationOwnership.accountHome
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
    }

    init(
        root: URL = Self.defaultRoot,
        isSandboxed: Bool = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil,
        maximumBytes: Int = DictationSharedDictionary.maximumBytes,
        lockTimeoutSeconds: TimeInterval = Self.defaultLockTimeoutSeconds,
        damagedFileRetention: TimeInterval = DictationSharedDictionary.tombstoneRetentionInterval,
        flush: @escaping @Sendable (Int32) -> Bool = { Self.defaultFlush($0) },
        beforeUnlock: (@Sendable () -> Void)? = nil
    ) {
        self.root = root
        self.isSandboxed = isSandboxed
        self.maximumBytes = maximumBytes
        self.lockTimeoutSeconds = lockTimeoutSeconds
        self.damagedFileRetention = damagedFileRetention
        self.flush = flush
        self.beforeUnlock = beforeUnlock
    }

    /// Acquires the exclusive lock, reads the current document, applies `transform`, and writes back if changed.
    /// `prune` shapes only what is written; the result keeps everything so the caller can apply it.
    /// Once `isActive` is false, no further step touches the folder.
    /// `settled` gets the version this call read or wrote, while the lock still keeps other writers out.
    func update(
        _ transform: (DictationSharedDictionary) -> DictationSharedDictionary,
        prune: (DictationSharedDictionary) -> DictationSharedDictionary = { $0 },
        isActive: () -> Bool = { true },
        settled: (SharedDictionaryFileVersion) -> Void = { _ in }
    ) -> Result<DictationSharedDictionary, SharedDictionaryUnavailableReason> {
        withLock(isActive: isActive) { dirfd in
            let current: DictationSharedDictionary
            switch readUnlocked(dirfd: dirfd) {
            case .success(let document): current = document
            case .failure(let reason):
                // The same unusable file gives the same answer; an access error may not.
                if reason != .ioError { settled(version(dirfd: dirfd)) }
                return .failure(reason)
            }
            let next = transform(current)
            let stored = prune(next)
            if stored != current, let failure = writeUnlocked(stored, dirfd: dirfd, isActive: isActive) {
                return .failure(failure)
            }
            settled(version(dirfd: dirfd))
            return .success(next)
        }
    }

    /// Reads only the file's attributes, without the lock. `nil` when they cannot be read.
    func currentVersion() -> SharedDictionaryFileVersion? {
        guard !isSandboxed else { return nil }
        var info = stat()
        guard lstat(stateFile.path, &info) == 0 else { return errno == ENOENT ? .missing : nil }
        return SharedDictionaryFileVersion(info)
    }

    private func version(dirfd: Int32) -> SharedDictionaryFileVersion {
        var info = stat()
        guard fstatat(dirfd, Self.fileName, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return .missing }
        return SharedDictionaryFileVersion(info)
    }

    /// Renames a damaged state file, so the next update starts from an empty document. Any other file stays.
    /// The rename acts on the name itself: a link is moved, never followed.
    func setDamagedFileAside(isActive: () -> Bool = { true }) -> SharedDictionaryUnavailableReason? {
        let result: Result<Void, SharedDictionaryUnavailableReason> = withLock(isActive: isActive) { dirfd in
            switch readUnlocked(dirfd: dirfd) {
            case .success: return .success(())
            case .failure(.corruptFile): break
            case .failure(let reason): return .failure(reason)
            }
            guard isActive() else { return .failure(.cancelled) }
            guard renameat(dirfd, Self.fileName, dirfd, Self.damagedFileName) == 0 else { return .failure(.ioError) }
            _ = flush(dirfd)
            return .success(())
        }
        guard case .failure(let reason) = result else { return nil }
        return reason
    }

    private func withLock<Value>(
        isActive: () -> Bool, _ body: (Int32) -> Result<Value, SharedDictionaryUnavailableReason>
    ) -> Result<Value, SharedDictionaryUnavailableReason> {
        guard !isSandboxed else { return .failure(.sandboxed) }
        guard isActive() else { return .failure(.cancelled) }
        let dirfd: Int32
        switch openVerifiedDirectory() {
        case .opened(let descriptor): dirfd = descriptor
        case .failed(let reason): return .failure(reason)
        }
        defer { close(dirfd) }
        let lockDescriptor: Int32
        switch acquireLock(dirfd: dirfd, isActive: isActive) {
        case .opened(let descriptor): lockDescriptor = descriptor
        case .failed(let reason): return .failure(reason)
        }
        defer {
            beforeUnlock?()
            flock(lockDescriptor, LOCK_UN)
            close(lockDescriptor)
        }
        return body(dirfd)
    }

    private enum DescriptorResult {
        case opened(Int32)
        case failed(SharedDictionaryUnavailableReason)
    }

    private func openVerifiedDirectory() -> DescriptorResult {
        var dirfd = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if dirfd < 0, errno == ENOENT {
            do {
                try FileManager.default.createDirectory(
                    at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            } catch {
                return .failed(.ioError)
            }
            dirfd = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard dirfd >= 0 else {
            return .failed(errno == ELOOP || errno == ENOTDIR ? .corruptFile : .ioError)
        }
        var info = stat()
        guard fstat(dirfd, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_uid == getuid() else {
            close(dirfd)
            return .failed(.corruptFile)
        }
        if (info.st_mode & 0o7777) != 0o700, fchmod(dirfd, 0o700) != 0 {
            close(dirfd)
            return .failed(.ioError)
        }
        excludeFromBackups()
        return .opened(dirfd)
    }

    private func excludeFromBackups() {
        guard (try? root.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup != true else {
            return
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var folder = root
        try? folder.setResourceValues(values)
    }

    private func acquireLock(dirfd: Int32, isActive: () -> Bool) -> DescriptorResult {
        let deadline = Date().addingTimeInterval(lockTimeoutSeconds)
        let flags = O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW
        while true {
            guard isActive() else { return .failed(.cancelled) }
            let descriptor = openat(dirfd, Self.lockFileName, flags, 0o600)
            guard descriptor >= 0 else {
                return .failed(errno == ELOOP ? .corruptFile : .ioError)
            }
            if let failure = verifyAndNormalizeRegularFile(descriptor: descriptor) {
                close(descriptor)
                return .failed(failure)
            }
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
                if matchesCurrentLockInode(dirfd: dirfd, descriptor: descriptor) {
                    return .opened(descriptor)
                }
                flock(descriptor, LOCK_UN)
                close(descriptor)
                if Date() >= deadline { return .failed(.lockBusy) }
                usleep(10_000)
                continue
            }
            let failure = errno
            close(descriptor)
            switch failure {
            case EWOULDBLOCK:
                if Date() >= deadline { return .failed(.lockBusy) }
                usleep(10_000)
            case ENOTSUP, EOPNOTSUPP:
                return .failed(.lockUnsupported)
            default:
                return .failed(.ioError)
            }
        }
    }

    private func verifyAndNormalizeRegularFile(descriptor: Int32) -> SharedDictionaryUnavailableReason? {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return .ioError }
        guard (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == getuid(),
              info.st_nlink == 1 else {
            return .corruptFile
        }
        if (info.st_mode & 0o7777) != 0o600, fchmod(descriptor, 0o600) != 0 {
            return .ioError
        }
        return nil
    }

    private func matchesCurrentLockInode(dirfd: Int32, descriptor: Int32) -> Bool {
        var held = stat()
        var current = stat()
        return fstat(descriptor, &held) == 0
            && fstatat(dirfd, Self.lockFileName, &current, AT_SYMLINK_NOFOLLOW) == 0
            && held.st_dev == current.st_dev
            && held.st_ino == current.st_ino
    }

    private func readUnlocked(dirfd: Int32) -> Result<DictationSharedDictionary, SharedDictionaryUnavailableReason> {
        let descriptor = openat(dirfd, Self.fileName, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            switch errno {
            case ENOENT: return .success(DictationSharedDictionary())
            case ELOOP: return .failure(.corruptFile)
            default: return .failure(.ioError)
            }
        }
        defer { close(descriptor) }
        if let failure = verifyAndNormalizeRegularFile(descriptor: descriptor) {
            return .failure(failure)
        }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return .failure(.ioError) }
        guard info.st_size <= Int64(maximumBytes) else { return .failure(.corruptFile) }
        guard let data = readBoundedBytes(from: descriptor, expectedSize: Int(info.st_size)) else {
            return .failure(.ioError)
        }
        guard !data.isEmpty, data.count <= maximumBytes else { return .failure(.corruptFile) }
        switch DictationSharedDictionary.decode(data) {
        case .document(let document): return .success(document)
        case .newerVersion(let version): return .failure(.newerVersion(version))
        case .corrupt: return .failure(.corruptFile)
        }
    }

    private func readBoundedBytes(from descriptor: Int32, expectedSize: Int) -> Data? {
        let limit = maximumBytes + 1
        var collected = Data()
        collected.reserveCapacity(min(max(expectedSize, 0) + 1, limit))
        var chunk = [UInt8](repeating: 0, count: min(Self.readChunkBytes, limit))
        while collected.count < limit {
            let remaining = limit - collected.count
            let toRead = min(chunk.count, remaining)
            let count = chunk.withUnsafeMutableBytes { bytes in
                Darwin.read(descriptor, bytes.baseAddress!, toRead)
            }
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { return nil }
            if count == 0 { break }
            collected.append(contentsOf: chunk[..<count])
        }
        return collected
    }

    private func writeUnlocked(
        _ document: DictationSharedDictionary,
        dirfd: Int32,
        isActive: () -> Bool
    ) -> SharedDictionaryUnavailableReason? {
        guard isActive() else { return .cancelled }
        removeStaleTemporaries(dirfd: dirfd)
        removeExpiredDamagedFile(dirfd: dirfd)
        let data: Data
        do {
            data = try document.encode()
        } catch {
            return .ioError
        }
        guard data.count <= maximumBytes else { return .ioError }
        let temporaryName = "\(Self.fileName).\(UUID().uuidString).tmp"
        let descriptor = openat(dirfd, temporaryName, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return .ioError }
        let ready = fchmod(descriptor, 0o600) == 0 && writeAll(data, to: descriptor) && flush(descriptor)
        let closed = close(descriptor) == 0
        guard isActive() else {
            unlinkat(dirfd, temporaryName, 0)
            return .cancelled
        }
        guard ready, closed, renameat(dirfd, temporaryName, dirfd, Self.fileName) == 0 else {
            unlinkat(dirfd, temporaryName, 0)
            return .ioError
        }
        _ = flush(dirfd)
        return nil
    }

    private func writeAll(_ data: Data, to descriptor: Int32) -> Bool {
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { return false }
                offset += written
            }
            return true
        }
    }

    private func removeStaleTemporaries(dirfd: Int32) {
        let duplicated = fcntl(dirfd, F_DUPFD_CLOEXEC, 0)
        guard duplicated >= 0 else { return }
        guard let directory = fdopendir(duplicated) else {
            close(duplicated)
            return
        }
        defer { closedir(directory) }
        rewinddir(directory)
        let prefix = "\(Self.fileName)."
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) {
                    String(cString: $0)
                }
            }
            if name.hasPrefix(prefix) && name.hasSuffix(".tmp") {
                unlinkat(dirfd, name, 0)
            }
        }
    }

    /// It can hold private names, so it does not outlive a deletion. The rename set its status change time.
    private func removeExpiredDamagedFile(dirfd: Int32) {
        var info = stat()
        guard fstatat(dirfd, Self.damagedFileName, &info, AT_SYMLINK_NOFOLLOW) == 0,
              Date().timeIntervalSince1970 - TimeInterval(info.st_ctimespec.tv_sec) > damagedFileRetention else {
            return
        }
        unlinkat(dirfd, Self.damagedFileName, 0)
    }

    /// Not every volume supports `F_FULLFSYNC`.
    static func defaultFlush(_ descriptor: Int32, fullSync: (Int32) -> Int32 = { fcntl($0, F_FULLFSYNC) }) -> Bool {
        fullSync(descriptor) == 0 || fsync(descriptor) == 0
    }
}
