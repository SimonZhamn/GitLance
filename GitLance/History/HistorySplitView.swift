import AppKit
import SwiftUI

private let minimumPreviewHeight: CGFloat = 80
private let minimumHistoryHeight: CGFloat = 167
private let historyDividerHeight: CGFloat = 1

let minimumHistorySplitHeight = minimumPreviewHeight + historyDividerHeight + minimumHistoryHeight

struct HistorySplitView<Preview: View, History: View>: NSViewRepresentable {
    let preferredHistoryHeight: CGFloat?
    @ViewBuilder let preview: Preview
    @ViewBuilder let history: History

    func makeCoordinator() -> Coordinator {
        Coordinator(preview: preview, history: history, preferredHistoryHeight: preferredHistoryHeight)
    }

    func makeNSView(context: Context) -> NSSplitView {
        let splitView = NSSplitView()
        splitView.isVertical = false
        splitView.dividerStyle = .thin
        splitView.addArrangedSubview(context.coordinator.preview)
        splitView.addArrangedSubview(context.coordinator.history)
        splitView.delegate = context.coordinator
        return splitView
    }

    func updateNSView(_ splitView: NSSplitView, context: Context) {
        let coordinator = context.coordinator
        coordinator.preview.rootView = preview
        coordinator.history.rootView = history
        coordinator.updatePreferredHistoryHeight(preferredHistoryHeight, in: splitView)
    }

    final class Coordinator: NSObject, NSSplitViewDelegate {
        let preview: NSHostingView<Preview>
        let history: NSHostingView<History>
        private var preferredHistoryHeight: CGFloat?
        private var manualHistoryHeight: CGFloat?
        private var isSettingPreferredHeight = false

        init(preview: Preview, history: History, preferredHistoryHeight: CGFloat?) {
            self.preview = NSHostingView(rootView: preview)
            self.history = NSHostingView(rootView: history)
            self.preferredHistoryHeight = preferredHistoryHeight
            self.preview.sizingOptions = []
            self.preview.clipsToBounds = true
            self.history.sizingOptions = []
        }

        func updatePreferredHistoryHeight(_ height: CGFloat?, in splitView: NSSplitView) {
            guard preferredHistoryHeight != height else { return }
            preferredHistoryHeight = height
            guard manualHistoryHeight == nil, availableHeight(in: splitView) > 0 else { return }
            isSettingPreferredHeight = true
            defer { isSettingPreferredHeight = false }
            splitView.setPosition(previewHeight(in: splitView), ofDividerAt: 0)
        }

        func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
            layoutPanes(in: splitView)
        }

        func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat,
                       ofSubviewAt dividerIndex: Int) -> CGFloat {
            proposedMinimumPosition + previewHeightRange(in: splitView).lowerBound
        }

        func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat,
                       ofSubviewAt dividerIndex: Int) -> CGFloat {
            let reservedHistoryHeight = availableHeight(in: splitView) - previewHeightRange(in: splitView).upperBound
            return proposedMaximumPosition - reservedHistoryHeight
        }

        func splitView(_ splitView: NSSplitView, constrainSplitPosition proposedPosition: CGFloat,
                       ofSubviewAt dividerIndex: Int) -> CGFloat {
            let previewHeight = clampedPreviewHeight(proposedPosition, in: splitView)
            if !isSettingPreferredHeight, previewHeight != preview.frame.height {
                manualHistoryHeight = availableHeight(in: splitView) - previewHeight
            }
            return previewHeight
        }

        private func layoutPanes(in splitView: NSSplitView) {
            let top: CGRectEdge = splitView.isFlipped ? .minYEdge : .maxYEdge
            let panes = splitView.bounds.divided(atDistance: previewHeight(in: splitView), from: top)
            preview.frame = panes.slice
            history.frame = panes.remainder.divided(atDistance: splitView.dividerThickness, from: top).remainder
        }

        private func previewHeight(in splitView: NSSplitView) -> CGFloat {
            let desiredHistoryHeight = manualHistoryHeight ?? preferredHistoryHeight ?? minimumHistoryHeight
            return clampedPreviewHeight(availableHeight(in: splitView) - desiredHistoryHeight, in: splitView)
        }

        private func availableHeight(in splitView: NSSplitView) -> CGFloat {
            max(0, splitView.bounds.height - splitView.dividerThickness)
        }

        private func previewHeightRange(in splitView: NSSplitView) -> ClosedRange<CGFloat> {
            let available = availableHeight(in: splitView)
            let reservedPreviewHeight = min(minimumPreviewHeight + splitView.safeAreaInsets.top, available / 2)
            let reservedHistoryHeight = min(minimumHistoryHeight, available - reservedPreviewHeight)
            return reservedPreviewHeight...(available - reservedHistoryHeight)
        }

        private func clampedPreviewHeight(_ height: CGFloat, in splitView: NSSplitView) -> CGFloat {
            let range = previewHeightRange(in: splitView)
            return min(max(height, range.lowerBound), range.upperBound)
        }
    }
}
