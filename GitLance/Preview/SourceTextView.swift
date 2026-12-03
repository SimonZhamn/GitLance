import AppKit
import SwiftUI

extension EnvironmentValues {
    @Entry var sourceScrollBottomInset: CGFloat = 0
}

struct SourceTextView: NSViewRepresentable {
    private static let propertyColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua {
            return NSColor(srgbRed: 1.0, green: 0.73, blue: 0.84, alpha: 1)
        }
        return NSColor(srgbRed: 0.64, green: 0.26, blue: 0.43, alpha: 1)
    }

    nonisolated struct LineDecoration: Equatable, Sendable {
        enum Style: Equatable, Sendable {
            case added, deleted, omitted
            case lifetime(Double)

            var backgroundColor: NSColor? {
                switch self {
                case .added: GitCommitDiff.Status.added.backgroundColor
                case .deleted: GitCommitDiff.Status.deleted.backgroundColor
                case .omitted: nil
                case .lifetime(let intensity): CodeLifetime.backgroundColor(intensity)
                }
            }
        }

        let range: NSRange
        let style: Style
    }

    let text: String
    let tokens: [SourceHighlight.Token]
    var lineDecorations: [LineDecoration] = []
    var isDiff = false
    @Environment(\.sourceScrollBottomInset) private var bottomScrollInset

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SourceTextViewport {
        let viewport = SourceTextViewport()
        viewport.textView.setAccessibilityLabel(isDiff ? String(localized: "File Diff") : String(localized: "File Content"))
        return viewport
    }

    func updateNSView(_ viewport: SourceTextViewport, context: Context) {
        viewport.bottomInset = bottomScrollInset
        let coordinator = context.coordinator
        let sourceChanged = coordinator.text != text || coordinator.tokens != tokens
        if sourceChanged {
            viewport.setSource(styledSource)
            coordinator.text = text
            coordinator.tokens = tokens
        }
        guard sourceChanged || coordinator.lineDecorations != lineDecorations else { return }
        viewport.setDecorations(lineDecorations)
        coordinator.lineDecorations = lineDecorations
    }

    private var styledSource: NSAttributedString {
        let styled = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
            .foregroundColor: NSColor.labelColor,
        ])
        for token in tokens {
            let color: NSColor = switch token.kind {
            case .comment: .secondaryLabelColor
            case .string: .systemRed
            case .keyword: .systemPurple
            case .number: .systemBlue
            case .constant: .systemPink
            case .type, .tag: .systemTeal
            case .function: .systemIndigo
            case .property: Self.propertyColor
            case .attribute: .systemOrange
            case .variable: .systemMint
            case .operatorSymbol: .secondaryLabelColor
            }
            styled.addAttribute(.foregroundColor, value: color, range: token.range)
        }
        return styled
    }

    final class Coordinator {
        var text: String?
        var tokens: [SourceHighlight.Token] = []
        var lineDecorations: [LineDecoration] = []
    }
}

final class SourceTextViewport: NSView {
    let textView: NSTextView
    private let storage: NSTextStorage
    private let textLayout: SourceLayoutManager
    private let scrollView = NSScrollView()
    private let lineNumbers: SourceLineNumbers
    private lazy var gutterWidth = lineNumbers.widthAnchor.constraint(equalToConstant: lineNumbers.preferredWidth)
    private var fittedTextWidth: CGFloat = 0
    private var contentLayoutObservation: NSKeyValueObservation?

    var bottomInset: CGFloat {
        get { scrollView.contentInsets.bottom }
        set {
            if bottomInset != newValue { scrollView.contentInsets.bottom = newValue }
        }
    }

    init() {
        let unwrapped = NSSize(width: 10_000_000, height: 10_000_000)
        let container = NSTextContainer(size: unwrapped)
        let storage = NSTextStorage()
        let textLayout = SourceLayoutManager()
        storage.addLayoutManager(textLayout)
        textLayout.addTextContainer(container)
        self.storage = storage
        self.textLayout = textLayout
        textView = NSTextView(frame: .zero, textContainer: container)
        lineNumbers = SourceLineNumbers(textView: textView)
        super.init(frame: .zero)

        container.widthTracksTextView = false
        container.heightTracksTextView = false
        textView.isEditable = false
        textView.isSelectable = true
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.maxSize = unwrapped
        textView.textContainerInset = NSSize(width: 12, height: 12)

        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.hasHorizontalScroller = true
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = textView
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(lineNumbers, selector: #selector(SourceLineNumbers.scrollPositionChanged),
                                               name: NSView.boundsDidChangeNotification, object: scrollView.contentView)

        lineNumbers.translatesAutoresizingMaskIntoConstraints = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(lineNumbers)
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            lineNumbers.leftAnchor.constraint(equalTo: leftAnchor),
            lineNumbers.topAnchor.constraint(equalTo: topAnchor),
            lineNumbers.bottomAnchor.constraint(equalTo: bottomAnchor),
            gutterWidth,
            scrollView.leftAnchor.constraint(equalTo: lineNumbers.rightAnchor),
            scrollView.rightAnchor.constraint(equalTo: rightAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    func setSource(_ source: NSAttributedString) {
        storage.setAttributedString(source)
        lineNumbers.updateLines(in: storage.string as NSString)
        gutterWidth.constant = lineNumbers.preferredWidth
        textView.sizeToFit()
        fittedTextWidth = textView.frame.width
        updateDocumentWidth()
    }

    func setDecorations(_ decorations: [SourceTextView.LineDecoration]) {
        let range = NSRange(location: 0, length: storage.length)
        textLayout.removeTemporaryAttribute(SourceLayoutManager.lineBackground, forCharacterRange: range)
        textLayout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
        for decoration in decorations {
            if let color = decoration.style.backgroundColor {
                textLayout.addTemporaryAttribute(SourceLayoutManager.lineBackground, value: color,
                                                 forCharacterRange: decoration.range)
            } else {
                textLayout.addTemporaryAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor,
                                                 forCharacterRange: decoration.range)
            }
        }
        textView.needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        contentLayoutObservation = window?.observe(\.contentLayoutRect) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.needsLayout = true }
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        updateToolbarInset()
        updateDocumentWidth()
    }

    private func updateToolbarInset() {
        guard let window else { return }
        let viewport = convert(bounds, to: nil)
        let toolbarInset = min(viewport.height, max(0, viewport.maxY - window.contentLayoutRect.maxY))
        guard scrollView.contentInsets.top != toolbarInset else { return }

        let clipView = scrollView.contentView
        let documentTop = textView.frame.minY
        let wasAtTop = clipView.bounds.minY <= documentTop - scrollView.contentInsets.top + 0.5
        scrollView.contentInsets.top = toolbarInset
        if wasAtTop {
            clipView.scroll(to: NSPoint(x: clipView.bounds.minX, y: documentTop - toolbarInset))
            scrollView.reflectScrolledClipView(clipView)
        }
    }

    private func updateDocumentWidth() {
        let width = max(fittedTextWidth, scrollView.contentSize.width)
        if textView.frame.width != width {
            textView.setFrameSize(NSSize(width: width, height: textView.frame.height))
        }
    }
}

private final class SourceLineNumbers: NSView {
    private weak var textView: NSTextView?
    private let labelAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
        .foregroundColor: NSColor.secondaryLabelColor,
    ]
    private var lineStarts = [0]
    private let labelPadding: CGFloat = 10

    override var isFlipped: Bool { true }

    init(textView: NSTextView) {
        self.textView = textView
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    func updateLines(in source: NSString) {
        lineStarts = [0]
        var offset = 0
        while offset < source.length {
            var end = 0
            var contentsEnd = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contentsEnd,
                                for: NSRange(location: offset, length: 0))
            if contentsEnd < end { lineStarts.append(end) }
            offset = end
        }
        needsDisplay = true
    }

    var preferredWidth: CGFloat {
        max(36, ceil(label(for: lineStarts.count).size().width) + 2 * labelPadding)
    }

    @objc func scrollPositionChanged() { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        dirtyRect.fill()

        guard let textView,
              let container = textView.textContainer,
              let layout = textView.layoutManager else { return }
        let origin = textView.textContainerOrigin
        let visible = convert(dirtyRect, to: textView)
        let rows = NSRect(x: 0, y: visible.minY - origin.y,
                          width: textView.bounds.width, height: visible.height)
        let glyphRange = layout.glyphRange(forBoundingRect: rows, in: container)
        layout.enumerateLineFragments(forGlyphRange: glyphRange) { rect, _, _, glyphs, _ in
            let offset = layout.characterIndexForGlyph(at: glyphs.location)
            if let number = self.lineNumber(at: offset) {
                let center = self.convert(NSPoint(x: 0, y: rect.midY + origin.y), from: textView)
                self.draw(number, at: center.y)
            }
        }
        let extraLine = layout.extraLineFragmentRect
        if extraLine.intersects(rows), lineStarts.last == textView.textStorage?.length {
            draw(lineStarts.count, at: convert(NSPoint(x: 0, y: extraLine.midY + origin.y), from: textView).y)
        }
    }

    private func lineNumber(at offset: Int) -> Int? {
        var lower = 0
        var upper = lineStarts.count
        while lower < upper {
            let middle = (lower + upper) / 2
            let start = lineStarts[middle]
            if start == offset { return middle + 1 }
            if start < offset {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return nil
    }

    private func label(for number: Int) -> NSAttributedString {
        NSAttributedString(string: String(number), attributes: labelAttributes)
    }

    private func draw(_ number: Int, at centerY: CGFloat) {
        let label = label(for: number)
        let size = label.size()
        label.draw(at: NSPoint(x: bounds.maxX - labelPadding - size.width,
                               y: centerY - size.height / 2))
    }
}

private final class SourceLayoutManager: NSLayoutManager {
    static let lineBackground = NSAttributedString.Key("GitLance.sourceLineBackground")

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        if let view = firstTextView, let textStorage {
            let width = max(view.bounds.width, view.visibleRect.maxX)
            enumerateLineFragments(forGlyphRange: glyphsToShow) { rect, _, _, glyphs, _ in
                let offset = self.characterIndexForGlyph(at: glyphs.location)
                guard offset < textStorage.length,
                      let color = self.temporaryAttribute(Self.lineBackground, atCharacterIndex: offset,
                                                          effectiveRange: nil) as? NSColor
                else { return }
                color.setFill()
                NSRect(x: 0, y: origin.y + rect.minY, width: width, height: rect.height).fill()
            }
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }
}
