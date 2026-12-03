import AppKit

final class ProjectNavigatorItem: NSObject {
    let name: String
    let pathComponent: Data
    let isDirectory: Bool
    let file: GitFile?
    let comparisonStatus: GitCommitDiff.Status?
    private let original: ProjectNavigatorItem?
    private var expansion: Bool?
    private let loadChildren: (() -> [ProjectNavigatorItem])?

    private(set) lazy var children: [ProjectNavigatorItem]? = loadChildren?()

    var isExpandedInNavigator: Bool? {
        get { original?.isExpandedInNavigator ?? expansion }
        set {
            if let original {
                original.isExpandedInNavigator = newValue
            } else {
                expansion = newValue
            }
        }
    }

    init(_ name: String, _ children: [ProjectNavigatorItem]? = nil, file: GitFile? = nil, pathComponent: Data? = nil) {
        self.name = name
        self.pathComponent = pathComponent ?? Data(name.utf8)
        isDirectory = children != nil
        self.file = file
        comparisonStatus = nil
        original = nil
        loadChildren = nil
        super.init()
        self.children = children
    }

    init(directory name: String, pathComponent: Data? = nil, loadChildren: @escaping () -> [ProjectNavigatorItem]) {
        self.name = name
        self.pathComponent = pathComponent ?? Data(name.utf8)
        isDirectory = true
        file = nil
        comparisonStatus = nil
        original = nil
        self.loadChildren = loadChildren
    }

    init(pathComponent: Data, original: ProjectNavigatorItem?, status: GitCommitDiff.Status?,
         loadChildren: (() -> [ProjectNavigatorItem])? = nil) {
        name = original?.name ?? String(decoding: pathComponent, as: UTF8.self)
        self.pathComponent = pathComponent
        isDirectory = loadChildren != nil
        file = original?.file
        comparisonStatus = status
        self.original = original
        self.loadChildren = loadChildren
    }

    func item(at selection: GitCommitDiff.Selection) -> ProjectNavigatorItem? {
        let components = selection.path.split(separator: 47)
        guard let name = components.last else { return selection.isDirectory ? self : nil }
        var parent: ProjectNavigatorItem? = self
        for directory in components.dropLast() {
            parent = parent?.children?.first { $0.isDirectory && $0.pathComponent == directory }
        }
        return parent?.children?.first { $0.pathComponent == name && $0.isDirectory == selection.isDirectory }
    }

    func precedes(_ other: ProjectNavigatorItem) -> Bool {
        if isDirectory != other.isDirectory { return isDirectory }
        return name.localizedStandardCompare(other.name) == .orderedAscending
    }

    var displayName: String {
        switch kind {
        case .swift: String(name.dropLast(".swift".count))
        default: name
        }
    }

    var symbolName: String {
        switch kind {
        case .folder: "folder.fill"
        case .swift: "swift"
        case .assetCatalog: "square.stack"
        case .file: "doc.text"
        }
    }

    var iconColor: NSColor {
        switch kind {
        case .folder: .systemTeal
        case .swift: .systemOrange
        case .assetCatalog: .systemIndigo
        case .file: .secondaryLabelColor
        }
    }

    private var kind: Kind {
        if name.hasSuffix(".xcassets") { return .assetCatalog }
        if isDirectory { return .folder }
        if name.hasSuffix(".swift") { return .swift }
        return .file
    }

    private enum Kind {
        case folder, swift, assetCatalog, file
    }
}
