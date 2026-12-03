import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct AbstractionReportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    private let report: Report

    init(project: String, revision: GitRevision, report: CodeAbstractness) {
        self.report = Report(project: project, snapshot: Report.Snapshot(revision, report: report))
    }

    init(configuration: ReadConfiguration) throws {
        throw CocoaError(.fileReadUnsupportedScheme)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return FileWrapper(regularFileWithContents: try encoder.encode(report))
    }

    nonisolated struct Report: Encodable, Sendable {
        let schemaVersion = 3
        let project: String
        let snapshot: Snapshot
        let notes = [
            "Source ranges are repository-relative, one-based, and inclusive. Previews contain up to 12 lines.",
            "The fingerprint covers analyzed paths and source bytes. A working-tree base commit identifies HEAD at scan start.",
            "Clone candidates use lexical structure. Priority considers shared code size, control flow, occurrence count, scope, framework entry points, and the strongest supported historical pair.",
            "History samples up to \(AbstractionHistory.commitLimit) non-merge commits at each snapshot and keeps commits touching 1–\(AbstractionHistory.pathLimit) paths. File identities use paths. Pair hotspots require at least 3 joint commits and Jaccard ≥ 0.5.",
            "Swift dependencies come from explicit type positions in production declarations. Scope uses conventional SwiftPM targets, with path-based components elsewhere. Ambiguous references and references outside the snapshot remain unresolved. Call bodies, inferred types and compiler build conditions are outside this graph.",
            "Propagation cost counts directed reachable file pairs including self, divided by all possible pairs. Connected propagation cost uses distinct pairs among files with at least one edge. Reachability is omitted above \(SwiftDependencyGraph.maxReachabilityComponents) connected strongly connected components.",
            "Cycle groups are mutually reachable Swift files. Each dependency edge provides one representative reference. Incoming and outgoing counts use distinct file edges.",
            "Tests, benchmarks, and recognized release roots are compared within their own clone scopes. Highly repetitive seeds are omitted."
        ]

        private enum CodingKeys: String, CodingKey {
            case schemaVersion, project, notes
        }

        func encode(to encoder: any Encoder) throws {
            try snapshot.encode(to: encoder)
            var metadata = encoder.container(keyedBy: CodingKeys.self)
            try metadata.encode(schemaVersion, forKey: .schemaVersion)
            try metadata.encode(project, forKey: .project)
            try metadata.encode(notes, forKey: .notes)
        }

        struct Snapshot: Encodable, Sendable {
            let revision: Revision
            let coverage: CodeAbstractness.Coverage
            let analyzedFiles: Int
            let skippedSourceFiles: Int
            let historyCommits: Int?
            let sampledHistoryCommits: Int?
            let coChangeHotspots: [AbstractionHistory.CoChange]?
            let swiftDependencies: SwiftDependencyGraph.Report?
            let omittedRepeatedSeeds: Int
            let forwardingCandidates: [SourceStructure.Forwarder]
            let sharedLogicCandidates: [SourceStructure.Repetition]

            init(_ revision: GitRevision, report: CodeAbstractness) {
                self.revision = Revision(revision, report: report)
                coverage = report.coverage
                analyzedFiles = report.coverage.analyzedFiles
                skippedSourceFiles = report.coverage.skippedSourceFiles
                historyCommits = report.historyCommits
                sampledHistoryCommits = report.sampledHistoryCommits
                coChangeHotspots = report.coChangeHotspots
                swiftDependencies = report.structure.swiftDependencies
                omittedRepeatedSeeds = report.structure.omittedRepeatedSeeds
                forwardingCandidates = report.structure.forwarders
                sharedLogicCandidates = report.structure.repetitions
            }
        }

        struct Revision: Encodable, Sendable {
            enum Kind: String, Encodable, Sendable {
                case workingTree, commit
            }

            let kind: Kind
            let baseCommit: String?
            let analyzedContentSHA256: String

            init(_ revision: GitRevision, report: CodeAbstractness) {
                switch revision {
                case .workingTree: kind = .workingTree
                case .commit: kind = .commit
                }
                baseCommit = report.baselineCommit
                analyzedContentSHA256 = report.analyzedContentSHA256
            }
        }
    }
}
