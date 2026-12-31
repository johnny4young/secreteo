import Darwin
import DictationKit
import Foundation

enum SharedDictionaryUnavailableReason: Error, Equatable, Sendable {
    case sandboxed
    case lockUnsupported
    case lockBusy
    case corruptFile
    case newerVersion(Int)
    case ioError
}

/// Owner-only, locked, atomic file store for the dictionary shared with Portavoz.
struct DictationSharedDictionaryStore: Sendable {
    static let folderName = "com.johnny4young.shared-dictionary"
    static let fileName = "dictionary.json"
    static let lockFileName = "dictionary.lock"
    static let defaultLockTimeoutSeconds: TimeInterval = 1.0

    let root: URL
    let isSandboxed: Bool
    let maximumBytes: Int
    let lockTimeoutSeconds: TimeInterval
    let flush: @Sendable (Int32) -> Bool
    let beforeUnlock: (@Sendable () -> Void)?

    var stateFile: URL { root.appendingPathComponent(Self.fileName) }
    var lockFile: URL { root.appendingPathComponent(Self.lockFileName) }

    /// The default folder, resolved from the account entry so `CFFIXED_USER_HOME` cannot redirect it.
    static var defaultRoot: URL {
        accountHome
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
    }

    private static var accountHome: URL {
        var entry = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 16_384)
        guard getpwuid_r(getuid(), &entry, &buffer, buffer.count, &result) == 0, result != nil,
              let directory = entry.pw_dir else {
            return URL(fileURLWithPath: "/var/empty", isDirectory: true)
        }
        return URL(fileURLWithPath: String(cString: directory), isDirectory: true)
    }

    init(
        root: URL = Self.defaultRoot,
        isSandboxed: Bool = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil,
        maximumBytes: Int = DictationSharedDictionary.maximumBytes,
        lockTimeoutSeconds: TimeInterval = Self.defaultLockTimeoutSeconds,
        flush: @escaping @Sendable (Int32) -> Bool = { Self.defaultFlush($0) },
        beforeUnlock: (@Sendable () -> Void)? = nil
    ) {
        self.root = root
        self.isSandboxed = isSandboxed
        self.maximumBytes = maximumBytes
        self.lockTimeoutSeconds = lockTimeoutSeconds
        self.flush = flush
        self.beforeUnlock = beforeUnlock
    }

    /// Acquires the exclusive lock, reads the current document, applies `transform`, and writes back if changed.
    func update(
        _ transform: (DictationSharedDictionary) -> DictationSharedDictionary
    ) -> Result<DictationSharedDictionary, SharedDictionaryUnavailableReason> {
        guard !isSandboxed else { return .failure(.sandboxed) }
        if let failure = prepareDirectory() { return .failure(failure) }
        let lockDescriptor: Int32
        switch acquireLock() {
        case .success(let descriptor): lockDescriptor = descriptor
        case .failure(let reason): return .failure(reason)
        }
        defer {
            beforeUnlock?()
            flock(lockDescriptor, LOCK_UN)
            close(lockDescriptor)
        }
        let current: DictationSharedDictionary
        switch readUnlocked() {
        case .success(let document): current = document
        case .failure(let reason): return .failure(reason)
        }
        let next = transform(current)
        if next != current, let failure = writeUnlocked(next) {
            return .failure(failure)
        }
        return .success(next)
    }

    /// Reads the document under lock without modifying disk.
    func read() -> Result<DictationSharedDictionary, SharedDictionaryUnavailableReason> {
        guard !isSandboxed else { return .failure(.sandboxed) }
        if let failure = prepareDirectory() { return .failure(failure) }
        let lockDescriptor: Int32
        switch acquireLock() {
        case .success(let descriptor): lockDescriptor = descriptor
        case .failure(let reason): return .failure(reason)
        }
        defer {
            flock(lockDescriptor, LOCK_UN)
            close(lockDescriptor)
        }
        return readUnlocked()
    }

    private func prepareDirectory() -> SharedDictionaryUnavailableReason? {
        var info = stat()
        if lstat(root.path, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFDIR else { return .corruptFile }
        } else if errno == ENOENT {
            do {
                try FileManager.default.createDirectory(
                    at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            } catch {
                return .ioError
            }
            guard lstat(root.path, &info) == 0 else { return .ioError }
            guard (info.st_mode & S_IFMT) == S_IFDIR else { return .corruptFile }
        } else {
            return .ioError
        }
        if info.st_mode & 0o077 != 0, chmod(root.path, 0o700) != 0 {
            return .ioError
        }
        excludeFromBackups()
        return nil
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

    private func acquireLock() -> Result<Int32, SharedDictionaryUnavailableReason> {
        let deadline = Date().addingTimeInterval(lockTimeoutSeconds)
        while true {
            let descriptor = Darwin.open(lockFile.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard descriptor >= 0 else {
                return .failure(errno == ELOOP ? .corruptFile : .ioError)
            }
            var held = stat()
            guard fstat(descriptor, &held) == 0, (held.st_mode & S_IFMT) == S_IFREG else {
                close(descriptor)
                return .failure(.corruptFile)
            }
            if held.st_mode & 0o077 != 0, fchmod(descriptor, 0o600) != 0 {
                close(descriptor)
                return .failure(.ioError)
            }
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
                var current = stat()
                if lstat(lockFile.path, &current) == 0,
                   held.st_dev == current.st_dev,
                   held.st_ino == current.st_ino {
                    return .success(descriptor)
                }
                flock(descriptor, LOCK_UN)
                close(descriptor)
            } else {
                let failure = errno
                close(descriptor)
                switch failure {
                case EWOULDBLOCK:
                    if Date() >= deadline { return .failure(.lockBusy) }
                    usleep(10_000)
                case ENOTSUP, EOPNOTSUPP:
                    return .failure(.lockUnsupported)
                default:
                    return .failure(.ioError)
                }
            }
            if Date() >= deadline { return .failure(.lockBusy) }
        }
    }

    private func readUnlocked() -> Result<DictationSharedDictionary, SharedDictionaryUnavailableReason> {
        let descriptor = Darwin.open(stateFile.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            switch errno {
            case ENOENT: return .success(DictationSharedDictionary())
            case ELOOP: return .failure(.corruptFile)
            default: return .failure(.ioError)
            }
        }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return .failure(.ioError) }
        guard (info.st_mode & S_IFMT) == S_IFREG else { return .failure(.corruptFile) }
        if info.st_mode & 0o077 != 0, fchmod(descriptor, 0o600) != 0 {
            return .failure(.ioError)
        }
        guard info.st_size <= Int64(maximumBytes) else { return .failure(.corruptFile) }
        guard let data = readBoundedBytes(from: descriptor), !data.isEmpty, data.count <= maximumBytes else {
            return .failure(.corruptFile)
        }
        switch DictationSharedDictionary.decode(data) {
        case .document(let document): return .success(document)
        case .newerVersion(let version): return .failure(.newerVersion(version))
        case .corrupt: return .failure(.corruptFile)
        }
    }

    private func readBoundedBytes(from descriptor: Int32) -> Data? {
        var buffer = [UInt8](repeating: 0, count: maximumBytes + 1)
        var total = 0
        while total < buffer.count {
            let count = buffer.withUnsafeMutableBytes { bytes in
                Darwin.read(descriptor, bytes.baseAddress! + total, bytes.count - total)
            }
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { return nil }
            if count == 0 { break }
            total += count
        }
        return Data(buffer[..<total])
    }

    private func writeUnlocked(_ document: DictationSharedDictionary) -> SharedDictionaryUnavailableReason? {
        removeStaleTemporaries()
        let data: Data
        do {
            data = try document.encode()
        } catch {
            return .ioError
        }
        guard data.count <= maximumBytes else { return .ioError }
        let temporary = root.appendingPathComponent("\(Self.fileName).\(UUID().uuidString).tmp")
        let descriptor = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return .ioError }
        let flushed = writeAll(data, to: descriptor) && flush(descriptor)
        close(descriptor)
        guard flushed, rename(temporary.path, stateFile.path) == 0 else {
            unlink(temporary.path)
            return .ioError
        }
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

    private func removeStaleTemporaries() {
        let prefix = "\(Self.fileName)."
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(".tmp") {
            unlink(root.appendingPathComponent(name).path)
        }
    }

    /// Not every volume supports `F_FULLFSYNC`.
    static func defaultFlush(_ descriptor: Int32, fullSync: (Int32) -> Int32 = { fcntl($0, F_FULLFSYNC) }) -> Bool {
        fullSync(descriptor) == 0 || fsync(descriptor) == 0
    }
}
