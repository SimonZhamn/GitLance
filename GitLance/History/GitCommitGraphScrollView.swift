import AppKit
import CoreGraphics
import QuartzCore
import SwiftUI

struct GitCommitGraphViewport: NSViewRepresentable {
    let graph: GitCommitGraph
    let selectedCommitID: String?
    @Binding var columnWidth: CGFloat
    let comparison: GitCommitComparison?
    let selectCommit: (String?) -> Void
    let changeComparison: (GitCommitComparison) -> Void

    func makeNSView(context: Context) -> GitCommitGraphScrollView {
        GitCommitGraphScrollView()
    }

    func updateNSView(_ scrollView: GitCommitGraphScrollView, context: Context) {
        scrollView.onSelectCommit = selectCommit
        scrollView.onChangeComparison = changeComparison
        scrollView.onZoom = { columnWidth = $0 }
        scrollView.show(graph, selectedCommitID: selectedCommitID, columnWidth: columnWidth,
                        comparison: comparison)
    }
}

final class GitCommitGraphScrollView: NSScrollView {
    static let defaultColumnWidth: CGFloat = 32
    static let columnWidths: ClosedRange<CGFloat> = 20...88

    static func fittingHeight(for graph: GitCommitGraph) -> CGFloat {
        let scrollerHeight = NSScroller.preferredScrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
            : 0
        return GitCommitGraphDocumentView.graphHeight(laneCount: graph.laneCount) + scrollerHeight
    }

    override class var isCompatibleWithResponsiveScrolling: Bool { false }

    var onSelectCommit: ((String?) -> Void)? {
        didSet { graphView.onSelectCommit = onSelectCommit }
    }
    var onChangeComparison: ((GitCommitComparison) -> Void)? {
        didSet { graphView.onChangeComparison = onChangeComparison }
    }
    var onZoom: ((CGFloat) -> Void)?

    private let graphView = GitCommitGraphDocumentView()
    private let canvas = GitCommitGraphCanvas()
    private let hoverLabel = GraphHoverLabel(frame: .zero)
    private var widthAtPinchStart = defaultColumnWidth
    private var hasShownGraph = false

    init() {
        super.init(frame: .zero)
        drawsBackground = false
        hasHorizontalScroller = true
        hasVerticalScroller = false
        autohidesScrollers = true
        documentView = graphView
        canvas.document = graphView
        canvas.wantsLayer = true
        addSubview(canvas, positioned: .above, relativeTo: contentView)
        hoverLabel.isHidden = true
        addSubview(hoverLabel, positioned: .above, relativeTo: canvas)
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipBoundsChanged(_:)),
                                               name: NSView.boundsDidChangeNotification, object: contentView)
        graphView.onRedraw = { [weak canvas] in canvas?.redraw() }
        graphView.onHover = { [weak self] text, point in
            guard let self else { return }
            guard let text, let point else {
                hoverLabel.isHidden = true
                return
            }
            hoverLabel.show(text, near: convert(point, from: graphView), in: contentView.frame, isFlipped: isFlipped)
        }
        setAccessibilityLabel(String(localized: "Git Commit Graph"))
        addGestureRecognizer(NSMagnificationGestureRecognizer(target: self, action: #selector(magnifyGraph(_:))))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    func show(_ graph: GitCommitGraph, selectedCommitID: String?, columnWidth: CGFloat,
              comparison: GitCommitComparison? = nil) {
        let oldWidth = graphView.columnWidth
        let oldViewport = contentView.bounds
        let oldDocumentWidth = graphView.frame.width
        let followsLatest = !hasShownGraph || (oldDocumentWidth > oldViewport.width && oldViewport.maxX >= oldDocumentWidth - 1)

        graphView.show(graph, selectedCommitID: selectedCommitID, columnWidth: columnWidth,
                       comparison: comparison)
        graphView.resize(toFitViewportHeight: contentView.bounds.height)
        hasShownGraph = true

        var viewport = contentView.bounds
        if followsLatest {
            viewport.origin.x = max(0, graphView.frame.width - viewport.width)
        } else if oldWidth != columnWidth {
            let padding = GitCommitGraphDocumentView.horizontalPadding
            viewport.origin.x = min(oldViewport.minX, padding) + max(0, oldViewport.minX - padding) * columnWidth / oldWidth
        }
        let origin = contentView.constrainBoundsRect(viewport).origin
        if origin != contentView.bounds.origin {
            contentView.scroll(to: origin)
            reflectScrolledClipView(contentView)
        }
        updateViewport()
    }

    override func tile() {
        super.tile()
        updateViewport()
    }

    @objc private func clipBoundsChanged(_ notification: Notification) { updateViewport() }

    private func updateViewport() {
        graphView.resize(toFitViewportHeight: contentView.bounds.height)
        if canvas.frame != contentView.frame { canvas.frame = contentView.frame }
        graphView.updateViewport()
        canvas.redraw()
    }

    @objc private func magnifyGraph(_ gesture: NSMagnificationGestureRecognizer) {
        if gesture.state == .began {
            widthAtPinchStart = graphView.columnWidth
        }
        let width = widthAtPinchStart * (1 + gesture.magnification)
        onZoom?(min(max(width, Self.columnWidths.lowerBound), Self.columnWidths.upperBound))
    }
}

final class GitCommitGraphCanvas: NSView {
    fileprivate weak var document: GitCommitGraphDocumentView?

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func redraw() {
        needsDisplay = true
        if RunLoop.current.currentMode == .eventTracking { displayIfNeeded() }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let document, let context = NSGraphicsContext.current?.cgContext else { return }
        let origin = convert(NSPoint.zero, to: document)
        context.saveGState()
        context.clear(dirtyRect)
        context.translateBy(x: -origin.x, y: -origin.y)
        document.drawGraph(in: dirtyRect.offsetBy(dx: origin.x, dy: origin.y), using: context)
        context.restoreGState()
    }
}

private final class GitCommitGraphDocumentView: NSView {
    static let horizontalPadding: CGFloat = 12
    private static let verticalPadding: CGFloat = 12
    private static let laneHeight: CGFloat = 22

    static func graphHeight(laneCount: Int) -> CGFloat {
        2 * verticalPadding + CGFloat(laneCount) * laneHeight
    }

    override var isFlipped: Bool { true }
    private(set) var columnWidth = GitCommitGraphScrollView.defaultColumnWidth
    var onSelectCommit: ((String?) -> Void)?
    var onChangeComparison: ((GitCommitComparison) -> Void)?
    var onHover: ((String?, NSPoint?) -> Void)?
    var onRedraw: (() -> Void)?

    private var graph: GitCommitGraph?
    private var graphHeight: CGFloat {
        Self.graphHeight(laneCount: graph?.laneCount ?? 0)
    }

    private var selectedCommitID: String?
    private var comparison: GitCommitComparison?
    private var comparisonColumns: (base: Int, target: Int)?
    private var comparisonDrag: ComparisonDrag?
    private var comparisonMotion: ComparisonCurveMotion?
    private var buttons: [Int: CommitButton] = [:]
    private var pointerLocation: NSPoint?
    private var hoveredNode: Int?
    private var pressedNode: Int?
    private var hoveredBranch: GitCommitGraph.Branch?
    private var hoverTrackingArea: NSTrackingArea?
    private var nodeScales: [Int: InteractionTransition] = [:]
    private var branchHighlights: [GitCommitGraph.Branch: InteractionTransition] = [:]
    private var animationDisplayLink: CADisplayLink?

    func show(_ graph: GitCommitGraph, selectedCommitID: String?, columnWidth: CGFloat, comparison: GitCommitComparison?) {
        updateComparison(comparison, in: graph)
        self.graph = graph
        self.selectedCommitID = selectedCommitID
        self.columnWidth = columnWidth

        if comparisonMotion != nil { scheduleRedraw() }
    }

    func resize(toFitViewportHeight viewportHeight: CGFloat) {
        guard let graph else { return }
        let size = NSSize(
            width: 2 * Self.horizontalPadding + CGFloat(graph.columns.count) * columnWidth,
            height: max(graphHeight, viewportHeight)
        )
        if frame.size != size {
            setFrameSize(size)
        }
    }

    private func updateComparison(_ comparison: GitCommitComparison?, in graph: GitCommitGraph) {
        let changed = self.comparison != comparison
        guard let comparison, let base = graph.index(of: comparison.base), let target = graph.index(of: comparison.target),
              base != target else {
            self.comparison = nil
            comparisonColumns = nil
            comparisonDrag = nil
            comparisonMotion = nil
            return
        }

        self.comparison = comparison
        comparisonColumns = (base, target)
        if changed { comparisonDrag = nil }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            comparisonMotion = nil
        } else if changed {
            comparisonMotion = ComparisonCurveMotion(continuing: comparisonMotion, at: CACurrentMediaTime())
        }
    }

    func drawGraph(in dirtyRect: NSRect, using context: CGContext) {
        guard let graph else { return }
        let time = CACurrentMediaTime()
        let scales = nodeScales.mapValues { $0.value(at: time) }
        let highlights = branchHighlights.mapValues { $0.value(at: time) }
        let drawnRect = dirtyRect.insetBy(dx: -12, dy: -12)
        let drag = comparisonDrag
        let base = drag?.endpoint == .base ? drag?.column : comparisonColumns?.base
        let target = drag?.endpoint == .target ? drag?.column : comparisonColumns?.target
        let selected = comparisonColumns == nil ? graph.index(of: GitRevision(commitID: selectedCommitID)) : nil
        let highlightedColumns = [selected, base, target].compactMap { $0 }
        let selectedPaths = Set(highlightedColumns.compactMap { graph.columns[$0].branchPath })
        var nodes = columnRange(in: drawnRect).compactMap { index -> GraphNode? in
            let column = graph.columns[index]
            let point = center(column: index, lane: column.lane)
            guard drawnRect.contains(point) else { return nil }
            return GraphNode(center: point, scale: scales[index] ?? 1,
                             isHighlighted: highlightedColumns.contains(index),
                             isWorkingTree: column.isWorkingTree)
        }
        if let drag, drag.column == nil, drawnRect.contains(drag.point) {
            nodes.append(GraphNode(center: drag.point, scale: 1, isHighlighted: true, isWorkingTree: false))
        }

        let selectedColor = NSColor(resource: .accent).cgColor
        context.saveGState()
        context.clip(to: dirtyRect)
        context.addRect(dirtyRect)
        for node in nodes { context.addEllipse(in: node.interiorRect) }
        context.clip(using: .evenOdd)
        drawBranches(in: drawnRect, scales: scales, highlights: highlights, selectedPaths: selectedPaths,
                     accentColor: selectedColor, using: context)
        let start = base.map { center(column: $0, lane: graph.columns[$0].lane) } ?? drag?.point
        let end = target.map { center(column: $0, lane: graph.columns[$0].lane) } ?? drag?.point
        if let start, let end {
            drawComparisonCurve(from: start, to: end, at: time, color: selectedColor, using: context)
        }
        context.restoreGState()

        let regularColor = NSColor.labelColor.cgColor
        for node in nodes {
            context.setStrokeColor(node.isHighlighted ? selectedColor : regularColor)
            context.setLineWidth(node.lineWidth)
            context.setLineDash(phase: 0, lengths: node.isWorkingTree ? [3 * node.scale, 2.5 * node.scale] : [])
            context.strokeEllipse(in: node.ringRect)
        }
    }

    private func drawComparisonCurve(from start: CGPoint, to end: CGPoint, at time: TimeInterval, color: CGColor,
                                     using context: CGContext) {
        let restingSag = min(abs(end.x - start.x) * 0.32, 15)
        let sag = restingSag * (comparisonMotion?.sag(at: time) ?? 1)
        let control = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2 + 2 * sag)

        context.setStrokeColor(color)
        context.setLineWidth(1.25)
        context.setLineDash(phase: 0, lengths: [])
        context.beginPath()
        context.move(to: start)
        context.addQuadCurve(to: end, control: control)
        context.strokePath()
    }

    private func drawBranches(in rect: NSRect, scales: [Int: CGFloat], highlights: [GitCommitGraph.Branch: CGFloat],
                              selectedPaths: Set<GitCommitGraph.BranchPath>, accentColor: CGColor, using context: CGContext) {
        guard let graph else { return }
        var paths: [BranchStroke: CGMutablePath] = [:]
        forEachEdge(in: rect, scales: scales) { edge, path in
            let stroke = BranchStroke(
                isMain: graph.mainBranch != nil && edge.branch == graph.mainBranch,
                isSelected: selectedPaths.contains(edge.branchPath),
                highlight: edge.branch.flatMap { highlights[$0] } ?? 0,
                isDashed: edge.isDashed
            )
            let combined = paths[stroke] ?? CGMutablePath()
            combined.addPath(path)
            paths[stroke] = combined
        }

        let mainY = center(column: 0, lane: graph.mainLane).y
        let distance = max(graph.mainLane, graph.laneCount - 1 - graph.mainLane)
        let paletteHeight = CGFloat(max(1, distance)) * Self.laneHeight
        let fullOpacityBand = 1.75 / (2 * paletteHeight)
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let branchColor = (isDark ? NSColor.white : NSColor.black).cgColor
        let fullOpacity = CGColor(gray: 0, alpha: 1)
        let minimumOpacity = CGColor(gray: 0, alpha: 0.30)
        guard let opacityGradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceGray(),
            colors: [minimumOpacity, fullOpacity, fullOpacity, minimumOpacity] as CFArray,
            locations: [0, 0.5 - fullOpacityBand, 0.5 + fullOpacityBand, 1]
        ) else { return }
        let outline = CGColor(gray: 0, alpha: 0.32)

        for (style, path) in paths.sorted(by: { $0.key < $1.key }) {
            let line = style.isDashed ? path.copy(dashingWithPhase: 0, lengths: [3, 3]) : path
            let color = style.isSelected ? accentColor : branchColor
            let usesOpacityGradient = !style.isMain && !style.isSelected
            let usesTransparencyLayer = usesOpacityGradient || style.highlight > 0
            context.saveGState()
            if style.highlight > 0 {
                context.setShadow(offset: .zero, blur: 5, color: color.copy(alpha: style.highlight))
            }
            if usesTransparencyLayer { context.beginTransparencyLayer(auxiliaryInfo: nil) }

            context.setStrokeColor(outline)
            context.setLineCap(.round)
            context.setLineWidth(style.width + 1.5)
            context.addPath(line)
            context.strokePath()

            context.setStrokeColor(color)
            context.setLineWidth(style.width)
            context.addPath(line)
            context.strokePath()

            if usesOpacityGradient {
                context.setBlendMode(.destinationIn)
                context.drawLinearGradient(
                    opacityGradient, start: CGPoint(x: 0, y: mainY - paletteHeight),
                    end: CGPoint(x: 0, y: mainY + paletteHeight),
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            }
            if usesTransparencyLayer { context.endTransparencyLayer() }
            context.restoreGState()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        pointerLocation = event.locationInWindow
        updateHover()
    }

    override func mouseExited(with event: NSEvent) {
        pointerLocation = nil
        updateHover()
    }

    private func updateHover() {
        let viewport = visibleRect
        let point = pointerLocation.map { convert($0, from: nil) }.flatMap {
            comparisonDrag == nil && window?.isKeyWindow == true && viewport.contains($0) ? $0 : nil
        }
        let targetNode = point.flatMap { node(at: $0) }
        if hoveredNode != targetNode {
            let previous = hoveredNode
            hoveredNode = targetNode
            if let previous { updateNodeScale(at: previous) }
            if let targetNode { updateNodeScale(at: targetNode) }
        }
        let targetBranch = targetNode == nil ? point.flatMap { branch(at: $0) } : nil
        let nodeSubject = targetNode.flatMap { index -> String? in
            guard let graph, graph.columns.indices.contains(index) else { return nil }
            let column = graph.columns[index]
            return column.subject.isEmpty ? column.revision.title : column.subject
        }
        onHover?(nodeSubject ?? targetBranch?.name, point)
        guard hoveredBranch != targetBranch else { return }
        let time = CACurrentMediaTime()
        let previous = hoveredBranch
        hoveredBranch = targetBranch
        let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let previous {
            branchHighlights[previous] = branchHighlights[previous]?.changing(to: 0, at: time, animated: animated)
        }
        if let targetBranch {
            let highlight = branchHighlights[targetBranch] ?? InteractionTransition(0)
            branchHighlights[targetBranch] = highlight.changing(to: 1, at: time, animated: animated)
        }
        scheduleRedraw()
    }

    private func node(at point: NSPoint) -> Int? {
        let index = Int(floor((point.x - Self.horizontalPadding) / columnWidth))
        guard let button = buttons[index], button.containsNode(at: button.convert(point, from: self)) else { return nil }
        return index
    }

    private func trackComparison(at index: Int, with mouseDown: NSEvent) -> Bool {
        guard let comparison, let columns = comparisonColumns, let window else { return false }
        let endpoint: GitCommitComparison.Endpoint
        if index == columns.base {
            endpoint = .base
        } else if index == columns.target {
            endpoint = .target
        } else {
            return false
        }

        let stationaryRevision = comparison[endpoint == .base ? .target : .base]
        let origin = mouseDown.locationInWindow
        var dragEvent: NSEvent?
        var destination: GitRevision?
        window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: 0.04, mode: .eventTracking) { event, stop in
            guard self.window === window, window.isVisible, self.comparison == comparison else {
                stop.pointee = true
                return
            }
            if let event {
                if event.type == .leftMouseUp {
                    if dragEvent != nil {
                        let point = convert(event.locationInWindow, from: nil)
                        if let column = dropColumn(at: point, excluding: stationaryRevision) {
                            destination = graph?.columns[column].revision
                        }
                    }
                    stop.pointee = true
                    return
                }
                if dragEvent == nil {
                    let point = event.locationInWindow
                    guard hypot(point.x - origin.x, point.y - origin.y) >= 3 else { return }
                    NSCursor.closedHand.push()
                    comparisonDrag = ComparisonDrag(endpoint: endpoint, point: convert(point, from: nil), column: nil)
                    onHover?(nil, nil)
                }
                dragEvent = event
                pointerLocation = event.locationInWindow
            }
            guard let dragEvent else { return }
            let scrolled = autoscroll(with: dragEvent)
            if event != nil || scrolled {
                let point = convert(dragEvent.locationInWindow, from: nil)
                comparisonDrag = ComparisonDrag(endpoint: endpoint, point: point, column: dropColumn(at: point, excluding: stationaryRevision))
                onRedraw?()
            }
        }

        if dragEvent != nil { NSCursor.pop() }
        comparisonDrag = nil
        pointerLocation = window.mouseLocationOutsideOfEventStream
        updateHover()
        if let destination, destination != comparison[endpoint],
           let updated = graph?.comparison(between: stationaryRevision, and: destination) {
            onChangeComparison?(updated)
        }
        onRedraw?()
        return true
    }

    private func dropColumn(at point: NSPoint, excluding stationaryRevision: GitRevision) -> Int? {
        guard visibleRect.contains(point), let graph, let index = node(at: point),
              graph.columns[index].revision != stationaryRevision else { return nil }
        return index
    }

    private func trackPress(at index: Int, isPressed: Bool, locationInWindow: NSPoint) {
        pointerLocation = locationInWindow
        pressedNode = isPressed ? index : nil
        updateHover()
        updateNodeScale(at: index)
    }

    private func updateNodeScale(at index: Int) {
        let target = HoverPressScale.value(isHovered: hoveredNode == index, isPressed: pressedNode == index)
        let scale = nodeScales[index] ?? InteractionTransition(1)
        guard scale.target != target else { return }
        nodeScales[index] = scale.changing(to: target, at: CACurrentMediaTime(),
                                         animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        scheduleRedraw()
    }

    private func scheduleRedraw() {
        redrawFrame()
        guard animationDisplayLink == nil, window != nil, isAnimating(at: CACurrentMediaTime()) else { return }
        let link = displayLink(target: self, selector: #selector(animationTick(_:)))
        link.add(to: .main, forMode: .common)
        animationDisplayLink = link
    }

    @objc private func animationTick(_ link: CADisplayLink) { redrawFrame() }

    private func redrawFrame() {
        let time = CACurrentMediaTime()
        nodeScales = nodeScales.filter { $0.value.target != 1 || $0.value.isAnimating(at: time) }
        branchHighlights = branchHighlights.filter { $0.value.target != 0 || $0.value.isAnimating(at: time) }
        if let motion = comparisonMotion, !motion.isAnimating(at: time) { comparisonMotion = nil }
        onRedraw?()
        if !isAnimating(at: time) { stopAnimation() }
    }

    private func isAnimating(at time: TimeInterval) -> Bool {
        nodeScales.values.contains { $0.isAnimating(at: time) }
            || branchHighlights.values.contains { $0.isAnimating(at: time) }
            || comparisonMotion?.isAnimating(at: time) == true
    }

    private func stopAnimation() {
        animationDisplayLink?.invalidate()
        animationDisplayLink = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopAnimation()
        } else if comparisonMotion != nil {
            scheduleRedraw()
        }
    }

    private func branch(at point: NSPoint) -> GitCommitGraph.Branch? {
        let hitArea = NSRect(x: point.x - 6, y: point.y - 6, width: 12, height: 12)
        var candidates: [(GitCommitGraph.Branch, CGPath)] = []
        let time = CACurrentMediaTime()
        forEachEdge(in: hitArea, scales: nodeScales.mapValues { $0.value(at: time) }) { edge, path in
            if let branch = edge.branch { candidates.append((branch, path)) }
        }
        for width: CGFloat in [3, 7, 12] {
            if let hit = candidates.first(where: { _, path in
                path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1).contains(point)
            }) {
                return hit.0
            }
        }
        return nil
    }

    private func forEachEdge(in rect: NSRect, scales: [Int: CGFloat], _ visit: (GitCommitGraph.Edge, CGPath) -> Void) {
        guard let graph else { return }
        for index in columnRange(in: rect.insetBy(dx: -columnWidth, dy: 0)) where index > 0 {
            let child = graph.columns[index]
            let parent = graph.columns[index - 1]
            for edge in child.outgoingEdges {
                var start = center(column: index - 1, lane: edge.parentLane)
                var end = center(column: index, lane: edge.childLane)
                if parent.lane == edge.parentLane { start.x += GraphNode.radius * (scales[index - 1] ?? 1) }
                if child.lane == edge.childLane { end.x -= GraphNode.radius * (scales[index] ?? 1) }
                guard start.x <= rect.maxX, end.x >= rect.minX,
                      min(start.y, end.y) <= rect.maxY, max(start.y, end.y) >= rect.minY else { continue }
                visit(edge, Self.edgePath(from: start, to: end))
            }
        }
    }

    private static func edgePath(from start: CGPoint, to end: CGPoint) -> CGPath {
        let path = CGMutablePath()
        path.move(to: start)
        if start.y == end.y {
            path.addLine(to: end)
            return path
        }

        func point(_ horizontal: CGFloat, _ vertical: CGFloat) -> CGPoint {
            CGPoint(x: start.x + (end.x - start.x) * horizontal, y: start.y + (end.y - start.y) * vertical)
        }

        // Three cubic segments match position, slope and curvature at each join.
        path.addCurve(to: point(1.0 / 3, 1.0 / 6), control1: point(1.0 / 9, 0), control2: point(2.0 / 9, 0))
        path.addCurve(to: point(2.0 / 3, 5.0 / 6), control1: point(4.0 / 9, 1.0 / 3), control2: point(5.0 / 9, 2.0 / 3))
        path.addCurve(to: end, control1: point(7.0 / 9, 1), control2: point(8.0 / 9, 1))
        return path
    }

    func updateViewport() {
        guard let graph else { return }
        let range = columnRange(in: visibleRect)
        for index in buttons.keys where !range.contains(index) {
            buttons.removeValue(forKey: index)?.removeFromSuperview()
        }
        for index in range {
            let column = graph.columns[index]
            let button = buttons[index] ?? addButton(for: index)
            let point = center(column: index, lane: column.lane)
            button.frame = NSRect(
                x: point.x - columnWidth / 2, y: point.y - Self.laneHeight / 2,
                width: columnWidth, height: Self.laneHeight
            )
            let title: String
            if let id = column.id {
                let hash = String(id.prefix(8))
                title = column.subject.isEmpty ? hash : "\(column.subject) (\(hash))"
            } else {
                title = String(localized: "Working Tree")
            }
            button.nodeTitle = title
            button.comparisonEndpoint = if index == comparisonColumns?.base {
                .base
            } else if index == comparisonColumns?.target {
                .target
            } else {
                nil
            }
            button.isCommitSelected = comparisonColumns == nil ? selectedCommitID == column.id : button.comparisonEndpoint != nil
        }
        updateHover()
    }

    private func addButton(for index: Int) -> CommitButton {
        let button = CommitButton(frame: .zero)
        button.tag = index
        button.target = self
        button.action = #selector(selectCommit(_:))
        button.onTrackComparison = { [weak self] event in
            self?.trackComparison(at: index, with: event) ?? false
        }
        button.onPress = { [weak self] isPressed, location in
            self?.trackPress(at: index, isPressed: isPressed, locationInWindow: location)
        }
        addSubview(button)
        buttons[index] = button
        return button
    }

    @objc private func selectCommit(_ button: NSButton) {
        guard let graph, graph.columns.indices.contains(button.tag), (button as? CommitButton)?.comparisonEndpoint == nil else { return }
        onSelectCommit?(graph.columns[button.tag].id)
    }

    private func center(column: Int, lane: Int) -> NSPoint {
        NSPoint(
            x: Self.horizontalPadding + (CGFloat(column) + 0.5) * columnWidth,
            y: (bounds.height - graphHeight) / 2 + Self.verticalPadding + (CGFloat(lane) + 0.5) * Self.laneHeight
        )
    }

    private func columnRange(in rect: NSRect) -> Range<Int> {
        let count = graph?.columns.count ?? 0
        let first = Int(floor((rect.minX - Self.horizontalPadding) / columnWidth))
        let end = Int(ceil((rect.maxX - Self.horizontalPadding) / columnWidth))
        return min(max(0, first), count)..<min(max(0, end), count)
    }
}

private struct ComparisonDrag {
    let endpoint: GitCommitComparison.Endpoint
    let point: NSPoint
    let column: Int?
}

private struct GraphNode {
    static let radius: CGFloat = 7
    let center: CGPoint
    let scale: CGFloat
    let isHighlighted: Bool
    let isWorkingTree: Bool

    var lineWidth: CGFloat { (isHighlighted ? 2.5 : 1.75) * scale }
    var ringRect: CGRect {
        let radius = Self.radius * scale
        return CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)
    }
    var interiorRect: CGRect { ringRect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2) }
}

private struct ComparisonCurveMotion {
    private static let spring = Spring(response: 0.5, dampingRatio: 0.44)
    private let startTime: TimeInterval
    private let endTime: TimeInterval
    private let initialSag: CGFloat
    private let initialVelocity: CGFloat

    init(continuing previous: Self?, at time: TimeInterval) {
        startTime = time
        initialSag = previous?.sag(at: time) ?? 0
        initialVelocity = min(max((previous?.velocity(at: time) ?? 0) + 15, 8), 22)
        endTime = time + Self.spring.settlingDuration(fromValue: initialSag, toValue: 1,
                                                      initialVelocity: initialVelocity, epsilon: 0.01)
    }

    func isAnimating(at time: TimeInterval) -> Bool { time < endTime }

    func sag(at time: TimeInterval) -> CGFloat {
        guard isAnimating(at: time) else { return 1 }
        return Self.spring.value(fromValue: initialSag, toValue: 1, initialVelocity: initialVelocity, time: time - startTime)
    }

    private func velocity(at time: TimeInterval) -> CGFloat {
        guard isAnimating(at: time) else { return 0 }
        return Self.spring.velocity(fromValue: initialSag, toValue: 1, initialVelocity: initialVelocity, time: time - startTime)
    }
}

enum HoverPressScale {
    static var animation: Animation { InteractionTransition.animation }

    static func value(isHovered: Bool, isPressed: Bool) -> CGFloat {
        if isPressed { return 0.82 }
        return isHovered ? 1.2 : 1
    }
}

private struct InteractionTransition {
    private static let duration: TimeInterval = 0.16
    private static let curve = UnitCurve.bezier(startControlPoint: .init(x: 1.0 / 3, y: 0),
                                                endControlPoint: .init(x: 2.0 / 3, y: 1))
    static var animation: Animation { .timingCurve(curve, duration: duration) }

    private let start: CGFloat
    private let startTime: TimeInterval
    let target: CGFloat

    init(_ target: CGFloat, from start: CGFloat? = nil, at startTime: TimeInterval = 0) {
        self.start = start ?? target
        self.startTime = startTime
        self.target = target
    }

    func changing(to target: CGFloat, at time: TimeInterval, animated: Bool) -> Self {
        Self(target, from: animated ? value(at: time) : nil, at: time)
    }

    func isAnimating(at time: TimeInterval) -> Bool {
        start != target && time < startTime + Self.duration
    }

    func value(at time: TimeInterval) -> CGFloat {
        guard isAnimating(at: time) else { return target }
        let progress = max(0, (time - startTime) / Self.duration)
        return start + (target - start) * CGFloat(Self.curve.value(at: progress))
    }
}

private struct BranchStroke: Hashable, Comparable {
    let isMain: Bool
    let isSelected: Bool
    let highlight: CGFloat
    let isDashed: Bool

    var width: CGFloat { (isMain ? 2.25 : 1.25) + highlight }
    private var drawOrder: Int { (isMain ? 2 : 0) + (isDashed ? 1 : 0) }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.isSelected != rhs.isSelected { return rhs.isSelected }
        return lhs.highlight == rhs.highlight ? lhs.drawOrder < rhs.drawOrder : lhs.highlight < rhs.highlight
    }
}

private final class GraphHoverLabel: NSBox {
    private let label = NSTextField(wrappingLabelWithString: "")
    private var availableSize = NSSize.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        boxType = .custom
        fillColor = FloatingLabelStyle.background
        borderColor = FloatingLabelStyle.border
        borderWidth = FloatingLabelStyle.borderWidth
        cornerRadius = 9
        contentViewMargins = NSSize(width: 10, height: 5)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        label.textColor = .labelColor
        label.alignment = .center
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        if let contentView {
            label.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                label.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
            ])
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ text: String, near pointer: NSPoint, in viewport: NSRect, isFlipped: Bool) {
        if label.stringValue != text || availableSize != viewport.size {
            label.stringValue = text
            availableSize = viewport.size
            let naturalWidth = ceil(label.attributedStringValue.size().width) + 8
            let maximumWidth = max(1, viewport.width - 2 * (contentViewMargins.width + borderWidth))
            let preferredWidth = min(naturalWidth, maximumWidth, 420)
            resize(forTextWidth: preferredWidth)
            let widerWidth = min(naturalWidth, maximumWidth)
            if frame.height > viewport.height, widerWidth > preferredWidth {
                resize(forTextWidth: widerWidth)
            }
        }
        let width = frame.width
        let height = frame.height
        let x = pointer.x + 12 + width <= viewport.maxX ? pointer.x + 12 : pointer.x - 12 - width
        let below = isFlipped ? pointer.y + 16 : pointer.y - 16 - height
        let above = isFlipped ? pointer.y - 8 - height : pointer.y + 8
        let y = below >= viewport.minY && below + height <= viewport.maxY ? below : above
        setFrameOrigin(NSPoint(x: max(viewport.minX, min(x, viewport.maxX - width)),
                               y: max(viewport.minY, min(y, viewport.maxY - height))))
        isHidden = false
    }

    private func resize(forTextWidth width: CGFloat) {
        label.preferredMaxLayoutWidth = width
        let height = ceil(label.intrinsicContentSize.height)
        setFrameSize(NSSize(width: width + 2 * (contentViewMargins.width + borderWidth),
                           height: height + 2 * (contentViewMargins.height + borderWidth)))
    }
}

private final class CommitButton: NSButton {
    var onPress: ((Bool, NSPoint) -> Void)?
    var onTrackComparison: ((NSEvent) -> Bool)?

    var comparisonEndpoint: GitCommitComparison.Endpoint? {
        didSet {
            guard oldValue != comparisonEndpoint else { return }
            window?.invalidateCursorRects(for: self)
            let help: String? = switch comparisonEndpoint {
            case .base: String(localized: "Drag to move the comparison base.")
            case .target: String(localized: "Drag to move the comparison target.")
            case nil: nil
            }
            setAccessibilityHelp(help)
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        title = ""
        isBordered = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var nodeTitle = "" {
        didSet {
            if nodeTitle != oldValue { setAccessibilityLabel(nodeTitle) }
        }
    }

    var isCommitSelected = false {
        didSet {
            guard isCommitSelected != oldValue else { return }
            setAccessibilitySelected(isCommitSelected)
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if comparisonEndpoint != nil { addCursorRect(nodeRect, cursor: .openHand) }
    }

    private var nodeRect: NSRect {
        let radius = GraphNode.radius
        return NSRect(
            x: bounds.midX - radius, y: bounds.midY - radius, width: 2 * radius, height: 2 * radius
        )
    }

    func containsNode(at point: NSPoint) -> Bool {
        let offsetX = point.x - bounds.midX
        let offsetY = point.y - bounds.midY
        let hitRadius = GraphNode.radius * 1.2
        return offsetX * offsetX + offsetY * offsetY <= hitRadius * hitRadius
    }

    override func mouseDown(with event: NSEvent) {
        let pressOnNode = containsNode(at: convert(event.locationInWindow, from: nil))
        if pressOnNode, comparisonEndpoint != nil, onTrackComparison?(event) == true { return }
        if pressOnNode { onPress?(true, event.locationInWindow) }
        super.mouseDown(with: event)
        if pressOnNode {
            onPress?(false, window?.mouseLocationOutsideOfEventStream ?? event.locationInWindow)
        }
    }

    override func draw(_ dirtyRect: NSRect) {}
}
