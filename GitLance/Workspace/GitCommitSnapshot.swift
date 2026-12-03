import Foundation

nonisolated struct GitCommitSnapshot: Sendable {
    private struct Entry: Sendable {
        let name: Data
        let kind: Kind
    }

    private enum Kind: Sendable {
        case directory(Data)
        case file(GitFile)
    }

    private let entriesByDirectory: [Data: [Entry]]

    @concurrent static func load(commitID: String, in repository: GitRepository) async throws -> Self {
        let bytes = try await repository.read(["ls-tree", "-r", "-t", "-z", "--full-tree", commitID, "--"])
        var entriesByDirectory: [Data: [Entry]] = [:]
        for record in bytes.split(separator: 0) {
            guard let treeEntry = GitTreeEntry(record) else { continue }
            let path = treeEntry.path
            let directory: Data
            let basename: Data
            if let slash = path.lastIndex(of: 47) {
                directory = path[..<slash]
                basename = path[path.index(after: slash)...]
            } else {
                directory = Data()
                basename = path
            }
            let kind = treeEntry.file.map(Kind.file) ?? .directory(path)
            let entry = Entry(name: basename, kind: kind)
            entriesByDirectory[directory, default: []].append(entry)
        }
        return Self(entriesByDirectory: entriesByDirectory)
    }

    @MainActor func navigatorRoot(named name: String) -> ProjectNavigatorItem {
        ProjectNavigatorItem(directory: name) {
            items(in: Data())
        }
    }

    @MainActor private func items(in directory: Data) -> [ProjectNavigatorItem] {
        entriesByDirectory[directory, default: []].map { entry in
            let name = String(decoding: entry.name, as: UTF8.self)
            switch entry.kind {
            case .directory(let path):
                return ProjectNavigatorItem(directory: name, pathComponent: entry.name) { items(in: path) }
            case .file(let file):
                return ProjectNavigatorItem(name, file: file, pathComponent: entry.name)
            }
        }.sorted { $0.precedes($1) }
    }
}
