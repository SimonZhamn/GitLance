import SwiftUI
import UniformTypeIdentifiers

struct AbstractionScorePanel: View {
    nonisolated private static let maximumWidth: CGFloat = 400
    nonisolated private static let maximumHeight: CGFloat = 520
    nonisolated private static let contentPadding: CGFloat = 16

    let project: GitProject
    let revision: GitRevision
    let projectReload: Int
    let dismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var result: Result<CodeAbstractness, Error>?
    @State private var reload = 0
    @State private var expandedSections: Set<Section> = []
    @State private var exportDocument: AbstractionReportDocument?
    @State private var showsExporter = false
    @State private var exportError: String?

    var body: some View {
        ViewThatFits(in: .vertical) {
            contents(fitsAvailableHeight: true)
            ScrollView { contents(fitsAvailableHeight: false) }
                .scrollIndicators(.hidden, axes: .vertical)
                .frame(maxHeight: Self.maximumHeight)
        }
        .frame(maxWidth: Self.maximumWidth, alignment: .topLeading)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .fileExporter(isPresented: $showsExporter, document: exportDocument, contentTypes: [.json],
                      defaultFilename: "\(project.root.name)-abstraction-report.json") { result in
            exportDocument = nil
            if case .failure(let error) = result { exportError = error.localizedDescription }
        } onCancellation: {
            exportDocument = nil
        }
        .alert("Couldn’t export the abstraction report.", isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        ), presenting: exportError) { _ in
            Button("OK", role: .cancel) {}
        } message: { error in
            Text(verbatim: error)
        }
        .task(id: Reload(project: projectReload, manual: reload)) {
            do {
                let report = try await project.loadAbstraction(for: revision)
                try Task.checkCancellation()
                result = .success(report)
            } catch {
                if !Task.isCancelled {
                    result = .failure(error)
                }
            }
        }
    }

    private struct Reload: Equatable {
        let project: Int
        let manual: Int
    }

    private func contents(fitsAvailableHeight: Bool) -> some View {
        PanelLayout(cycles: expansion(of: .cycles), coChanges: expansion(of: .coChanges),
                    repetitions: expansion(of: .repetitions), forwarders: expansion(of: .forwarders),
                    fitsAvailableHeight: fitsAvailableHeight) {
            HStack(alignment: .center) {
                Text("Code Abstraction Quality").font(.headline)
                Spacer()
                Button("Refresh Analysis", systemImage: "arrow.clockwise") { reload += 1 }
                Button("Close", systemImage: "xmark", action: dismiss)
            }
            .buttonStyle(.borderless)
            .labelStyle(.iconOnly)
            switch result {
            case nil:
                ProgressView("Measuring source structure…").controlSize(.small)
            case .failure:
                Text("Couldn’t analyze the project source files.")
            case .success(let report):
                if let graph = report.structure.swiftDependencies {
                    dependencyCycles(for: graph)
                }
                if let pairs = report.coChangeHotspots {
                    warnings("Historical co-change hotspots", items: pairs, section: .coChanges) { pair in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: pair.files.first)
                            Text(verbatim: pair.files.second)
                            coChangeLabel(pair)
                        }
                    }
                }
                warnings("Shared logic candidates", items: report.structure.repetitions, section: .repetitions) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(priority(of: item.priority)).fontWeight(.semibold)
                            if let release = item.release {
                                Text(verbatim: release).foregroundStyle(.secondary)
                            } else if item.scope == .test {
                                Text("Tests").foregroundStyle(.secondary)
                            } else if item.scope == .benchmark {
                                Text("Benchmarks").foregroundStyle(.secondary)
                            }
                        }
                        Text("\(item.matchingStatements) shared statements · \(item.occurrences.count) locations")
                        ForEach(item.occurrences.indices, id: \.self) { index in
                            let occurrence = item.occurrences[index]
                            Text(verbatim: "\(occurrence.path):\(occurrence.startLine)–\(occurrence.endLine)")
                                .foregroundStyle(.secondary)
                        }
                        if let pair = item.strongestCoChange {
                            coChangeLabel(pair)
                        }
                    }
                }
                warnings("Forwarding candidates", items: report.structure.forwarders, section: .forwarders) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(item.name) only forwards to \(item.callee)")
                        Text(verbatim: "\(item.location.path):\(item.location.line)").foregroundStyle(.secondary)
                    }
                }
                Button("Export as JSON") {
                    exportDocument = AbstractionReportDocument(project: project.root.name, revision: revision, report: report)
                    showsExporter = true
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .monospacedDigit()
        .padding(Self.contentPadding)
    }

    private func dependencyCycles(for graph: SwiftDependencyGraph.Report) -> some View {
        warnings("Swift dependency cycles", items: graph.cycles, section: .cycles) { paths in
            VStack(alignment: .leading, spacing: 3) {
                ForEach(paths, id: \.self) { path in
                    Text(verbatim: path)
                }
            }
        }
    }

    private func coChangeLabel(_ pair: AbstractionHistory.CoChange) -> some View {
        Text("Changed together in \(pair.jointCommits) of \(pair.unionCommits) relevant commits")
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func warnings<Item, Row: View>(_ title: LocalizedStringKey, items: [Item],
                                           section: Section, @ViewBuilder row: @escaping (Item) -> Row) -> some View {
        let expanded = expandedSections.contains(section)
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) {
                if expanded { expandedSections.remove(section) } else { expandedSections.insert(section) }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .accessibilityHidden(true)
                Text(title)
                Spacer()
                Text(items.count, format: .number).foregroundStyle(.secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))

        Group {
            if items.isEmpty {
                Text("No candidates found.").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
                    .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(items.indices, id: \.self) { index in
                            if index > 0 { Divider() }
                            row(items[index])
                        }
                    }
                    .font(.caption)
                    .textSelection(.enabled)
                    .padding(.vertical, 4)
                }
                .scrollIndicators(.automatic, axes: .vertical)
                .frame(minHeight: 0, idealHeight: 144, maxHeight: 144)
            }
        }
        .clipped()
        .accessibilityHidden(!expanded)
        .allowsHitTesting(expanded)
        .layoutValue(key: DetailSection.self, value: (section, scrolls: !items.isEmpty))
    }

    private func expansion(of section: Section) -> CGFloat {
        expandedSections.contains(section) ? 1 : 0
    }

    private func priority(of priority: SourceStructure.Repetition.Priority) -> LocalizedStringKey {
        switch priority {
        case .high: "High priority"
        case .medium: "Medium priority"
        case .low: "Low priority"
        }
    }

    nonisolated private enum Section: Hashable {
        case cycles, coChanges, repetitions, forwarders
    }

    nonisolated private enum DetailSection: LayoutValueKey {
        static let defaultValue: (section: Section, scrolls: Bool)? = nil
    }

    @Animatable
    fileprivate struct PanelLayout: Layout {
        var cycles: CGFloat
        var coChanges: CGFloat
        var repetitions: CGFloat
        var forwarders: CGFloat
        let fitsAvailableHeight: Bool

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let maximumWidth = AbstractionScorePanel.maximumWidth - 2 * AbstractionScorePanel.contentPadding
            let width = min(proposal.width ?? maximumWidth, maximumWidth)
            let frames = frames(for: subviews, width: width, height: proposal.height)
            return CGSize(width: width, height: frames.last?.maxY ?? 0)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            let frames = frames(for: subviews, width: bounds.width, height: bounds.height)
            for (view, frame) in zip(subviews, frames) {
                view.place(at: CGPoint(x: bounds.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                           proposal: ProposedViewSize(frame.size))
            }
        }

        private func frames(for subviews: Subviews, width: CGFloat, height: CGFloat?) -> [CGRect] {
            let spacing: CGFloat = 10
            let sizes = subviews.map { view in
                let detail = view[DetailSection.self]
                let progress = expansion(of: detail?.section)
                let naturalHeight = progress > 0 ? view.sizeThatFits(.init(width: width, height: nil)).height : 0
                return (isDetail: detail != nil, scrolls: detail?.scrolls ?? false, height: naturalHeight * progress)
            }
            let fixed = sizes.filter { !$0.isDetail }
            let fixedHeight = fixed.reduce(0) { $0 + $1.height } + CGFloat(max(0, fixed.count - 1)) * spacing
            let captionHeight = sizes.filter { $0.isDetail && !$0.scrolls }.reduce(0) { $0 + $1.height }
            let listHeight = sizes.filter(\.scrolls).reduce(0) { $0 + $1.height }
            let maximumHeight = AbstractionScorePanel.maximumHeight - 2 * AbstractionScorePanel.contentPadding
            let availableHeight = fitsAvailableHeight
                ? max(0, min(height ?? fixedHeight, maximumHeight) - fixedHeight)
                : captionHeight + listHeight
            let captionSpace = min(captionHeight, availableHeight)
            let listSpace = min(listHeight, availableHeight - captionSpace)
            let captionScale = captionHeight > 0 ? captionSpace / captionHeight : 1
            let listScale = listHeight > 0 ? listSpace / listHeight : 1
            var y: CGFloat = 0
            return sizes.enumerated().map { index, size in
                if index > 0 && !size.isDetail { y += spacing }
                let scale = size.scrolls ? listScale : (size.isDetail ? captionScale : 1)
                let height = size.height * scale
                let frame = CGRect(x: 0, y: y, width: width, height: height)
                y += height
                return frame
            }
        }

        private func expansion(of section: Section?) -> CGFloat {
            switch section {
            case .cycles: cycles
            case .coChanges: coChanges
            case .repetitions: repetitions
            case .forwarders: forwarders
            case nil: 1
            }
        }
    }
}
