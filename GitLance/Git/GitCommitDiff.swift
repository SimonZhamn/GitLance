import Foundation

nonisolated struct GitCommitComparison: Hashable, Sendable {
    enum Endpoint {
        case base, target
    }

    let base: GitRevision
    let target: GitRevision

    subscript(_ endpoint: Endpoint) -> GitRevision {
        endpoint == .base ? base : target
    }

    var includesWorkingTree: Bool { base == .workingTree || target == .workingTree }

    fileprivate var diffArguments: [String] {
        let revisions: [String] = switch (base, target) {
        case (.commit(let base), .commit(let target)): [base, target]
        case (.commit(let base), .workingTree): [base]
        case (.workingTree, .commit(let target)): ["-R", target]
        case (.workingTree, .workingTree): []
        }
        return ["--literal-pathspecs", "-c", "diff.suppressBlankEmpty=false", "diff", "--no-color", "--no-ext-diff", "--no-textconv",
                "--no-relative", "--no-renames", "--submodule=short", "--ignore-submodules=none"] + revisions
    }
}

nonisolated enum GitCommitDiff {
    enum Status: Sendable {
        case added, deleted, modified

        var title: String {
            switch self {
            case .added: String(localized: "Added")
            case .deleted: String(localized: "Deleted")
            case .modified: String(localized: "Modified")
            }
        }
    }

    struct Selection: Hashable, Sendable {
        let path: Data
        let isDirectory: Bool

        var displayPath: String { String(decoding: path, as: UTF8.self) }
    }

    struct LineCounts: Codable, Hashable, Sendable {
        var added = 0
        var deleted = 0

        var isEmpty: Bool { added == 0 && deleted == 0 }
    }

    static func lineCountsByPath(in numstat: Data) -> [Data: LineCounts] {
        var counts: [Data: LineCounts] = [:]
        for record in numstat.split(separator: 0) {
            guard let stat = parseNumstatRecord(record), stat.counts?.isEmpty != true else { continue }
            counts[stat.path] = stat.counts ?? LineCounts()
        }
        return counts
    }

    static func parseNumstatRecord(_ record: Data) -> (path: Data, counts: LineCounts?)? {
        let fields = record.split(separator: 9, maxSplits: 2)
        guard fields.count == 3 else { return nil }
        let added = Int(String(decoding: fields[0], as: UTF8.self))
        let deleted = Int(String(decoding: fields[1], as: UTF8.self))
        let counts: LineCounts? = if let added, let deleted { LineCounts(added: added, deleted: deleted) } else { nil }
        return (fields[2], counts)
    }

    struct Change: Hashable, Sendable {
        let status: Status
        let path: Data
        let lines: LineCounts

        var selection: Selection { Selection(path: path, isDirectory: false) }
        var displayPath: String { selection.displayPath }

        fileprivate var directoryStatus: Status {
            guard status == .modified else { return status }
            if lines.added > 0 && lines.deleted == 0 { return .added }
            if lines.deleted > 0 && lines.added == 0 { return .deleted }
            return .modified
        }
    }

    struct DirectoryChange: Equatable, Sendable {
        private(set) var status: Status
        private(set) var lines = LineCounts()

        fileprivate init(status: Status) {
            self.status = status
        }

        fileprivate mutating func include(_ change: Change) {
            if status != change.directoryStatus { status = .modified }
            lines.added += change.lines.added
            lines.deleted += change.lines.deleted
        }
    }

    struct Changes: Equatable, Sendable {
        let files: [Data: Change]
        let directories: [Data: DirectoryChange]

        func lineCounts(for selection: Selection) -> LineCounts? {
            selection.isDirectory ? directories[selection.path]?.lines : files[selection.path]?.lines
        }
    }

    struct Patch: Sendable {
        enum LineKind: Sendable {
            case context, added, deleted, omitted
        }

        struct Line: Sendable {
            let kind: LineKind
            let text: String
        }

        let lines: [Line]
        let isTruncated: Bool
    }

    @concurrent static func changes(for comparison: GitCommitComparison, in repository: GitRepository) async throws -> Changes {
        guard comparison.base != comparison.target else { return Changes(files: [:], directories: [:]) }

        let arguments = comparison.diffArguments
        async let names = repository.read(arguments + ["--name-status", "-z", "--"])
        async let statistics = repository.read(arguments + ["--numstat", "-z", "--"])
        async let untracked = comparison.includesWorkingTree
            ? repository.read(["ls-files", "--others", "--exclude-standard", "-z", "--"]) : Data()

        let lineCountsByPath = try await lineCountsByPath(in: statistics)

        var fields = try await names.split(separator: 0).makeIterator()
        var files: [Data: Change] = [:]
        var knownPaths: Set<Data> = []
        while let code = fields.next(), let path = fields.next() {
            guard knownPaths.insert(path).inserted else { continue }
            let status: Status
            switch code.first {
            case 65: status = .added
            case 68: status = .deleted
            default:
                guard lineCountsByPath[path] != nil else { continue }
                status = .modified
            }
            files[path] = Change(status: status, path: path, lines: lineCountsByPath[path] ?? LineCounts())
        }

        let untrackedStatus: Status = comparison.target == .workingTree ? .added : .deleted
        for path in try await untracked.split(separator: 0) where knownPaths.insert(path).inserted {
            try Task.checkCancellation()
            let count = untrackedLineCount(at: path, in: repository)
            let lines = untrackedStatus == .added ? LineCounts(added: count) : LineCounts(deleted: count)
            files[path] = Change(status: untrackedStatus, path: path, lines: lines)
        }

        var directories: [Data: DirectoryChange] = [:]
        for file in files.values {
            let initial = DirectoryChange(status: file.directoryStatus)
            directories[Data(), default: initial].include(file)
            for slash in file.path.indices where file.path[slash] == 47 {
                directories[Data(file.path[..<slash]), default: initial].include(file)
            }
        }
        return Changes(files: files, directories: directories)
    }

    private static func untrackedLineCount(at path: Data, in repository: GitRepository) -> Int {
        guard let path = String(data: path, encoding: .utf8) else { return 0 }
        let url = repository.directory.appending(path: path)
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true {
                let destination = try FileManager.default.destinationOfSymbolicLink(atPath: url.path)
                return destination.utf8.count(where: { $0 == 10 }) + (destination.utf8.last == 10 ? 0 : 1)
            }
            guard values.isRegularFile == true else { return 0 }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var count = 0
            var lastByte: UInt8?
            while let bytes = try file.read(upToCount: 65_536), !bytes.isEmpty {
                try Task.checkCancellation()
                if lastByte == nil, bytes.prefix(8_000).contains(0) { return 0 }
                count += bytes.count(where: { $0 == 10 })
                lastByte = bytes.last
            }
            if let lastByte, lastByte != 10 { count += 1 }
            return count
        } catch {
            return 0
        }
    }

    @concurrent static func patch(for change: Change, in comparison: GitCommitComparison,
                                  repository: GitRepository) async throws -> Patch {
        guard let path = String(data: change.path, encoding: .utf8) else { throw GitRepository.ReadError.commandFailed }
        let limit = 1_048_576
        let arguments = comparison.diffArguments + [
            "--patch", "--inter-hunk-context=0",
            "--output-indicator-new=+", "--output-indicator-old=-", "--output-indicator-context= "
        ]
        let full = try await repository.read(arguments + ["--unified=1000000", "--", path], upToCount: limit + 1)
        let showsFullContext = full.count <= limit
        let bytes = showsFullContext ? full
            : try await repository.read(arguments + ["--unified=3", "--", path], upToCount: limit + 1)
        let isTruncated = bytes.count > limit
        var visibleBytes = bytes.prefix(limit)
        if isTruncated {
            visibleBytes = visibleBytes.lastIndex(of: 10).map { visibleBytes[...$0] } ?? Data()
        }

        var lines: [Patch.Line] = []
        var inHunk = false
        for record in visibleBytes.split(separator: 10, omittingEmptySubsequences: false) {
            guard let prefix = record.first else { continue }
            if record.starts(with: "diff --git ".utf8) {
                inHunk = false
                continue
            }
            if record.starts(with: "@@ ".utf8) {
                inHunk = true
                if !showsFullContext { lines.append(.init(kind: .omitted, text: "⋯")) }
                continue
            }
            guard inHunk else { continue }
            let kind: Patch.LineKind
            switch prefix {
            case 32: kind = .context
            case 43: kind = .added
            case 45: kind = .deleted
            default: continue
            }
            let content = record.last == 13 ? record.dropLast().dropFirst() : record.dropFirst()
            lines.append(.init(kind: kind, text: String(decoding: content, as: UTF8.self)))
        }
        if !showsFullContext, !isTruncated, !lines.isEmpty {
            lines.append(.init(kind: .omitted, text: "⋯"))
        }
        return Patch(lines: lines, isTruncated: isTruncated)
    }
}
