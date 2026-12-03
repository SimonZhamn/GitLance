import Foundation

nonisolated struct AbstractionHistory: Sendable {
    struct Pair: Hashable, Encodable, Sendable {
        let first: String
        let second: String

        init(_ first: String, _ second: String) {
            (self.first, self.second) = first < second ? (first, second) : (second, first)
        }
    }

    struct CoChange: Encodable, Sendable {
        let files: Pair
        let jointCommits: Int
        let firstFileCommits: Int
        let secondFileCommits: Int

        let unionCommits: Int
        let jaccard: Double

        var hasSupport: Bool { jointCommits >= 3 && jointCommits * 2 >= unionCommits }
    }

    static let commitLimit = 80
    static let pathLimit = 40

    let commits: [Set<String>]?
    let sampledCommits: Int?
    private let changes: [String: Int]
    private let jointChanges: [Pair: Int]

    init(commits: [Set<String>]? = nil, sampledCommits: Int? = nil) {
        self.commits = commits
        self.sampledCommits = sampledCommits ?? commits?.count
        var changes: [String: Int] = [:]
        var jointChanges: [Pair: Int] = [:]
        for commit in commits ?? [] {
            let paths = commit.sorted()
            for (index, path) in paths.enumerated() {
                changes[path, default: 0] += 1
                for other in paths.dropFirst(index + 1) {
                    jointChanges[Pair(path, other), default: 0] += 1
                }
            }
        }
        self.changes = changes
        self.jointChanges = jointChanges
    }

    func coChanges(in paths: Set<String>) -> Int? {
        commits?.count { commit in
            (commit.count < paths.count ? commit : paths).lazy
                .filter { commit.contains($0) && paths.contains($0) }.prefix(2).count == 2
        }
    }

    func strongestPair(in paths: Set<String>) -> CoChange? {
        let ordered = paths.sorted()
        var strongest: CoChange?
        for (index, path) in ordered.enumerated() {
            for other in ordered.dropFirst(index + 1) {
                let pair = Pair(path, other)
                guard let joint = jointChanges[pair], joint >= 3 else { continue }
                let match = evidence(for: pair, joint: joint)
                if match.hasSupport, strongest.map({ Self.precedes(match, $0) }) ?? true {
                    strongest = match
                }
            }
        }
        return strongest
    }

    func hotspots(in productionPaths: Set<String>) -> [CoChange]? {
        guard commits != nil else { return nil }
        return jointChanges.compactMap { pair, joint in
            guard joint >= 3, productionPaths.contains(pair.first), productionPaths.contains(pair.second) else { return nil }
            let match = evidence(for: pair, joint: joint)
            return match.hasSupport ? match : nil
        }.sorted(by: Self.precedes)
    }

    private func evidence(for pair: Pair, joint: Int) -> CoChange {
        let first = changes[pair.first, default: 0]
        let second = changes[pair.second, default: 0]
        let union = first + second - joint
        return CoChange(files: pair, jointCommits: joint, firstFileCommits: first, secondFileCommits: second,
                        unionCommits: union, jaccard: Double(joint) / Double(union))
    }

    private static func precedes(_ lhs: CoChange, _ rhs: CoChange) -> Bool {
        if lhs.jaccard != rhs.jaccard { return lhs.jaccard > rhs.jaccard }
        if lhs.jointCommits != rhs.jointCommits { return lhs.jointCommits > rhs.jointCommits }
        if lhs.files.first != rhs.files.first { return lhs.files.first < rhs.files.first }
        return lhs.files.second < rhs.files.second
    }

    static func readLog(from repository: GitRepository, baseline: String?) async throws -> Data? {
        guard let baseline else { return nil }
        let limit = 4_194_304
        let data: Data
        do {
            data = try await repository.read(["log", "--max-count=\(commitLimit)", "--no-merges", "--no-show-signature",
                                              "--format=%x00%H", "--name-only", "--no-relative", "--no-renames", "-z", baseline, "--"],
                                             upToCount: limit)
        } catch {
            try Task.checkCancellation()
            return nil
        }
        return data.count < limit ? data : nil
    }

    init(log data: Data) {
        var commits: [Set<String>] = []
        var sampled = 0
        var pathCount = 0
        var paths: Set<String> = []
        var expectsCommit = false
        for record in data.split(separator: 0, omittingEmptySubsequences: false) {
            if record.isEmpty {
                if (1...Self.pathLimit).contains(pathCount) { commits.append(paths) }
                pathCount = 0
                paths.removeAll(keepingCapacity: true)
                expectsCommit = true
            } else if expectsCommit {
                sampled += 1
                expectsCommit = false
            } else {
                let pathBytes = pathCount == 0 && record.first == 10 ? record.dropFirst() : record
                pathCount += 1
                if pathCount <= Self.pathLimit, let path = String(bytes: pathBytes, encoding: .utf8) { paths.insert(path) }
            }
        }
        self.init(commits: commits, sampledCommits: sampled)
    }
}
