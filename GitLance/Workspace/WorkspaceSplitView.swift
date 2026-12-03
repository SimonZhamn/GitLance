import AppKit
import SwiftUI

struct WorkspaceSplitView<Navigator: View, Detail: View>: NSViewRepresentable {
    let isNavigatorVisible: Bool
    let reduceMotion: Bool
    @ViewBuilder let navigator: Navigator
    @ViewBuilder let detail: Detail

    func makeCoordinator() -> Coordinator {
        Coordinator(navigator: navigator, detail: detail)
    }

    func makeNSView(context: Context) -> WorkspacePanes {
        let coordinator = context.coordinator
        return WorkspacePanes(navigator: coordinator.navigator, detail: coordinator.detail,
                              showsNavigator: isNavigatorVisible)
    }

    func updateNSView(_ panes: WorkspacePanes, context: Context) {
        context.coordinator.navigator.rootView = navigator
        context.coordinator.detail.rootView = detail
        panes.setNavigatorVisible(isNavigatorVisible, animated: !reduceMotion)
    }

    final class Coordinator {
        let navigator: NSHostingView<Navigator>
        let detail: NSHostingView<Detail>

        init(navigator: Navigator, detail: Detail) {
            self.navigator = NSHostingView(rootView: navigator)
            self.detail = NSHostingView(rootView: detail)
            self.navigator.sizingOptions = []
            self.detail.sizingOptions = []
            self.detail.safeAreaRegions = []
        }
    }
}

final class WorkspacePanes: NSView, NSSplitViewDelegate {
    private let navigator: NSView
    private let detail: NSView
    private let navigatorBackground = NSHostingView(rootView: WorkspaceNavigatorBackground())
    private let splitView = WorkspaceDividerSplitView()
    private var preferredNavigatorWidth: CGFloat = 224
    private var showsNavigator: Bool
    private var navigatorVisibility: CGFloat
    private var transitionTimer: Timer?

    init(navigator: NSView, detail: NSView, showsNavigator: Bool) {
        self.navigator = navigator
        self.detail = detail
        self.showsNavigator = showsNavigator
        navigatorVisibility = showsNavigator ? 1 : 0
        super.init(frame: .zero)
        navigator.clipsToBounds = true
        detail.clipsToBounds = true
        navigatorBackground.safeAreaRegions = []
        navigatorBackground.sizingOptions = []
        addSubview(navigatorBackground)
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.delegate = self
        splitView.addArrangedSubview(navigator)
        splitView.addArrangedSubview(detail)
        addSubview(splitView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            setNavigatorVisible(showsNavigator, animated: false)
        }
    }

    override func layout() {
        super.layout()
        splitView.frame = bounds
        layoutPanes()
    }

    func setNavigatorVisible(_ visible: Bool, animated: Bool) {
        let target: CGFloat = visible ? 1 : 0
        let shouldAnimate = animated && window != nil
        guard showsNavigator != visible || (!shouldAnimate && navigatorVisibility != target) else { return }

        showsNavigator = visible
        transitionTimer?.invalidate()
        transitionTimer = nil
        let start = navigatorVisibility
        guard shouldAnimate, start != target else {
            navigatorVisibility = target
            layoutPanes()
            return
        }

        let startTime = ProcessInfo.processInfo.systemUptime
        let duration = 0.25 * Double(abs(target - start))
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else {
                    timer.invalidate()
                    return
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - startTime
                let progress = min(CGFloat(elapsed / duration), 1)
                let easedProgress = progress * progress * (3 - 2 * progress)
                self.navigatorVisibility = start + (target - start) * easedProgress
                if progress == 1 {
                    timer.invalidate()
                    self.transitionTimer = nil
                }
                self.layoutPanes()
            }
        }
        transitionTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        layoutPanes()
    }

    func splitView(_ splitView: NSSplitView, constrainSplitPosition proposedPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        guard showsNavigator, transitionTimer == nil else { return navigator.frame.width }
        preferredNavigatorWidth = clampedNavigatorWidth(proposedPosition)
        layoutNavigatorBackground(width: preferredNavigatorWidth)
        return preferredNavigatorWidth
    }

    func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect,
                   forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect {
        guard showsNavigator, transitionTimer == nil else { return .zero }
        return NSRect(x: navigator.frame.maxX - 4, y: splitView.bounds.minY,
                      width: 8, height: splitView.bounds.height)
    }

    private func layoutPanes() {
        let visibleWidth = navigatorVisibility * clampedNavigatorWidth(preferredNavigatorWidth)
        let width = min(visibleWidth.rounded(), splitView.bounds.width)
        let panes = splitView.bounds.divided(atDistance: width, from: .minXEdge)
        let hidden = width == 0
        if navigator.isHidden != hidden { navigator.isHidden = hidden }
        navigator.frame = panes.slice
        detail.frame = panes.remainder
        layoutNavigatorBackground(width: width)
    }

    private func layoutNavigatorBackground(width: CGFloat) {
        navigatorBackground.frame = bounds.divided(atDistance: width, from: .minXEdge).slice
    }

    private func clampedNavigatorWidth(_ width: CGFloat) -> CGFloat {
        let available = splitView.bounds.width
        let minimum = min(224, available)
        let maximum = min(400, max(minimum, available - 320))
        return min(max(width, minimum), maximum)
    }
}

private struct WorkspaceNavigatorBackground: View {
    var body: some View {
        Rectangle()
            .fill(.regularMaterial)
            .overlay(alignment: .trailing) {
                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(width: 1)
            }
    }
}

private final class WorkspaceDividerSplitView: NSSplitView {
    override var dividerThickness: CGFloat { 0 }
}
