import AppKit
import Testing
@testable import GitLance

@MainActor
struct GitCommitGraphScrollViewTests {
    @Test func workingTreeConnectsToTheCheckedOutCommit() throws {
        let graph = GitCommitGraph(commits: [
            .init(id: "tip", parentIDs: ["checked-out"], subject: "Newer commit"),
            .init(id: "checked-out", parentIDs: [], subject: "Checked-out commit"),
        ], headID: "checked-out")

        #expect(graph.columns.map(\.id) == ["checked-out", nil, "tip"])
        let workingTree = graph.columns[1]
        let head = graph.columns[0]
        let link = try #require(workingTree.outgoingEdges.first { $0.isDashed })
        #expect(link.childLane == workingTree.lane)
        #expect(link.parentLane == head.lane)
        #expect(workingTree.outgoingEdges.contains { !$0.isDashed && $0.parentLane == head.lane })

        let unborn = GitCommitGraph(commits: [], headID: nil)
        #expect(unborn.columns.count == 1)
        #expect(unborn.columns.first?.isWorkingTree == true)
        #expect(unborn.columns.first?.outgoingEdges.isEmpty == true)
    }

    @Test func oneMainBranchKeepsItsLaneAndSideEdgesKeepTheirNames() throws {
        let main = GitCommitGraph.Branch(reference: "refs/heads/main", commitID: "merge")
        let master = GitCommitGraph.Branch(reference: "refs/heads/master", commitID: "master-tip")
        let feature = GitCommitGraph.Branch(reference: "refs/heads/feature/work", commitID: "feature-tip")
        let graph = GitCommitGraph(commits: [
            .init(id: "master-tip", parentIDs: ["base"], subject: "Master"),
            .init(id: "merge", parentIDs: ["base", "feature-tip"], subject: "Merge"),
            .init(id: "feature-tip", parentIDs: ["root"], subject: "Feature"),
            .init(id: "base", parentIDs: ["root"], subject: "Base"),
            .init(id: "root", parentIDs: [], subject: "Root"),
        ], headID: main.commitID, branches: [master, feature, main], headReference: main.reference)

        #expect(graph.mainBranch == main)
        let edges = graph.columns.flatMap(\.outgoingEdges)
        let mainEdges = edges.filter { $0.branch == main }
        #expect(!mainEdges.isEmpty)
        #expect(mainEdges.allSatisfy { $0.childLane == graph.mainLane && $0.parentLane == graph.mainLane })
        #expect(edges.contains { $0.branch == master && $0.childLane > graph.mainLane })
        let merge = try #require(graph.columns.first { $0.id == main.commitID })
        let featureLink = try #require(merge.outgoingEdges.first { $0.branch == feature })
        #expect(featureLink.branch?.name == "feature/work")
        #expect(featureLink.childLane == graph.mainLane)
        #expect(featureLink.parentLane < graph.mainLane)
    }

    @Test(arguments: [NSScroller.Style.legacy, .overlay])
    func scrollBarReachesBothEndsAfterRepeatedZoom(style: NSScroller.Style) throws {
        let graph = makeGraph()
        let scrollView = makeScrollView(width: 350, height: 260)
        scrollView.scrollerStyle = style
        let knob = KnobScroller(frame: .zero)
        scrollView.horizontalScroller = knob

        for width: CGFloat in [32, 88, 20, 41.25, 87.5, 20, 32] {
            scrollView.show(graph, selectedCommitID: nil, columnWidth: width)
            let document = try #require(scrollView.documentView)
            #expect(document.frame.width == 24 + width * CGFloat(graph.columns.count))
            let maxOffset = document.frame.width - scrollView.contentView.bounds.width

            try dragKnob(knob, to: 1)
            #expect(abs(scrollView.documentVisibleRect.maxX - document.frame.maxX) <= 1)
            #expect(buttons(in: document).last?.tag == graph.columns.indices.last)

            try dragKnob(knob, to: 0.5)
            #expect(abs(scrollView.documentVisibleRect.minX - maxOffset / 2) <= 1)

            try dragKnob(knob, to: 0)
            #expect(abs(scrollView.documentVisibleRect.minX) <= 0.5)
            #expect(buttons(in: document).first?.tag == 0)

            try dragKnob(knob, to: 1)
        }
    }

    @Test func pinchUsesOneStartingWidthAndRespectsBothZoomLimits() throws {
        let graph = makeGraph()
        let scrollView = makeScrollView(width: 350, height: 260)
        let action = NSSelectorFromString("magnifyGraph:")
        let nativeGesture = try #require(scrollView.gestureRecognizers.first { $0.action == action })
        let gesture = TestMagnificationGesture(target: nativeGesture.target, action: action)
        var width: CGFloat = 45
        scrollView.show(graph, selectedCommitID: nil, columnWidth: width)
        scrollView.onZoom = { nextWidth in
            width = nextWidth
            scrollView.show(graph, selectedCommitID: nil, columnWidth: nextWidth)
        }
        defer { scrollView.onZoom = nil }

        for (state, magnification, expected): (NSGestureRecognizer.State, CGFloat, CGFloat) in [
            (.began, 0, 45), (.changed, 0.5, 67.5), (.changed, 1.5, 88),
            (.ended, 1.5, 88), (.began, 0, 88), (.changed, -0.5, 44), (.ended, -0.9, 20),
        ] {
            gesture.testState = state
            gesture.magnification = magnification
            #expect(NSApp.sendAction(action, to: gesture.target, from: gesture))
            #expect(width == expected)
        }
    }

    @Test func zoomPreservesTheVisibleCommitAndClampsWhenContentFits() throws {
        let graph = makeGraph(branchLength: 2)
        let scrollView = makeScrollView(width: 450, height: 90)
        scrollView.show(graph, selectedCommitID: nil, columnWidth: 60)
        let document = try #require(scrollView.documentView)
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: 264, y: 48))
        let verticalOffset = clip.bounds.minY

        scrollView.show(graph, selectedCommitID: nil, columnWidth: 80)
        #expect(abs(clip.bounds.minX - 348) <= 1)
        #expect(clip.bounds.minY == verticalOffset)

        scrollView.show(graph, selectedCommitID: nil, columnWidth: 20)
        #expect(document.frame.width < clip.bounds.width)
        #expect(clip.bounds.minX == 0)
        #expect(clip.bounds.minY == verticalOffset)

        scrollView.show(graph, selectedCommitID: nil, columnWidth: 88)
        #expect(clip.bounds.minX == 0)
        scrollView.setFrameSize(NSSize(width: 270, height: 300))
        scrollView.tile()
        #expect(clip.bounds.minX == 0)
        #expect(clip.bounds.minY == 0)
        #expect(document.frame.height == 192)
    }

    @Test func nodesStayAlignedAndSelectTheCorrectCommit() throws {
        let graph = makeGraph()
        let scrollView = makeScrollView(width: 550, height: 260)
        let document = try #require(scrollView.documentView)
        var selection: String?
        scrollView.onSelectCommit = { selection = $0 }

        for width: CGFloat in [20, 32, 53.5, 88] {
            scrollView.show(graph, selectedCommitID: "merge", columnWidth: width)
            scrollView.contentView.scroll(to: NSPoint(x: 7 * width, y: 0))
            scrollView.reflectScrolledClipView(scrollView.contentView)

            let visibleButtons = buttons(in: document)
            #expect(visibleButtons.count < graph.columns.count)
            let first = try #require(visibleButtons.first)
            let last = try #require(visibleButtons.last)
            for button in visibleButtons {
                let column = graph.columns[button.tag]
                #expect(button.frame.midX == 12 + (CGFloat(button.tag) + 0.5) * width)
                #expect(button.frame.midY == 19 + CGFloat(column.lane) * 22)
                #expect(button.frame.width == width)
                #expect(button.accessibilityLabel()?.contains(column.subject) == true)
            }
            #expect(last.frame.maxX >= scrollView.documentVisibleRect.maxX)
            first.performClick(nil)
            #expect(selection == graph.columns[first.tag].id)

            scrollToLatest(in: scrollView, document: document)
            let mergeButton = try #require(buttons(in: document).first { graph.columns[$0.tag].id == "merge" })
            #expect(mergeButton.isAccessibilitySelected())
            #expect(mergeButton.accessibilityLabel() == "Merge all branches (merge)")
            let workingTreeButton = try #require(buttons(in: document).first { graph.columns[$0.tag].isWorkingTree })
            workingTreeButton.performClick(nil)
            #expect(selection == nil)
        }
    }

    @Test func rendersDotsAndContinuousEdgesAtBothZoomLimits() throws {
        let graph = makeGraph()
        let scrollView = makeScrollView(width: 380, height: 260)
        let window = NSWindow(contentRect: scrollView.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = scrollView
        let document = try #require(scrollView.documentView)
        let canvas = try #require(scrollView.subviews.compactMap { $0 as? GitCommitGraphCanvas }.first)

        for appearanceName: NSAppearance.Name in [.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearanceName)
            for width: CGFloat in [20, 47.5, 88] {
                scrollView.show(graph, selectedCommitID: "merge", columnWidth: width)
                scrollToLatest(in: scrollView, document: document)
                let bitmapWidth = 3 * width + 24
                let rect = NSRect(x: document.frame.width - bitmapWidth, y: 0, width: bitmapWidth, height: 192)
                let canvasRect = canvas.convert(rect, from: document)
                let bitmap = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvasRect))
                canvas.cacheDisplay(in: canvasRect, to: bitmap)

                let head = rect.width - (12 + 1.5 * width)
                let merge = head - width
                #expect(opacity(in: bitmap, rect: rect, x: head, y: 19) < 0.05)
                #expect(opacity(in: bitmap, rect: rect, x: merge, y: 19) < 0.05)
                #expect(opacity(in: bitmap, rect: rect, x: head, y: 12) > 0.5)
                #expect(opacity(in: bitmap, rect: rect, x: merge, y: 12) > 0.5)
                for fraction: CGFloat in [0.4, 0.5, 0.6] {
                    #expect(opacity(in: bitmap, rect: rect, x: head - width * fraction, y: 19) > 0.15)
                }
                #expect(opacity(in: bitmap, rect: rect, x: merge - (width + 7) / 2, y: 96) > 0.15)

                let column = graph.columns.count - 1 - 22
                let middle = NSRect(x: 12 + CGFloat(column - 1) * width, y: 0, width: 2 * width, height: 192)
                scrollView.contentView.scroll(to: NSPoint(x: middle.minX - width, y: 0))
                scrollView.reflectScrolledClipView(scrollView.contentView)
                let middleCanvasRect = canvas.convert(middle, from: document)
                let middleBitmap = try #require(canvas.bitmapImageRepForCachingDisplay(in: middleCanvasRect))
                canvas.cacheDisplay(in: middleCanvasRect, to: middleBitmap)
                let laneY = 19 + CGFloat(graph.columns[column].lane) * 22
                #expect(opacity(in: middleBitmap, rect: middle, x: 1.5 * width, y: laneY - 7) > 0.5)
                #expect(opacity(in: middleBitmap, rect: middle, x: width, y: laneY) > 0.15)
            }
        }
    }

    @Test func longHistoryCreatesButtonsOnlyForTheVisibleColumns() throws {
        let graph = makeGraph(branchLength: 1_000)
        let scrollView = makeScrollView(width: 380, height: 260)
        let knob = KnobScroller(frame: .zero)
        scrollView.horizontalScroller = knob
        let document = try #require(scrollView.documentView)

        for width: CGFloat in [20, 88, 53.5] {
            scrollView.show(graph, selectedCommitID: nil, columnWidth: width)
            for position in [0.0, 0.35, 0.7, 1.0, 0.0] {
                try dragKnob(knob, to: position)
                let visibleButtons = buttons(in: document)
                #expect(!visibleButtons.isEmpty && visibleButtons.count <= 20)
                #expect(visibleButtons.allSatisfy { $0.frame.intersects(scrollView.documentVisibleRect) })
            }
        }
    }

    @Test func zoomOutAndScrollDrawTheNewlyVisibleTrailingEdges() throws {
        let graph = makeGraph()
        let scrollView = makeScrollView(width: 380, height: 260)
        let knob = KnobScroller(frame: .zero)
        scrollView.horizontalScroller = knob
        let document = try #require(scrollView.documentView)
        let canvas = try #require(scrollView.subviews.compactMap { $0 as? GitCommitGraphCanvas }.first)
        scrollView.show(graph, selectedCommitID: nil, columnWidth: 88)
        scrollView.contentView.scroll(to: NSPoint(x: 1_000, y: 0))
        scrollView.show(graph, selectedCommitID: nil, columnWidth: 20)

        let trailingRect = NSRect(x: document.frame.width - 84, y: 0, width: 84, height: 192)
        #expect(scrollView.documentVisibleRect.maxX < trailingRect.minX)
        try dragKnob(knob, to: 1)
        #expect(abs(scrollView.documentVisibleRect.maxX - document.frame.maxX) <= 0.5)
        #expect(buttons(in: document).last?.tag == graph.columns.indices.last)
        #expect(canvas.frame == scrollView.contentView.frame)
        let canvasRect = canvas.convert(trailingRect, from: document)
        #expect(canvas.bounds.contains(canvasRect))
        let bitmap = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvasRect))
        canvas.cacheDisplay(in: canvasRect, to: bitmap)
        #expect(opacity(in: bitmap, rect: trailingRect, x: 32, y: 19) > 0.15)
        #expect(opacity(in: bitmap, rect: trailingRect, x: 8.5, y: 96) > 0.15)
    }

    private func makeGraph(branchLength: Int = 9) -> GitCommitGraph {
        let branches = 0..<8
        var commits: [GitCommitGraph.Commit] = [
            .init(id: "head", parentIDs: ["merge"], subject: "Head"),
            .init(id: "merge", parentIDs: branches.map { "branch-\($0)-0" }, subject: "Merge all branches"),
        ]
        for branch in branches {
            for index in 0..<branchLength {
                let parent = index == branchLength - 1 ? "root" : "branch-\(branch)-\(index + 1)"
                commits.append(.init(id: "branch-\(branch)-\(index)", parentIDs: [parent], subject: "Branch \(branch) commit \(index)"))
            }
        }
        commits.append(.init(id: "root", parentIDs: [], subject: "Root"))
        return GitCommitGraph(commits: commits, headID: "head")
    }

    private func makeScrollView(width: CGFloat, height: CGFloat) -> GitCommitGraphScrollView {
        let scrollView = GitCommitGraphScrollView()
        scrollView.scrollerStyle = .legacy
        scrollView.setFrameSize(NSSize(width: width, height: height))
        return scrollView
    }

    private func scrollToLatest(in scrollView: GitCommitGraphScrollView, document: NSView) {
        let offset = max(0, document.frame.width - scrollView.contentView.bounds.width)
        scrollView.contentView.scroll(to: NSPoint(x: offset, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func dragKnob(_ scroller: NSScroller, to position: Double) throws {
        let action = try #require(scroller.action)
        scroller.doubleValue = position
        #expect(scroller.sendAction(action, to: scroller.target))
    }

    private func buttons(in document: NSView) -> [NSButton] {
        document.subviews.compactMap { $0 as? NSButton }.sorted { $0.tag < $1.tag }
    }

    private func opacity(in bitmap: NSBitmapImageRep, rect: NSRect, x: CGFloat, y: CGFloat) -> CGFloat {
        let pixelX = Int(x * CGFloat(bitmap.pixelsWide) / rect.width)
        let pixelY = Int(y * CGFloat(bitmap.pixelsHigh) / rect.height)
        return bitmap.colorAt(x: pixelX, y: pixelY)?.alphaComponent ?? 0
    }
}

private final class KnobScroller: NSScroller {
    override var hitPart: Part { .knob }
}

private final class TestMagnificationGesture: NSMagnificationGestureRecognizer {
    var testState: State = .possible
    private var testMagnification: CGFloat = 0

    override var state: State {
        get { testState }
        set { testState = newValue }
    }

    override var magnification: CGFloat {
        get { testMagnification }
        set { testMagnification = newValue }
    }
}
