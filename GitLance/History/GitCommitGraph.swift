import Foundation

nonisolated struct GitCommitGraph: Sendable {
    struct Column {
        let id: String?
        let subject: String
        let lane: Int
        let branchPath: BranchPath?
        var outgoingEdges: [Edge]

        var isWorkingTree: Bool { id == nil }
        var revision: GitRevision { GitRevision(commitID: id) }
    }

    struct Edge {
        let childLane: Int
        let parentLane: Int
        let isDashed: Bool
        let branchPath: BranchPath

        var branch: Branch? { branchPath.branch }
    }

    enum BranchPath: Hashable {
        case named(Branch)
        case unnamed(tipID: String)

        var branch: Branch? {
            guard case .named(let branch) = self else { return nil }
            return branch
        }
    }

    struct Branch: Hashable {
        let reference: String
        let commitID: String

        var isLocal: Bool { reference.hasPrefix("refs/heads/") }

        var name: String {
            String(reference.dropFirst(isLocal ? "refs/heads/".count : "refs/remotes/".count))
        }

        var unqualifiedName: String {
            if isLocal { return name }
            return String(name.split(separator: "/", maxSplits: 1).last ?? "")
        }
    }

    enum LoadError: LocalizedError {
        case gitUnavailable
        case unreadableHistory

        var errorDescription: String? {
            switch self {
            case .gitUnavailable:
                String(localized: "Git history requires Xcode or the Command Line Tools.")
            case .unreadableHistory:
                String(localized: "Couldn’t read this project’s Git history.")
            }
        }
    }

    let columns: [Column]
    let laneCount: Int
    let mainBranch: Branch?
    let mainLane: Int
    private let indicesByRevision: [GitRevision: Int]

    func index(of revision: GitRevision) -> Int? { indicesByRevision[revision] }

    func defaultComparison(selectedCommitID: String?) -> GitCommitComparison? {
        guard columns.count > 1, let selected = index(of: GitRevision(commitID: selectedCommitID)) else { return nil }
        let target = max(1, selected)
        return comparison(between: columns[target - 1].revision, and: columns[target].revision)
    }

    func comparison(between first: GitRevision, and second: GitRevision) -> GitCommitComparison? {
        guard let firstIndex = index(of: first), let secondIndex = index(of: second), firstIndex != secondIndex else { return nil }
        let firstIsOlder = first != .workingTree && (second == .workingTree || firstIndex < secondIndex)
        return firstIsOlder ? GitCommitComparison(base: first, target: second) : GitCommitComparison(base: second, target: first)
    }

    @concurrent static func load(in repository: GitRepository) async -> Result<Self, LoadError> {
        async let refs = try? repository.read([
            "for-each-ref", "--format=%(objectname)%09%(refname)%09%(symref)", "refs/heads", "refs/remotes"
        ])
        async let currentBranch = try? repository.read(["symbolic-ref", "--quiet", "HEAD"])
        let head = try? await repository.read(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"])
        let headID = head.map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .newlines) }
        let arguments = [
            "log", "--all", "--date-order", "--no-color", "--no-decorate",
            "--no-show-signature", "--no-notes", "--no-patch",
            "-z", "--format=%H%x00%P%x00%s"
        ] + (headID.map { [$0] } ?? []) + ["--"]
        do {
            let output = try await repository.read(arguments)
            let branches = await refs.map(parseBranches) ?? []
            let headReference = await currentBranch.map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .newlines) }
            return .success(Self(commits: parseCommits(output), headID: headID, branches: branches, headReference: headReference))
        } catch GitRepository.ReadError.gitUnavailable {
            return .failure(.gitUnavailable)
        } catch {
            return .failure(.unreadableHistory)
        }
    }

    struct Commit {
        let id: String
        let parentIDs: [String]
        let subject: String
    }

    private static func parseCommits(_ output: Data) -> [Commit] {
        let fields = output.split(separator: 0, omittingEmptySubsequences: false)
        guard fields.count > 1 else { return [] }
        return stride(from: 0, to: fields.count - 2, by: 3).map { index in
            Commit(
                id: String(decoding: fields[index], as: UTF8.self),
                parentIDs: fields[index + 1].split(separator: 32).map { String(decoding: $0, as: UTF8.self) },
                subject: String(decoding: fields[index + 2], as: UTF8.self)
            )
        }
    }

    private static func parseBranches(_ output: Data) -> [Branch] {
        String(decoding: output, as: UTF8.self).split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 3, fields[2].isEmpty else { return nil }
            return Branch(reference: String(fields[1]), commitID: String(fields[0]))
        }
    }

    private struct PendingEdge {
        let commitID: String
        let branchPath: BranchPath
    }

    init(commits: [Commit], headID: String?, branches: [Branch] = [], headReference: String? = nil) {
        let commitIndices = Dictionary(uniqueKeysWithValues: commits.enumerated().map { ($0.element.id, $0.offset) })
        let branchTips = branches.filter { commitIndices[$0.commitID] != nil }
        let main = Self.preferredMainBranch(in: branchTips)
        let checkedOutBranch = branchTips.first { $0.reference == headReference }
        let otherBranches = branchTips.filter { $0 != main }.sorted { lhs, rhs in
            let left = commitIndices[lhs.commitID] ?? 0
            let right = commitIndices[rhs.commitID] ?? 0
            if left != right { return left > right }
            if lhs == checkedOutBranch { return rhs != checkedOutBranch }
            if rhs == checkedOutBranch { return false }
            if lhs.isLocal != rhs.isLocal { return lhs.isLocal }
            return lhs.reference < rhs.reference
        }
        let orderedBranches = [main].compactMap { $0 } + otherBranches
        var pathByCommit: [String: BranchPath] = [:]
        func assignPath(_ path: BranchPath, from tipID: String) {
            var id: String? = tipID
            while let commitID = id, pathByCommit[commitID] == nil, let index = commitIndices[commitID] {
                pathByCommit[commitID] = path
                id = commits[index].parentIDs.first
            }
        }
        for branch in orderedBranches {
            assignPath(.named(branch), from: branch.commitID)
        }
        for commit in commits where pathByCommit[commit.id] == nil {
            assignPath(.unnamed(tipID: commit.id), from: commit.id)
        }

        let headIndex = headID.flatMap { commitIndices[$0] }
        let workingTreeParents = headIndex.map { [commits[$0].id] } ?? []
        let workingTreePath = checkedOutBranch.map(BranchPath.named) ?? headID.flatMap { pathByCommit[$0] }
        var history = commits.map(Optional.some)
        history.insert(nil, at: headIndex ?? 0)

        let firstSideLane = main == nil ? 0 : 1
        var pending: [PendingEdge?] = Array(repeating: nil, count: firstSideLane)
        var newestFirst: [Column] = []
        newestFirst.reserveCapacity(history.count)
        var maxLanes = pending.count

        func freeLane() -> Int {
            if let lane = pending[firstSideLane...].firstIndex(where: { $0 == nil }) { return lane }
            pending.append(nil)
            return pending.count - 1
        }

        for commit in history {
            let isWorkingTree = commit == nil
            let branchPath = if let commit { pathByCommit[commit.id] } else { workingTreePath }
            let branch = branchPath?.branch
            let isMain = main != nil && branch == main && (!isWorkingTree || headID == main?.commitID)
            let arrivals = pending.indices.filter { pending[$0] != nil && pending[$0]?.commitID == commit?.id }
            let lane = isMain ? 0 : (arrivals.first { pending[$0]?.branchPath.branch == branch } ?? arrivals.first ?? freeLane())

            let joiningLanes = Set(arrivals.filter { $0 != lane })
            if !joiningLanes.isEmpty, let previous = newestFirst.indices.last {
                newestFirst[previous].outgoingEdges = newestFirst[previous].outgoingEdges.map { edge in
                    guard joiningLanes.contains(edge.parentLane) else { return edge }
                    return Edge(childLane: edge.childLane, parentLane: lane, isDashed: edge.isDashed, branchPath: edge.branchPath)
                }
            }
            for arrival in arrivals { pending[arrival] = nil }
            var outgoingEdges = pending.indices.compactMap { index -> Edge? in
                guard let edge = pending[index] else { return nil }
                return Edge(childLane: index, parentLane: index, isDashed: false, branchPath: edge.branchPath)
            }

            for (index, parentID) in (commit?.parentIDs ?? workingTreeParents).enumerated() {
                guard let branchPath, let parentPath = pathByCommit[parentID] else { continue }
                let staysOnChildBranch = index == 0 || (main != nil && parentPath.branch == main)
                let edgePath = staysOnChildBranch ? branchPath : parentPath
                let edgeBranch = edgePath.branch
                let matchingLane = pending.firstIndex { $0?.commitID == parentID && $0?.branchPath.branch == edgeBranch }
                let sharedLane = pending.firstIndex { $0?.commitID == parentID }
                let continuesParentPath = edgePath == parentPath
                let parentLane: Int
                if isMain && index == 0 {
                    parentLane = 0
                } else {
                    let continuingBranch = edgeBranch != nil && continuesParentPath
                    let preferredLane = index == 0 && lane >= firstSideLane && pending[lane] == nil ? lane : nil
                    parentLane = matchingLane ?? (continuingBranch ? nil : sharedLane) ?? preferredLane ?? freeLane()
                }
                if pending[parentLane] == nil || (continuesParentPath && pending[parentLane]?.commitID == parentID) {
                    pending[parentLane] = PendingEdge(commitID: parentID, branchPath: edgePath)
                }
                outgoingEdges.append(Edge(childLane: lane, parentLane: parentLane, isDashed: isWorkingTree, branchPath: edgePath))
            }

            maxLanes = max(maxLanes, pending.count)
            while pending.count > firstSideLane, pending[pending.count - 1] == nil {
                pending.removeLast()
            }

            newestFirst.append(Column(
                id: commit?.id, subject: commit?.subject ?? "", lane: lane, branchPath: branchPath,
                outgoingEdges: outgoingEdges
            ))
        }

        let centerLane = main == nil ? 0 : (maxLanes - 1) / 2
        func displayLane(_ lane: Int) -> Int {
            guard main != nil else { return lane }
            return lane.isMultiple(of: 2) ? centerLane - lane / 2 : centerLane + (lane + 1) / 2
        }
        columns = newestFirst.reversed().map { column in
            Column(id: column.id, subject: column.subject, lane: displayLane(column.lane), branchPath: column.branchPath,
                   outgoingEdges: column.outgoingEdges.map { edge in
                       Edge(childLane: displayLane(edge.childLane), parentLane: displayLane(edge.parentLane),
                            isDashed: edge.isDashed, branchPath: edge.branchPath)
                   })
        }
        indicesByRevision = Dictionary(uniqueKeysWithValues: columns.enumerated().map { ($0.element.revision, $0.offset) })
        mainBranch = main
        mainLane = centerLane
        laneCount = maxLanes
    }

    private static func preferredMainBranch(in branches: [Branch]) -> Branch? {
        let names = ["main", "master", "trunk", "default"]
        for local in [true, false] {
            for name in names {
                if let branch = branches.first(where: { $0.isLocal == local && $0.unqualifiedName == name }) {
                    return branch
                }
            }
        }
        return nil
    }
}
