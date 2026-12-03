import Foundation

final class GitProject: Identifiable {
    let id: URL
    let root: ProjectNavigatorItem
    private let directoryAccess: DirectoryAccess
    private var repository: GitRepository { GitRepository(directory: id) }
    private var workingTreeAbstraction: CodeAbstractness?
    private let commitAbstractions = NSCache<NSString, CachedAbstraction>()

    init(directoryAccess: DirectoryAccess, id location: URL) throws {
        let name = location.lastPathComponent
        do {
            guard try Self.isRepository(at: location) else {
                throw ImportError.notRepository(name)
            }
        } catch let error as CocoaError where Self.isMissing(error) {
            throw ImportError.notRepository(name)
        } catch let error as ImportError {
            throw error
        } catch {
            throw ImportError.unreadable(name)
        }

        let children = try Self.items(in: location)
        id = location
        root = ProjectNavigatorItem(name, children)
        self.directoryAccess = directoryAccess
        commitAbstractions.countLimit = 8
    }

    static func identifier(for directory: URL) -> URL {
        directory.resolvingSymlinksInPath().standardizedFileURL
    }

    final class DirectoryAccess {
        let url: URL
        private let isAccessing: Bool

        init(_ url: URL, alreadyAccessing: Bool = false) {
            self.url = url
            isAccessing = alreadyAccessing || url.startAccessingSecurityScopedResource()
        }

        deinit {
            if isAccessing { url.stopAccessingSecurityScopedResource() }
        }

        func bookmark() throws -> Data {
            try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess])
        }
    }

    func loadCommitGraph() async -> Result<GitCommitGraph, GitCommitGraph.LoadError> {
        defer { withExtendedLifetime(self) {} }
        return await GitCommitGraph.load(in: repository)
    }

    func loadSnapshot(commitID: String) async throws -> ProjectNavigatorItem {
        defer { withExtendedLifetime(self) {} }
        let snapshot = try await GitCommitSnapshot.load(commitID: commitID, in: repository)
        return snapshot.navigatorRoot(named: root.name)
    }

    func loadAbstraction(for revision: GitRevision) async throws -> CodeAbstractness {
        defer { withExtendedLifetime(self) {} }
        switch revision {
        case .workingTree:
            let report = try await CodeAbstractness.load(from: repository, revision: revision, reusing: workingTreeAbstraction)
            try Task.checkCancellation()
            workingTreeAbstraction = report
            return report
        case .commit(let id):
            let key = id as NSString
            let report = try await CodeAbstractness.load(from: repository, revision: revision,
                                                         reusing: commitAbstractions.object(forKey: key)?.report)
            try Task.checkCancellation()
            commitAbstractions.setObject(CachedAbstraction(report: report), forKey: key)
            return report
        }
    }

    private final class CachedAbstraction {
        let report: CodeAbstractness

        init(report: CodeAbstractness) {
            self.report = report
        }
    }

    func loadChanges(for comparison: GitCommitComparison) async throws -> GitCommitDiff.Changes {
        defer { withExtendedLifetime(self) {} }
        return try await GitCommitDiff.changes(for: comparison, in: repository)
    }

    func loadCodeLifetime(for revision: GitRevision) async throws -> CodeLifetime {
        defer { withExtendedLifetime(self) {} }
        return try await CodeLifetime.load(in: repository, revision: revision)
    }

    func loadLineLifetime(commitID: String, path: Data, isWorkingTree: Bool,
                          lineCount: Int) async throws -> [Double] {
        defer { withExtendedLifetime(self) {} }
        return try await CodeLifetime.lineIntensities(in: repository, commitID: commitID, path: path,
                                                     isWorkingTree: isWorkingTree, lineCount: lineCount)
    }

    func captureWorkingTree(replacing previous: GitWorkingTreeSnapshot?) async throws
        -> (snapshot: GitWorkingTreeSnapshot, changes: GitCommitDiff.LineCounts?) {
        defer { withExtendedLifetime(self) {} }
        return try await GitWorkingTreeSnapshot.capture(in: repository, replacing: previous)
    }

    func loadPatch(for change: GitCommitDiff.Change, in comparison: GitCommitComparison) async throws -> GitCommitDiff.Patch {
        defer { withExtendedLifetime(self) {} }
        return try await GitCommitDiff.patch(for: change, in: comparison, repository: repository)
    }

    func file(at path: Data, in revision: GitRevision) async throws -> GitFile {
        defer { withExtendedLifetime(self) {} }
        guard let name = String(data: path, encoding: .utf8) else { throw GitRepository.ReadError.commandFailed }
        switch revision {
        case .workingTree:
            return .workingTree(id.appending(path: name))
        case .commit(let commitID):
            let bytes = try await repository.read(["--literal-pathspecs", "ls-tree", "-z", "--full-tree", commitID, "--", name])
            guard let record = bytes.split(separator: 0).first,
                  let entry = GitTreeEntry(record), entry.path == path, let file = entry.file else {
                throw GitRepository.ReadError.commandFailed
            }
            return file
        }
    }

    func readBlob(_ objectID: String, upToCount limit: Int) async throws -> Data {
        defer { withExtendedLifetime(self) {} }
        return try await repository.read(["cat-file", "blob", objectID], upToCount: limit)
    }

    private static func isRepository(at directory: URL) throws -> Bool {
        let entry = directory.appending(path: ".git").resolvingSymlinksInPath()
        let gitDirectory: URL
        if try entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
            gitDirectory = entry
        } else {
            guard let pointer = try metadataText(at: entry), pointer.hasPrefix("gitdir: "),
                  let target = metadataDirectory(String(pointer.dropFirst("gitdir: ".count)), relativeTo: directory)
            else { return false }
            gitDirectory = target
        }

        guard try hasGitHEAD(in: gitDirectory) else { return false }

        let commonDirectory: URL
        do {
            guard let path = try metadataText(at: gitDirectory.appending(path: "commondir")),
                  let target = metadataDirectory(path, relativeTo: gitDirectory)
            else { return false }
            commonDirectory = target
        } catch let error as CocoaError where isMissing(error) {
            commonDirectory = gitDirectory
        }

        let objects = commonDirectory.appending(path: "objects").resolvingSymlinksInPath()
        let refs = commonDirectory.appending(path: "refs").resolvingSymlinksInPath()
        return try objects.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
            && refs.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
    }

    private static func hasGitHEAD(in directory: URL) throws -> Bool {
        let url = directory.appending(path: "HEAD")
        if try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
            return try FileManager.default.destinationOfSymbolicLink(atPath: url.path).hasPrefix("refs/")
        }
        guard let head = try metadataText(at: url) else { return false }
        if head.hasPrefix("ref:") {
            let reference = head.dropFirst("ref:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            return reference.hasPrefix("refs/") && reference.count > "refs/".count
        }
        let hash = head.trimmingCharacters(in: .newlines)
        return (hash.utf8.count == 40 || hash.utf8.count == 64) && hash.allSatisfy(\.isHexDigit)
    }

    private static func metadataText(at url: URL) throws -> String? {
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return nil }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        // These files contain only a reference, an object ID, or a single path.
        guard let data = try file.read(upToCount: 8193), data.count <= 8192 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func metadataDirectory(_ path: String, relativeTo base: URL) -> URL? {
        let path = path.trimmingCharacters(in: .newlines)
        guard !path.isEmpty, !path.contains("\0") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true, relativeTo: base).absoluteURL.resolvingSymlinksInPath()
    }

    private static func isMissing(_ error: CocoaError) -> Bool {
        error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile
    }

    private static func items(in directory: URL) throws -> [ProjectNavigatorItem] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
        return entries.compactMap { entry in
            let name = entry.lastPathComponent
            guard name != ".git" else { return nil }
            let values = try? entry.resourceValues(forKeys: keys)
            if values?.isDirectory == true, values?.isSymbolicLink == false {
                return ProjectNavigatorItem(directory: name) {
                    (try? items(in: entry)) ?? []
                }
            }
            return ProjectNavigatorItem(name, file: .workingTree(entry))
        }.sorted { $0.precedes($1) }
    }

    enum ImportError: LocalizedError {
        case notRepository(String)
        case unreadable(String)
        case cannotRemember(String)

        var errorDescription: String? {
            switch self {
            case .notRepository: String(localized: "No Git Repository Found")
            case .unreadable: String(localized: "Couldn’t Read Project")
            case .cannotRemember: String(localized: "Couldn’t Remember Project")
            }
        }

        var failureReason: String? {
            switch self {
            case .notRepository(let name):
                String(localized: "“\(name)” doesn’t contain a valid Git repository. Choose the project’s root folder.")
            case .unreadable(let name):
                String(localized: "GitLance couldn’t read “\(name)” or its Git metadata. Check that you have access to both.")
            case .cannotRemember(let name):
                String(localized: "“\(name)” is open, but GitLance couldn’t save access to reopen it automatically.")
            }
        }
    }
}
