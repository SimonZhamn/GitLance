import AppKit
import SwiftUI

private let navigatorRowInset: CGFloat = 7

struct ProjectNavigator: NSViewRepresentable {
    struct Selection {
        let item: ProjectNavigatorItem
        let path: Data
    }

    let root: ProjectNavigatorItem
    @Binding var selection: Selection?
    var changes: GitCommitDiff.Changes? = nil
    var comparisonSelection: Binding<GitCommitDiff.Selection?>? = nil
    var lifetime: CodeLifetime.Paths? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(selection: $selection)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false

        let outline = ProjectNavigatorOutlineView()
        outline.style = .plain
        outline.selectionHighlightStyle = .regular
        outline.backgroundColor = .clear
        outline.headerView = nil
        outline.rowSizeStyle = .custom
        outline.rowHeight = 22
        outline.intercellSpacing = .zero
        outline.indentationPerLevel = 14
        outline.autoresizesOutlineColumn = false
        outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outline.autoresizingMask = [.width]
        outline.setAccessibilityLabel(String(localized: "Project Navigator"))

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ProjectItem"))
        column.minWidth = 0
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.dataSource = context.coordinator
        outline.delegate = context.coordinator

        scrollView.documentView = outline
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let outline = scrollView.documentView as? NSOutlineView else { return }
        context.coordinator.update(outline, root: root, selection: $selection,
                                   changes: changes, comparisonSelection: comparisonSelection, lifetime: lifetime)
    }

    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        private var root: ProjectNavigatorItem?
        private var originalRoot: ProjectNavigatorItem?
        private var changes: GitCommitDiff.Changes?
        private var selection: Binding<Selection?>
        private var comparisonSelection: Binding<GitCommitDiff.Selection?>?
        private var lifetime: CodeLifetime.Paths?
        private var isUpdating = false

        init(selection: Binding<Selection?>) {
            self.selection = selection
        }

        func update(_ outline: NSOutlineView, root: ProjectNavigatorItem, selection: Binding<Selection?>,
                    changes: GitCommitDiff.Changes?, comparisonSelection: Binding<GitCommitDiff.Selection?>?,
                    lifetime: CodeLifetime.Paths?) {
            self.selection = selection
            self.comparisonSelection = comparisonSelection
            isUpdating = true
            defer { isUpdating = false }

            let lifetimeChanged = self.lifetime != lifetime
            self.lifetime = lifetime
            if originalRoot !== root || self.changes != changes {
                originalRoot = root
                self.changes = changes
                if let changes, !changes.files.isEmpty {
                    self.root = ProjectNavigatorComparison(changes: changes).root(over: root)
                } else {
                    self.root = root
                }
                outline.reloadData()
                if let root = self.root { restoreExpansion(for: root, in: outline) }
            } else if lifetimeChanged {
                outline.enumerateAvailableRowViews { rowView, row in
                    updateHighlight(on: rowView, at: row, in: outline)
                }
            }

            updateSelection(in: outline)
        }

        private func updateSelection(in outline: NSOutlineView) {
            let selectedItem: ProjectNavigatorItem?
            if let comparisonSelection {
                selectedItem = comparisonSelection.wrappedValue.flatMap { root?.item(at: $0) }
            } else {
                selectedItem = selection.wrappedValue?.item
            }
            let selectedRow = selectedItem.map { outline.row(forItem: $0) } ?? -1
            guard selectedRow != outline.selectedRow else { return }
            if selectedRow >= 0 {
                outline.selectRowIndexes(IndexSet(integer: selectedRow), byExtendingSelection: false)
                outline.scrollRowToVisible(selectedRow)
            } else {
                outline.deselectAll(nil)
            }
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            children(of: item).count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            children(of: item)[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            (item as? ProjectNavigatorItem)?.isDirectory == true
        }

        func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
            ProjectNavigatorRowView()
        }

        func outlineView(_ outlineView: NSOutlineView, didAdd rowView: NSTableRowView, forRow row: Int) {
            updateHighlight(on: rowView, at: row, in: outlineView)
        }

        private func updateHighlight(on rowView: NSTableRowView, at row: Int, in outline: NSOutlineView) {
            guard let rowView = rowView as? ProjectNavigatorRowView,
                  let item = outline.item(atRow: row) as? ProjectNavigatorItem else { return }
            let intensity = lifetime?.intensity(at: path(for: item, in: outline), isDirectory: item.isDirectory)
            rowView.highlightColor = item.comparisonStatus?.backgroundColor ?? intensity.map(CodeLifetime.backgroundColor)
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let item = item as? ProjectNavigatorItem else { return nil }
            let identifier = ProjectNavigatorCellView.reuseIdentifier
            let cell = (outlineView.makeView(withIdentifier: identifier, owner: nil) as? ProjectNavigatorCellView)
                ?? ProjectNavigatorCellView()
            cell.configure(with: item)
            return cell
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !isUpdating, let outline = notification.object as? NSOutlineView else { return }
            let row = outline.selectedRow
            let selectedItem = row >= 0 ? outline.item(atRow: row) as? ProjectNavigatorItem : nil
            if let comparisonSelection {
                let itemSelection = selectedItem.map {
                    GitCommitDiff.Selection(path: path(for: $0, in: outline), isDirectory: $0.isDirectory)
                }
                if comparisonSelection.wrappedValue != itemSelection { comparisonSelection.wrappedValue = itemSelection }
            } else if selection.wrappedValue?.item !== selectedItem {
                selection.wrappedValue = selectedItem.map { Selection(item: $0, path: path(for: $0, in: outline)) }
            }
        }

        func outlineViewItemDidExpand(_ notification: Notification) {
            guard !isUpdating else { return }
            (notification.userInfo?["NSObject"] as? ProjectNavigatorItem)?.isExpandedInNavigator = true
            guard comparisonSelection != nil, let outline = notification.object as? NSOutlineView else { return }
            isUpdating = true
            updateSelection(in: outline)
            isUpdating = false
        }

        func outlineViewItemDidCollapse(_ notification: Notification) {
            if !isUpdating {
                (notification.userInfo?["NSObject"] as? ProjectNavigatorItem)?.isExpandedInNavigator = false
            }
        }

        private func restoreExpansion(for item: ProjectNavigatorItem, in outline: NSOutlineView) {
            guard item.isExpandedInNavigator ?? (item === root) else { return }
            outline.expandItem(item)
            for child in item.children ?? [] where child.isExpandedInNavigator == true {
                restoreExpansion(for: child, in: outline)
            }
        }

        private func children(of item: Any?) -> [ProjectNavigatorItem] {
            if let item = item as? ProjectNavigatorItem {
                return item.children ?? []
            }
            return root.map { [$0] } ?? []
        }

        private func path(for item: ProjectNavigatorItem, in outline: NSOutlineView) -> Data {
            var pathComponents: [Data] = []
            var child = item
            while let parent = outline.parent(forItem: child) as? ProjectNavigatorItem {
                pathComponents.append(child.pathComponent)
                child = parent
            }
            var path = Data()
            for component in pathComponents.reversed() {
                if !path.isEmpty { path.append(47) }
                path.append(component)
            }
            return path
        }
    }
}

private final class ProjectNavigatorOutlineView: NSOutlineView {
    private let disclosureInset: CGFloat = 4

    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        let frame = super.frameOfOutlineCell(atRow: row)
        guard !frame.isEmpty else { return frame }
        let inset = navigatorRowInset + disclosureInset
        let offset = userInterfaceLayoutDirection == .rightToLeft ? -inset : inset
        return frame.offsetBy(dx: offset, dy: 0)
    }
}

private final class ProjectNavigatorRowView: NSTableRowView {
    private static let selectionColor = NSColor(named: "AccentColor") ?? .controlAccentColor

    var highlightColor: NSColor? {
        didSet { needsDisplay = true }
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        isSelected ? .emphasized : super.interiorBackgroundStyle
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard let highlightColor else { return }
        highlightColor.setFill()
        dirtyRect.fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        let viewport = enclosingScrollView.map { convert($0.contentView.bounds, from: $0.contentView) } ?? bounds
        let left = max(bounds.minX, viewport.minX) + navigatorRowInset
        let right = min(bounds.maxX, viewport.maxX) - navigatorRowInset
        guard right > left else { return }
        let rect = NSRect(x: left, y: bounds.minY + 1, width: right - left, height: bounds.height - 2)
        Self.selectionColor.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
    }
}

private final class ProjectNavigatorCellView: NSTableCellView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("ProjectNavigatorCell")

    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private var iconColor = NSColor.labelColor

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateTint() }
    }

    init() {
        super.init(frame: .zero)
        identifier = Self.reuseIdentifier

        icon.imageScaling = .scaleProportionallyDown
        icon.setAccessibilityElement(false)
        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        imageView = icon
        textField = title

        icon.translatesAutoresizingMaskIntoConstraints = false
        title.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        addSubview(title)

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: navigatorRowInset + 4),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
            title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    func configure(with item: ProjectNavigatorItem) {
        title.stringValue = item.displayName
        toolTip = item.comparisonStatus.map { "\(item.name) · \($0.title)" } ?? item.name
        setAccessibilityValue(item.comparisonStatus?.title)
        icon.image = NSImage(systemSymbolName: item.symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        iconColor = item.iconColor
        updateTint()
    }

    private func updateTint() {
        let isSelected = backgroundStyle == .emphasized
        title.textColor = isSelected ? .white : .labelColor
        icon.contentTintColor = isSelected ? .white : iconColor
    }
}
