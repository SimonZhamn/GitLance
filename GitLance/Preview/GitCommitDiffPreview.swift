import SwiftUI
import UniformTypeIdentifiers

extension GitCommitDiff.Status {
    nonisolated var backgroundColor: NSColor {
        switch self {
        case .added: NSColor.systemGreen.withAlphaComponent(0.15)
        case .deleted: NSColor.systemRed.withAlphaComponent(0.13)
        case .modified: NSColor.systemYellow.withAlphaComponent(0.15)
        }
    }
}

struct GitCommitDiffPreview: View {
    let project: GitProject
    let comparison: GitCommitComparison
    let changes: Result<GitCommitDiff.Changes, Error>?
    @Binding var selection: GitCommitDiff.Selection?
    let navigatorRoot: ProjectNavigatorItem?
    @State private var lineCountsHeight: CGFloat = 0

    var body: some View {
        let loadedChanges = try? changes?.get()
        let counts = selection.flatMap { loadedChanges?.lineCounts(for: $0) }
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(comparison.base.title)
                Image(systemName: "arrow.right")
                    .accessibilityHidden(true)
                Text(comparison.target.title)
                Spacer(minLength: 8)
            }
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            Divider()

            Group {
                switch changes {
                case nil:
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Loading Changed Files")
                case .failure:
                    Text("GitLance couldn’t compare these nodes.")
                        .foregroundStyle(.secondary)
                case .success(let changes):
                    preview(for: changes)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .environment(\.sourceScrollBottomInset, counts?.isEmpty == false ? lineCountsHeight : 0)
        .overlay(alignment: .bottom) {
            if let counts, !counts.isEmpty {
                lineCounts(counts)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { lineCountsHeight = $0 }
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private func preview(for changes: GitCommitDiff.Changes) -> some View {
        if let selection {
            if selection.isDirectory {
                Color.clear
            } else if let change = changes.files[selection.path] {
                GitCommitFileComparison(change: change, comparison: comparison, project: project)
                    .id(change.selection)
            } else if let item = navigatorRoot?.item(at: selection), let file = item.file {
                FilePreview(file: file, name: item.name, project: project)
                    .id(ObjectIdentifier(item))
            }
        } else if changes.files.isEmpty {
            Text("No file content differences between these nodes.")
                .foregroundStyle(.secondary)
        } else {
            Text("Select a file.")
                .foregroundStyle(.secondary)
        }
    }

    private func lineCounts(_ counts: GitCommitDiff.LineCounts) -> some View {
        HStack(spacing: 10) {
            Text(verbatim: "+\(counts.added)")
                .foregroundStyle(Color(nsColor: .systemGreen))
            Text(verbatim: "-\(counts.deleted)")
                .foregroundStyle(Color(nsColor: .systemRed))
        }
        .font(.callout.weight(.medium).monospacedDigit())
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: .rect(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(.quaternary)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Added \(counts.added) lines, removed \(counts.deleted) lines")
    }
}

private struct GitCommitFileComparison: View {
    private enum Content {
        case source(SourceComparison)
        case singleVersion(PreviewContent, SourceTextView.LineDecoration.Style)
        case versions(PreviewContent, PreviewContent)
    }

    let change: GitCommitDiff.Change
    let comparison: GitCommitComparison
    let project: GitProject
    @State private var content: Result<Content, Error>?

    private var name: String { (change.displayPath as NSString).lastPathComponent }

    var body: some View {
        Group {
            switch content {
            case nil:
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Loading File Diff")
            case .failure:
                Text("GitLance couldn’t read this file’s diff.")
                    .foregroundStyle(.secondary)
            case .success(.source(let source)):
                VStack(alignment: .leading, spacing: 0) {
                    if source.isTruncated {
                        Text("Showing the first 1 MB of this diff.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                        Divider()
                    }
                    SourceTextView(text: source.text, tokens: source.tokens, lineDecorations: source.decorations, isDiff: true)
                }
            case .success(.singleVersion(let preview, let style)):
                FilePreviewContent(content: preview, name: name, lineStyle: style)
            case .success(.versions(let before, let after)):
                HStack(spacing: 0) {
                    version(before, title: "Before", tint: .red)
                    Divider()
                    version(after, title: "After", tint: .green)
                }
            }
        }
        .task {
            let result: Result<Content, Error>
            do {
                result = .success(try await loadContent())
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled else { return }
            content = result
        }
    }

    private func version(_ preview: PreviewContent, title: LocalizedStringKey, tint: Color) -> some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            Divider()
            FilePreviewContent(content: preview, name: name)
        }
        .background(tint.opacity(0.10))
    }

    private func loadContent() async throws -> Content {
        switch change.status {
        case .added:
            return .singleVersion(await loadPreview(at: comparison.target), .added)
        case .deleted:
            return .singleVersion(await loadPreview(at: comparison.base), .deleted)
        case .modified:
            break
        }

        let type = UTType(filenameExtension: (name as NSString).pathExtension)
        var versions: (PreviewContent, PreviewContent)?
        if type?.conforms(to: .image) == true {
            let (before, after) = await loadVersions()
            if case .image = before { return .versions(before, after) }
            if case .image = after { return .versions(before, after) }
            versions = (before, after)
        }

        let patch = try await project.loadPatch(for: change, in: comparison)
        if patch.lines.isEmpty, !patch.isTruncated {
            let (before, after): (PreviewContent, PreviewContent)
            if let versions {
                (before, after) = versions
            } else {
                (before, after) = await loadVersions()
            }
            if case .text(let original, _, false, _) = before, case .text(let updated, _, false, _) = after,
               let source = await SourceComparison.render(before: original, after: updated, fileName: name) {
                return .source(source)
            }
            return .versions(before, after)
        }
        return .source(await SourceComparison.render(patch, fileName: name))
    }

    private func loadVersions() async -> (PreviewContent, PreviewContent) {
        async let before = loadPreview(at: comparison.base)
        async let after = loadPreview(at: comparison.target)
        return await (before, after)
    }

    private func loadPreview(at revision: GitRevision) async -> PreviewContent {
        guard let file = try? await project.file(at: change.path, in: revision) else { return .unreadable }
        return await PreviewContent.load(file, named: name, in: project)
    }
}

private nonisolated struct SourceComparison: Sendable {
    let text: String
    let tokens: [SourceHighlight.Token]
    let decorations: [SourceTextView.LineDecoration]
    let isTruncated: Bool

    @concurrent static func render(before: String, after: String, fileName: String) async -> Self? {
        let original = sourceLines(before)
        let updated = sourceLines(after)
        let prefix = zip(original, updated).prefix(while: { $0 == $1 }).count
        let suffix = zip(original.dropFirst(prefix).reversed(), updated.dropFirst(prefix).reversed())
            .prefix(while: { $0 == $1 }).count
        let originalChanges = original[prefix..<(original.count - suffix)]
        let updatedChanges = updated[prefix..<(updated.count - suffix)]
        guard originalChanges.count + updatedChanges.count <= 3_000 else { return nil }

        let difference = updatedChanges.difference(from: originalChanges)
        var removed: Set<Int> = []
        var added: Set<Int> = []
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(prefix + offset)
            case .insert(let offset, _, _): added.insert(prefix + offset)
            }
        }

        var lines: [GitCommitDiff.Patch.Line] = []
        var oldIndex = 0
        for (index, line) in updated.enumerated() {
            while removed.contains(oldIndex) {
                lines.append(.init(kind: .deleted, text: original[oldIndex]))
                oldIndex += 1
            }
            let isAdded = added.contains(index)
            lines.append(.init(kind: isAdded ? .added : .context, text: line))
            if !isAdded { oldIndex += 1 }
        }
        for line in original[oldIndex...] { lines.append(.init(kind: .deleted, text: line)) }
        return await render(.init(lines: lines, isTruncated: false), fileName: fileName)
    }

    private static func sourceLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        return text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    }

    @concurrent static func render(_ patch: GitCommitDiff.Patch, fileName: String) async -> Self {
        var text = ""
        var length = 0
        var decorations: [SourceTextView.LineDecoration] = []
        var before = SyntaxSource()
        var after = SyntaxSource()

        for line in patch.lines {
            let source = line.text + "\n"
            let range = NSRange(location: length, length: source.utf16.count)
            text.append(source)
            length += range.length
            switch line.kind {
            case .context:
                before.append(source, length: range.length, displayOffset: nil)
                after.append(source, length: range.length, displayOffset: range.location)
            case .added:
                after.append(source, length: range.length, displayOffset: range.location)
                decorations.append(.init(range: range, style: .added))
            case .deleted:
                before.append(source, length: range.length, displayOffset: range.location)
                decorations.append(.init(range: range, style: .deleted))
            case .omitted:
                decorations.append(.init(range: range, style: .omitted))
                before.finishHunk(fileName: fileName)
                after.finishHunk(fileName: fileName)
            }
        }
        before.finishHunk(fileName: fileName)
        after.finishHunk(fileName: fileName)
        return Self(text: text, tokens: before.tokens + after.tokens,
                    decorations: decorations, isTruncated: patch.isTruncated)
    }

    private struct SyntaxSource {
        private struct Segment {
            let range: NSRange
            let displayOffset: Int
        }

        private var text = ""
        private var length = 0
        private var segments: [Segment] = []
        private(set) var tokens: [SourceHighlight.Token] = []

        mutating func append(_ source: String, length: Int, displayOffset: Int?) {
            if let displayOffset {
                segments.append(.init(range: NSRange(location: self.length, length: length), displayOffset: displayOffset))
            }
            text.append(source)
            self.length += length
        }

        mutating func finishHunk(fileName: String) {
            var firstSegment = 0
            for token in SourceHighlight.tokens(in: text, fileName: fileName) {
                while firstSegment < segments.count, NSMaxRange(segments[firstSegment].range) <= token.range.location {
                    firstSegment += 1
                }
                for segment in segments[firstSegment...] {
                    guard segment.range.location < NSMaxRange(token.range) else { break }
                    var range = NSIntersectionRange(segment.range, token.range)
                    range.location += segment.displayOffset - segment.range.location
                    tokens.append(.init(kind: token.kind, range: range))
                }
            }
            text = ""
            length = 0
            segments.removeAll(keepingCapacity: true)
        }
    }
}
