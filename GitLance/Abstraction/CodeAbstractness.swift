import CryptoKit
import Foundation

nonisolated struct CodeAbstractness: Sendable {
    struct Coverage: Encodable, Equatable, Sendable {
        struct Area: Encodable, Equatable, Sendable {
            let component: String
            let language: SourceLanguage
            let kind: AbstractionScope.Kind
            let release: String?
            var analyzed = 0
            var skipped: [String: Int] = [:]
        }

        var listedPaths = 0
        var unsupportedPaths = 0
        var unrepresentablePaths = 0
        var areas: [Area] = []
        var analyzedFiles: Int { areas.reduce(0) { $0 + $1.analyzed } }
        var skippedSourceFiles: Int { areas.reduce(0) { $0 + $1.skipped.values.reduce(0, +) } }
        fileprivate var hasUnavailableSource: Bool {
            areas.contains { $0.skipped[AbstractionSkipReason.unreadable.rawValue] != nil || $0.skipped[AbstractionSkipReason.missing.rawValue] != nil }
        }
    }

    private struct Entry {
        let path: Data
        let blob: String?
        let regular: Bool

        init?(_ record: Data.SubSequence, revision: GitRevision) {
            switch revision {
            case .workingTree:
                path = Data(record)
                blob = nil
                regular = true
            case .commit:
                guard let entry = GitTreeEntry(record) else { return nil }
                path = entry.path
                blob = entry.objectID
                regular = entry.isRegularFile
            }
        }
    }

    private struct AreaKey: Hashable {
        let component: String
        let language: SourceLanguage
        let kind: AbstractionScope.Kind
        let release: String?
    }

    private struct Source {
        let path: String
        let text: String
        let scope: AbstractionScope
        let syntax: SourceLanguage
    }

    private(set) var structure = SourceStructure()
    private(set) var coverage = Coverage()
    private(set) var baselineCommit: String?
    private(set) var analyzedContentSHA256 = ""
    private(set) var historyCommits: Int?
    private(set) var sampledHistoryCommits: Int?
    private(set) var coChangeHotspots: [AbstractionHistory.CoChange]?
    private var historyDigest: SHA256.Digest?
    private var packageRoots: Set<String> = []
    private var swiftPackageRoots: Set<String> = []

    private static let byteLimit = 1_048_576

    @concurrent static func load(from repository: GitRepository, revision: GitRevision,
                                 reusing cached: Self?) async throws -> Self {
        let baseline: String?
        switch revision {
        case .workingTree:
            let head = try await repository.read(["rev-parse", "--verify", "HEAD"], acceptingExitCodes: [0, 128])
            let id = String(decoding: head, as: UTF8.self).trimmingCharacters(in: .newlines)
            baseline = id.isEmpty ? nil : id
        case .commit(let id):
            let data = try await repository.read(["rev-parse", "--verify", "\(id)^{commit}"])
            baseline = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        }
        let historyLog = try await AbstractionHistory.readLog(from: repository, baseline: baseline)
        let historyDigest = historyLog.map { SHA256.hash(data: $0) }
        let matchingHistory = cached.flatMap { report in
            report.baselineCommit == baseline && report.historyDigest == historyDigest ? report : nil
        }

        let listing: Data
        if let commit = baseline, case .commit = revision {
            if let matchingHistory, !matchingHistory.coverage.hasUnavailableSource { return matchingHistory }
            listing = try await repository.read(["ls-tree", "-rz", "--full-tree", commit])
        } else {
            listing = try await repository.read(["ls-files", "--cached", "--others", "--exclude-standard", "-z"])
        }
        var report = Self()
        report.baselineCommit = baseline
        report.historyDigest = historyDigest
        var seen = Set<Data>()
        var entries: [(String, Entry)] = []
        for record in listing.split(separator: 0) {
            try Task.checkCancellation()
            guard let entry = Entry(record, revision: revision), seen.insert(entry.path).inserted else { continue }
            report.coverage.listedPaths += 1
            if let name = String(data: entry.path, encoding: .utf8) {
                entries.append((name, entry))
            } else {
                report.coverage.unrepresentablePaths += 1
            }
        }
        report.packageRoots = Set(entries.compactMap {
            AbstractionScope.exclusion(of: $0.0) == .packageManifest ? AbstractionScope.packageRoot(of: $0.0) : nil
        })
        report.swiftPackageRoots = Set(entries.compactMap { path, _ in
            (path as NSString).lastPathComponent == "Package.swift"
                && AbstractionScope.exclusion(of: path) == .packageManifest ? AbstractionScope.packageRoot(of: path) : nil
        })
        var sources: [Source] = []
        var areas: [AreaKey: Coverage.Area] = [:]
        var digest = SHA256()
        for (name, entry) in entries.sorted(by: { $0.1.path.lexicographicallyPrecedes($1.1.path) }) {
            try Task.checkCancellation()
            guard let syntax = SourceLanguage(path: name) else {
                report.coverage.unsupportedPaths += 1
                continue
            }
            let scope = AbstractionScope(path: name, packageRoots: report.packageRoots)
            let key = AreaKey(component: scope.component, language: syntax, kind: scope.kind, release: scope.release)
            var area = areas[key] ?? Coverage.Area(component: scope.component, language: syntax, kind: scope.kind, release: scope.release)
            let reason: AbstractionSkipReason?
            if let exclusion = AbstractionScope.exclusion(of: name) {
                reason = exclusion
            } else if !entry.regular {
                reason = .nonRegular
            } else {
                do {
                    let data: Data
                    if let blob = entry.blob {
                        data = try await repository.read(["cat-file", "blob", blob], upToCount: byteLimit + 1)
                    } else {
                        let url = repository.directory.appending(path: name)
                        let values = try url.resourceValues(forKeys: [.isRegularFileKey])
                        if values.isRegularFile != true || url.resolvingSymlinksInPath().standardizedFileURL != url.standardizedFileURL {
                            area.skipped[AbstractionSkipReason.nonRegular.rawValue, default: 0] += 1
                            areas[key] = area
                            continue
                        }
                        let file = try FileHandle(forReadingFrom: url)
                        defer { try? file.close() }
                        data = try file.read(upToCount: byteLimit + 1) ?? Data()
                    }
                    if data.count > byteLimit {
                        reason = .tooLarge
                    } else if let source = String(data: data, encoding: .utf8) {
                        if AbstractionScope.isGenerated(source) {
                            reason = .generated
                        } else {
                            sources.append(Source(path: name, text: source, scope: scope, syntax: syntax))
                            digest.update(data: entry.path)
                            digest.update(data: Data([0]))
                            digest.update(data: Data(SHA256.hash(data: data)))
                            area.analyzed += 1
                            reason = nil
                        }
                    } else {
                        reason = .invalidEncoding
                    }
                } catch {
                    try Task.checkCancellation()
                    let error = error as NSError
                    reason = error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError ? .missing : .unreadable
                }
            }
            if let reason { area.skipped[reason.rawValue, default: 0] += 1 }
            areas[key] = area
        }
        report.coverage.areas = areas.values.sorted {
            [$0.component, $0.language.rawValue, $0.kind.rawValue, $0.release ?? ""]
                .lexicographicallyPrecedes([$1.component, $1.language.rawValue, $1.kind.rawValue, $1.release ?? ""])
        }
        report.analyzedContentSHA256 = digest.finalize().map { String(format: "%02x", $0) }.joined()
        if let cached = matchingHistory, cached.analyzedContentSHA256 == report.analyzedContentSHA256,
           cached.coverage == report.coverage, cached.packageRoots == report.packageRoots,
           cached.swiftPackageRoots == report.swiftPackageRoots {
            return cached
        }
        var productionPaths: Set<String> = []
        for source in sources {
            try Task.checkCancellation()
            try report.structure.measure(source.text, path: source.path, scope: source.scope, syntax: source.syntax,
                                         swiftPackageRoots: report.swiftPackageRoots)
            if source.scope.kind == .production, source.scope.release == nil { productionPaths.insert(source.path) }
        }
        let history = historyLog.map(AbstractionHistory.init(log:)) ?? AbstractionHistory()
        report.historyCommits = history.commits?.count
        report.sampledHistoryCommits = history.sampledCommits
        report.coChangeHotspots = history.hotspots(in: productionPaths)
        try report.structure.finishComparison(history: history)
        return report
    }
}
