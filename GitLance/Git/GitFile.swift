import Foundation

nonisolated enum GitFile: Sendable {
    case workingTree(URL)
    case blob(String)
    case submodule(String)
}
