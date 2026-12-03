import Foundation

nonisolated struct GitTreeEntry: Sendable {
    enum Kind: String, Sendable {
        case tree, blob
        case gitlink = "commit"
    }

    let path: Data
    let kind: Kind
    let objectID: String
    private let mode: Data

    init?(_ record: Data) {
        guard let tab = record.firstIndex(of: 9) else { return nil }
        let fields = record[..<tab].split(separator: 32)
        guard fields.count == 3, let kind = Kind(rawValue: String(decoding: fields[1], as: UTF8.self)) else { return nil }
        self.kind = kind
        mode = fields[0]
        objectID = String(decoding: fields[2], as: UTF8.self)
        path = record[record.index(after: tab)...]
    }

    var isRegularFile: Bool { kind == .blob && mode.starts(with: "100".utf8) }

    var file: GitFile? {
        switch kind {
        case .tree: nil
        case .blob: .blob(objectID)
        case .gitlink: .submodule(objectID)
        }
    }
}
