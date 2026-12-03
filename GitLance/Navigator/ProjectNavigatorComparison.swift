import Foundation

struct ProjectNavigatorComparison {
    private struct Entry: Hashable {
        let name: Data
        let isDirectory: Bool
    }

    private let changes: GitCommitDiff.Changes
    private let entriesByParent: [Data: Set<Entry>]

    init(changes: GitCommitDiff.Changes) {
        self.changes = changes

        var entriesByParent: [Data: Set<Entry>] = [:]
        for file in changes.files.values {
            var path = file.path
            var isDirectory = false
            while !path.isEmpty {
                let slash = path.lastIndex(of: 47)
                let parent = slash.map { Data(path[..<$0]) } ?? Data()
                let name = slash.map { Data(path[path.index(after: $0)...]) } ?? path
                let entry = Entry(name: name, isDirectory: isDirectory)
                guard entriesByParent[parent, default: []].insert(entry).inserted else { break }
                path = parent
                isDirectory = true
            }
        }
        self.entriesByParent = entriesByParent
    }

    func root(over original: ProjectNavigatorItem) -> ProjectNavigatorItem {
        ProjectNavigatorItem(pathComponent: original.pathComponent, original: original,
                             status: changes.directories[Data()]?.status) {
            children(of: original, at: Data())
        }
    }

    private func children(of original: ProjectNavigatorItem?, at directory: Data) -> [ProjectNavigatorItem] {
        var entries = entriesByParent[directory, default: []]
        var items = (original?.children ?? []).map { child in
            let entry = Entry(name: child.pathComponent, isDirectory: child.isDirectory)
            guard entries.remove(entry) != nil else { return child }
            return makeItem(entry, in: directory, original: child)
        }
        items.append(contentsOf: entries.map { makeItem($0, in: directory, original: nil) })
        return items.sorted { $0.precedes($1) }
    }

    private func makeItem(_ entry: Entry, in directory: Data, original: ProjectNavigatorItem?) -> ProjectNavigatorItem {
        var path = directory
        if !path.isEmpty { path.append(47) }
        path.append(entry.name)
        if entry.isDirectory {
            let directoryPath = path
            return ProjectNavigatorItem(pathComponent: entry.name, original: original,
                                        status: changes.directories[directoryPath]?.status) {
                children(of: original, at: directoryPath)
            }
        }
        return ProjectNavigatorItem(pathComponent: entry.name, original: original, status: changes.files[path]?.status)
    }
}
