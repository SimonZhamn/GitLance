import Darwin
import Foundation

nonisolated struct GitWorkingTreeSnapshot: Sendable {
    private let storage: Storage
    private let files: [Data: File]

    @concurrent static func capture(in repository: GitRepository, replacing previous: Self?) async throws
        -> (snapshot: Self, changes: GitCommitDiff.LineCounts?) {
        let paths = try await repository.read(["ls-files", "--cached", "--others", "--exclude-standard", "-z", "--"])
        let storage = try previous?.storage ?? Storage()
        let root = URL(filePath: repository.directory.resolvingSymlinksInPath().path, directoryHint: .isDirectory)
        var files: [Data: File] = [:]
        for path in Set(paths.split(separator: 0)) {
            try Task.checkCancellation()
            var terminatedPath = path
            terminatedPath.append(0)
            let source = terminatedPath.withUnsafeBytes { buffer in
                URL(fileURLWithFileSystemRepresentation: buffer.baseAddress!.assumingMemoryBound(to: CChar.self),
                    isDirectory: false, relativeTo: root).absoluteURL
            }
            guard let version = try Version(at: source) else { continue }
            if let existing = previous?.files[path], existing.version == version {
                files[path] = existing
                continue
            }
            let parent = source.deletingLastPathComponent()
            guard parent.resolvingSymlinksInPath().path == parent.path else { continue }
            files[path] = try File(copying: source, version: version, storage: storage)
        }

        let snapshot = Self(storage: storage, files: files)
        let changes = try await previous?.changes(to: snapshot)
        return (snapshot, changes)
    }

    private func changes(to snapshot: Self) async throws -> GitCommitDiff.LineCounts? {
        let paths = Set(files.keys).union(snapshot.files.keys).filter { files[$0] !== snapshot.files[$0] }
        guard !paths.isEmpty else { return nil }

        let comparison = try Storage()
        let before = comparison.directory.appending(path: "before", directoryHint: .isDirectory)
        let after = comparison.directory.appending(path: "after", directoryHint: .isDirectory)
        for directory in [before, after] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        }
        for (index, path) in paths.enumerated() {
            try Task.checkCancellation()
            let name = String(index)
            try files[path]?.link(to: before.appending(path: name))
            try snapshot.files[path]?.link(to: after.appending(path: name))
        }

        let diff = try await GitRepository(directory: comparison.directory).read(
            ["diff", "--no-index", "--numstat", "--no-renames", "--no-ext-diff", "--no-textconv", "--", "before", "after"],
            acceptingExitCodes: [0, 1]
        )
        guard !diff.isEmpty else { return nil }
        return diff.split(separator: 10).reduce(into: GitCommitDiff.LineCounts()) { total, record in
            guard let counts = GitCommitDiff.parseNumstatRecord(record)?.counts else { return }
            total.added += counts.added
            total.deleted += counts.deleted
        }
    }

    private final class Storage: Sendable {
        let directory: URL

        init() throws {
            directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        }

        deinit { try? FileManager.default.removeItem(at: directory) }
    }

    private final class File: Sendable {
        let version: Version
        private let location: URL

        init(copying source: URL, version: Version, storage: Storage) throws {
            self.version = version
            location = storage.directory.appending(path: UUID().uuidString)
            do {
                try FileManager.default.copyItem(at: source, to: location)
                guard try Version(at: source) == version else { throw CocoaError(.fileReadUnknown) }
            } catch {
                try? FileManager.default.removeItem(at: location)
                throw error
            }
        }

        func link(to destination: URL) throws {
            try FileManager.default.linkItem(at: location, to: destination)
        }

        deinit { try? FileManager.default.removeItem(at: location) }
    }

    private struct Version: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let mode: mode_t
        let size: off_t
        let modified: Timespec
        let changed: Timespec

        init?(at url: URL) throws {
            var metadata = stat()
            let error = url.withUnsafeFileSystemRepresentation { path in
                guard let path else { return EINVAL }
                return lstat(path, &metadata) == 0 ? 0 : errno
            }
            switch error {
            case 0: break
            case ENOENT, ENOTDIR: return nil
            default: throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
            }
            let type = metadata.st_mode & S_IFMT
            guard type == S_IFREG || type == S_IFLNK else { return nil }
            device = metadata.st_dev
            inode = metadata.st_ino
            mode = metadata.st_mode
            size = metadata.st_size
            modified = Timespec(metadata.st_mtimespec)
            changed = Timespec(metadata.st_ctimespec)
        }
    }

    private struct Timespec: Equatable, Sendable {
        let seconds: Int
        let nanoseconds: Int

        init(_ time: timespec) {
            seconds = time.tv_sec
            nanoseconds = time.tv_nsec
        }
    }
}
