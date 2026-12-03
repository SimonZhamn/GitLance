import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct FilePreview: View {
    struct LifetimeRequest: Hashable {
        let commitID: String
        let path: Data
    }

    let file: GitFile
    let name: String
    let project: GitProject
    var reload = 0
    var lifetime: LifetimeRequest?
    @State private var preview: LoadedPreview?
    @State private var lineLifetime: LineLifetime?

    var body: some View {
        FilePreviewContent(content: preview?.content, name: name,
                           lineDecorations: currentLineDecorations)
            .task(id: reload) {
                let reload = self.reload
                let content = await PreviewContent.load(file, named: name, in: project)
                guard !Task.isCancelled else { return }
                preview = LoadedPreview(reload: reload, content: content)
            }
            .task(id: lineRequest) {
                guard let request = lineRequest,
                      lineLifetime?.request != request,
                      case .text(let text, _, _, _) = preview?.content else { return }
                let isWorkingTree: Bool
                switch file {
                case .workingTree(let url):
                    guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else { return }
                    isWorkingTree = true
                case .blob:
                    isWorkingTree = false
                case .submodule:
                    return
                }
                guard let decorations = try? await Self.loadLineDecorations(
                    for: text, request: request.lifetime, in: project, isWorkingTree: isWorkingTree
                ), !Task.isCancelled, lineRequest == request else { return }
                lineLifetime = LineLifetime(request: request, decorations: decorations)
            }
    }

    private var lineRequest: LineLifetime.Request? {
        guard let lifetime, let preview, preview.reload == reload,
              case .text(_, _, false, supportsLineHistory: true) = preview.content else { return nil }
        return .init(lifetime: lifetime, reload: reload)
    }

    private var currentLineDecorations: [SourceTextView.LineDecoration] {
        guard let lineLifetime, lineLifetime.request == lineRequest else { return [] }
        return lineLifetime.decorations
    }

    @concurrent private static func loadLineDecorations(
        for text: String, request: LifetimeRequest, in project: GitProject, isWorkingTree: Bool
    ) async throws -> [SourceTextView.LineDecoration] {
        let bytes = text.utf8
        let lineCount = bytes.count(where: { $0 == 10 }) + (bytes.last.map { $0 == 10 ? 0 : 1 } ?? 0)
        let source = text as NSString
        var ranges: [NSRange] = []
        source.enumerateSubstrings(in: NSRange(location: 0, length: source.length),
                                   options: [.byLines, .substringNotRequired]) { _, _, enclosingRange, _ in
            ranges.append(enclosingRange)
        }
        guard ranges.count == lineCount, lineCount > 0 else { return [] }
        let intensities = try await project.loadLineLifetime(commitID: request.commitID, path: request.path,
                                                             isWorkingTree: isWorkingTree, lineCount: lineCount)
        return zip(ranges, intensities).compactMap { range, intensity in
            guard intensity > 0 else { return nil }
            return SourceTextView.LineDecoration(range: range, style: .lifetime(intensity))
        }
    }

    private struct LoadedPreview {
        let reload: Int
        let content: PreviewContent
    }

    private struct LineLifetime {
        struct Request: Hashable {
            let lifetime: LifetimeRequest
            let reload: Int
        }

        let request: Request
        let decorations: [SourceTextView.LineDecoration]
    }
}

extension CodeLifetime {
    nonisolated static func backgroundColor(_ intensity: Double) -> NSColor {
        let accent = NSColor(named: "AccentColor") ?? .controlAccentColor
        return accent.withAlphaComponent(0.6 * intensity)
    }
}

struct FilePreviewContent: View {
    let content: PreviewContent?
    let name: String
    var lineStyle: SourceTextView.LineDecoration.Style?
    var lineDecorations: [SourceTextView.LineDecoration] = []

    var body: some View {
        Group {
            switch content {
            case .none:
                ProgressView()
                    .controlSize(.small)
            case .text(let text, let tokens, let isTruncated, _):
                VStack(alignment: .leading, spacing: 0) {
                    if isTruncated {
                        Text("Showing the first 1 MB of this file.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                        Divider()
                    }
                    let decorations = lineStyle.map {
                        [SourceTextView.LineDecoration(range: NSRange(location: 0, length: text.utf16.count), style: $0)]
                    } ?? lineDecorations
                    SourceTextView(text: text, tokens: tokens, lineDecorations: text.isEmpty ? [] : decorations,
                                   isDiff: lineStyle != nil)
                        .ignoresSafeArea(.container, edges: .top)
                }
            case .image(let image):
                Image(image, scale: 1, label: Text(name))
                    .resizable()
                    .scaledToFit()
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: lineStyle?.backgroundColor ?? .clear))
            case .unsupported:
                Text("Preview unavailable for this file type.")
                    .foregroundStyle(.secondary)
            case .unreadable:
                Text("GitLance couldn’t read this file.")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

nonisolated enum PreviewContent: Sendable {
    case image(CGImage)
    case text(String, [SourceHighlight.Token], isTruncated: Bool, supportsLineHistory: Bool)
    case unsupported
    case unreadable

    private static let textByteLimit = 1_048_576
    private static let imageByteLimit = 32 * 1_048_576
    private static let maxImageDimension = 4096

    @concurrent static func load(_ file: GitFile, named name: String, in project: GitProject) async -> Self {
        switch file {
        case .workingTree(let url):
            return await loadWorkingFile(url)
        case .blob(let objectID):
            let type = UTType(filenameExtension: (name as NSString).pathExtension)
            let isImage = type?.conforms(to: .image) == true
            let limit = isImage && type != .svg ? imageByteLimit : textByteLimit
            do {
                let data = try await project.readBlob(objectID, upToCount: limit + 1)
                if isImage, type != .svg {
                    guard data.count <= limit else { return .unsupported }
                    let source = CGImageSourceCreateWithData(data as CFData, nil)
                    if let image = thumbnail(from: source) { return .image(image) }
                }
                return await loadTextOrSVG(data, named: name, type: type)
            } catch {
                return .unreadable
            }
        case .submodule(let commitID):
            return .text(String(localized: "Submodule commit \(commitID)"), [], isTruncated: false, supportsLineHistory: false)
        }
    }

    private static func loadWorkingFile(_ url: URL) async -> Self {
        let resolvedURL = url.resolvingSymlinksInPath()
        do {
            let values = try resolvedURL.resourceValues(forKeys: [.isRegularFileKey, .contentTypeKey])
            guard values.isRegularFile == true else { return .unsupported }
            if values.contentType?.conforms(to: .image) == true {
                let options = [kCGImageSourceShouldCache: false] as CFDictionary
                let source = CGImageSourceCreateWithURL(resolvedURL as CFURL, options)
                if let image = thumbnail(from: source) { return .image(image) }
            }

            let file = try FileHandle(forReadingFrom: resolvedURL)
            defer { try? file.close() }
            let data = try file.read(upToCount: textByteLimit + 1) ?? Data()
            return await loadTextOrSVG(data, named: url.lastPathComponent, type: values.contentType)
        } catch {
            return .unreadable
        }
    }

    private static func loadTextOrSVG(_ data: Data, named name: String, type: UTType?) async -> Self {
        let isTruncated = data.count > textByteLimit
        if type == .svg, !isTruncated, let image = await loadVectorImage(from: data) {
            return .image(image)
        }
        guard let decoded = decodeText(data.prefix(textByteLimit), isTruncated: isTruncated) else {
            return .unsupported
        }
        return .text(decoded.text, SourceHighlight.tokens(in: decoded.text, fileName: name),
                     isTruncated: isTruncated, supportsLineHistory: decoded.encoding == .utf8)
    }

    private static func thumbnail(from source: CGImageSource?) -> CGImage? {
        guard let source else { return nil }
        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxImageDimension,
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions)
    }

    @MainActor private static func loadVectorImage(from data: Data) -> CGImage? {
        guard let image = NSImage(data: data), image.isValid else { return nil }
        let size = image.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, CGFloat(maxImageDimension) / max(size.width, size.height))
        var bounds = NSRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
        return image.cgImage(forProposedRect: &bounds, context: nil, hints: nil)
    }

    private static func decodeText(_ data: Data, isTruncated: Bool) -> (text: String, encoding: String.Encoding)? {
        let encoding: String.Encoding
        if data.starts(with: [0xFF, 0xFE, 0x00, 0x00]) || data.starts(with: [0x00, 0x00, 0xFE, 0xFF]) {
            encoding = .utf32
        } else if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            encoding = .utf16
        } else {
            encoding = .utf8
        }

        // A byte-limited preview can end partway through an encoded character.
        let trailingByteLimit = isTruncated ? 3 : 0
        for trailingBytes in 0...trailingByteLimit {
            if let text = String(data: data.dropLast(trailingBytes), encoding: encoding) {
                guard !text.unicodeScalars.contains(where: { $0.value < 32 && !"\t\n\r\u{C}".unicodeScalars.contains($0) }) else {
                    return nil
                }
                return (text, encoding)
            }
        }
        return nil
    }
}
