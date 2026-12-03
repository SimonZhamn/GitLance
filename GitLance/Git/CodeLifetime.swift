import Foundation

nonisolated struct CodeLifetime: Sendable {
    struct Paths: Equatable, Sendable {
        let files: [Data: Double]
        let directories: [Data: Double]

        func intensity(at path: Data, isDirectory: Bool) -> Double? {
            isDirectory ? directories[path] : files[path]
        }
    }

    private static let outputLimit = 16 * 1_048_576
    private static let logOptions = [
        "log", "--first-parent", "--diff-merges=first-parent", "--no-show-signature", "--format=%x00",
        "--no-color", "--no-ext-diff", "--no-textconv", "--no-relative"
    ]
    private static let hunkOptions = ["--patch", "--unified=0", "--inter-hunk-context=0"]

    let commitID: String
    let paths: Paths

    @concurrent static func load(in repository: GitRepository, revision: GitRevision) async throws -> Self {
        let reference = switch revision {
        case .commit(let commitID): commitID
        case .workingTree: "HEAD"
        }
        let resolved = try await repository.read(["rev-parse", "--verify", reference + "^{commit}"])
        let commitID = String(decoding: resolved, as: UTF8.self).trimmingCharacters(in: .newlines)
        async let tracked = repository.read(["ls-tree", "-rz", "--name-only", commitID, "--"])
        async let log = repository.read(logOptions + ["--name-status", "--find-renames", "-z", commitID, "--"],
                                        upToCount: outputLimit + 1)
        let paths = try await pathIntensities(tracked: tracked, log: log)
        return Self(commitID: commitID, paths: paths)
    }

    private static func pathIntensities(tracked: Data, log: Data) throws -> Paths {
        let trackedPaths = tracked.split(separator: 0)
        var activeFiles = Dictionary(uniqueKeysWithValues: trackedPaths.map { ($0, $0) })
        var files = Dictionary(uniqueKeysWithValues: trackedPaths.map { ($0, 0) })
        var directories: [Data: Int] = [:]
        for path in trackedPaths {
            for directory in ancestors(of: path) { directories[directory] = 0 }
        }

        var changedDirectories: Set<Data> = []
        var restoredFiles: [Data: Data] = [:]
        var records = completeRecords(in: log, boundary: Data([0, 0]))
            .split(separator: 0, omittingEmptySubsequences: false).makeIterator()
        while let status = records.next() {
            if status.isEmpty {
                try Task.checkCancellation()
                for directory in changedDirectories { directories[directory]? += 1 }
                changedDirectories.removeAll(keepingCapacity: true)
                activeFiles.merge(restoredFiles) { current, _ in current }
                restoredFiles.removeAll(keepingCapacity: true)
                continue
            }
            guard let kind = status.first(where: { $0 != 10 }), let path = records.next() else { break }
            changedDirectories.formUnion(ancestors(of: path))
            switch kind {
            case UInt8(ascii: "A"):
                activeFiles.removeValue(forKey: path)
            case UInt8(ascii: "R"):
                guard let destination = records.next() else { break }
                changedDirectories.formUnion(ancestors(of: destination))
                if let file = activeFiles.removeValue(forKey: destination) {
                    restoredFiles[path] = file
                    if !status.suffix(4).elementsEqual("R100".utf8) { files[file]? += 1 }
                }
            case UInt8(ascii: "M"), UInt8(ascii: "T"):
                if let file = activeFiles[path] { files[file]? += 1 }
            default:
                break
            }
        }
        return Paths(files: intensities(for: files), directories: intensities(for: directories))
    }

    private static func ancestors(of path: Data) -> [Data] {
        path.indices.compactMap { path[$0] == 47 ? path[..<$0] : nil }
    }

    private static func intensities(for counts: [Data: Int]) -> [Data: Double] {
        let scale = IntensityScale(counts.values)
        return counts.reduce(into: [:]) { result, entry in
            let intensity = scale(entry.value)
            if intensity > 0 { result[entry.key] = intensity }
        }
    }

    @concurrent static func lineIntensities(in repository: GitRepository, commitID: String, path: Data,
                                           isWorkingTree: Bool, lineCount: Int) async throws -> [Double] {
        guard lineCount > 0, let path = String(data: path, encoding: .utf8) else { return [] }
        async let log = repository.read(
            ["--literal-pathspecs"] + logOptions + ["--follow", "--find-renames"] + hunkOptions
                + [commitID, "--", path],
            upToCount: outputLimit + 1
        )
        var currentLines = (0..<lineCount).map(Optional.some)
        var counts = [Int](repeating: 0, count: lineCount)
        if isWorkingTree {
            let workingDiff = try await repository.read(
                ["--literal-pathspecs", "diff", "--no-ext-diff", "--no-textconv", "--no-relative", "--no-color", "--no-renames"]
                    + hunkOptions + [commitID, "--", path],
                upToCount: outputLimit + 1
            )
            guard workingDiff.count <= outputLimit,
                  let changes = hunks(in: workingDiff),
                  rewind(currentLines: &currentLines, through: changes) else { return [] }
        }

        for patch in try await completeRecords(in: log, boundary: Data([0])).split(separator: 0) {
            try Task.checkCancellation()
            if !currentLines.contains(where: { $0 != nil }) { break }
            guard let changes = hunks(in: patch),
                  rewind(currentLines: &currentLines, through: changes, counting: { counts[$0] += 1 }) else { break }
        }
        let scale = IntensityScale(counts)
        return counts.map { scale($0) }
    }

    private struct Hunk {
        let before: Range<Int>
        let after: Range<Int>

        var replacedLines: Range<Int> {
            after.lowerBound..<(after.lowerBound + min(before.count, after.count))
        }

        init?(_ header: Data) {
            let fields = header.split(separator: 32, maxSplits: 4)
            guard fields.count >= 4, fields[0].elementsEqual("@@".utf8),
                  fields[3].elementsEqual("@@".utf8),
                  let before = Self.range(fields[1]), let after = Self.range(fields[2]) else { return nil }
            self.before = before
            self.after = after
        }

        private static func range(_ field: Data) -> Range<Int>? {
            let parts = field.dropFirst().split(separator: 44, maxSplits: 1)
            guard let start = parts.first.flatMap({ Int(String(decoding: $0, as: UTF8.self)) }) else { return nil }
            let count = parts.count == 2 ? Int(String(decoding: parts[1], as: UTF8.self)) ?? 0 : 1
            let offset = count == 0 ? start : start - 1
            return offset >= 0 ? offset..<(offset + count) : nil
        }
    }

    private static func hunks(in patch: Data) -> [Hunk]? {
        var hunks: [Hunk] = []
        for line in patch.split(separator: 10) {
            if line.starts(with: "@@ ".utf8), let hunk = Hunk(line) { hunks.append(hunk) }
            if line.starts(with: "Binary files ".utf8) { return nil }
        }
        return hunks
    }

    private static func rewind(currentLines: inout [Int?], through hunks: [Hunk],
                               counting change: (Int) -> Void = { _ in }) -> Bool {
        guard !hunks.isEmpty else { return true }
        var previousLines: [Int?] = []
        var cursor = 0
        for hunk in hunks {
            guard hunk.after.lowerBound >= cursor, hunk.after.upperBound <= currentLines.count else { return false }
            previousLines.append(contentsOf: currentLines[cursor..<hunk.after.lowerBound])
            guard previousLines.count == hunk.before.lowerBound else { return false }
            let replaced = hunk.replacedLines
            previousLines.append(contentsOf: currentLines[replaced])
            previousLines.append(contentsOf: repeatElement(nil, count: hunk.before.count - replaced.count))
            cursor = hunk.after.upperBound
        }
        for hunk in hunks {
            for line in currentLines[hunk.replacedLines] {
                if let line { change(line) }
            }
        }
        previousLines.append(contentsOf: currentLines[cursor...])
        currentLines = previousLines
        return true
    }

    private static func completeRecords(in data: Data, boundary: Data) -> Data {
        guard data.count > outputLimit else { return data }
        // An incomplete last commit can end inside a path or hunk.
        guard let end = data.range(of: boundary, options: .backwards)?.upperBound else { return Data() }
        return data[..<end]
    }

    private struct IntensityScale {
        let minimum: Int
        let spread: Int

        init(_ counts: some Collection<Int>) {
            minimum = counts.min() ?? 0
            spread = (counts.max() ?? 0) - minimum
        }

        func callAsFunction(_ count: Int) -> Double {
            guard spread > 0 else { return 0 }
            return Double(count - minimum) / Double(spread)
        }
    }
}
