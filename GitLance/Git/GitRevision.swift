import Foundation

nonisolated enum GitRevision: Hashable, Sendable {
    case commit(String)
    case workingTree

    init(commitID: String?) {
        self = commitID.map(Self.commit) ?? .workingTree
    }

    var title: String {
        switch self {
        case .commit(let id): String(id.prefix(8))
        case .workingTree: String(localized: "Working Tree")
        }
    }
}
