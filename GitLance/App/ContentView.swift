//
//  ContentView.swift
//  GitLance
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    let workspace: ProjectWorkspace
    @Bindable var quickLook: DiffQuickLook

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var navigatorSelection: ProjectNavigator.Selection?
    @State private var snapshotSelection: SnapshotSelection?
    @State private var importError: GitProject.ImportError?
    @State private var isProjectNavigatorVisible = true
    @State private var historyMode: HistoryMode?
    @State private var history: ProjectHistory?
    @State private var historyReload = 0
    @State private var manualComparison: GitCommitComparison?
    @State private var diff: ComparisonDiff?
    @State private var diffSelection: GitCommitDiff.Selection?
    @State private var lifetime: LifetimeSnapshot?
    @FocusState private var isProjectSidebarFocused: Bool

    private let projectRowHeight: CGFloat = 30
    private let addProjectRowHeight: CGFloat = 24

    var body: some View {
        NavigationSplitView {
            projectSidebar
        } detail: {
            WorkspaceSplitView(isNavigatorVisible: isProjectNavigatorVisible, reduceMotion: reduceMotion) {
                projectNavigator
            } detail: {
                HistorySplitView(preferredHistoryHeight: preferredHistoryHeight) {
                    workspacePreview
                } history: {
                    gitHistoryPane
                }
                .frame(minHeight: minimumHistorySplitHeight)
            }
            .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(.container, edges: .top)
            .toolbar { workspaceToolbar }
        }
        .contentShape(.rect)
        .onDrop(of: [.fileURL], delegate: ProjectFolderDrop(openDirectories: openDroppedDirectories))
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .onChange(of: selectedProjectID) {
            navigatorSelection = nil
            diffSelection = nil
            snapshotSelection = nil
            manualComparison = nil
            if selectedProjectID == nil { historyMode = nil }
        }
        .onChange(of: showsCommitComparison) {
            if !showsCommitComparison {
                manualComparison = nil
                diff = nil
                diffSelection = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            historyReload += 1
        }
        .task(id: HistoryRequest(projectID: selectedProjectID, reload: historyReload)) {
            await loadHistory()
        }
        .task(id: currentSnapshot?.id) {
            await loadSelectedSnapshot()
        }
        .task(id: diffRequest) {
            await loadDiff()
        }
        .task(id: lifetimeRequest) {
            await loadLifetime()
        }
        .alert(isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        ), error: importError) { _ in
            Button("OK", role: .cancel) {}
        } message: { error in
            Text(error.failureReason ?? "")
        }
    }

    @ToolbarContentBuilder
    private var workspaceToolbar: some ToolbarContent {
        ToolbarItem {
            Button("Project Navigator", systemImage: "list.bullet") {
                isProjectNavigatorVisible.toggle()
            }
            .help(isProjectNavigatorVisible ? Text("Hide Project Navigator") : Text("Show Project Navigator"))
        }

        ToolbarSpacer(.fixed)

        ToolbarItem {
            Label {
                Text("History")
            } icon: {
                HistoryModeControl(selection: $historyMode, hasProject: selectedProject != nil)
            }
            .labelStyle(.iconOnly)
        }

        ToolbarSpacer(.fixed)

        ToolbarItem {
            Toggle("Diff Quick Look", systemImage: "pill", isOn: $quickLook.isPresented)
                .toggleStyle(.button)
                .buttonBorderShape(.capsule)
                .tint(quickLook.isPresented ? Color.accentColor : nil)
                .help(quickLook.isPresented ? Text("Hide Diff Quick Look") : Text("Show Diff Quick Look"))
        }
    }

    private var workspacePreview: some View {
        filePreview
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if historyMode == .codeLifetime {
                    VStack(alignment: .leading, spacing: 0) {
                        Divider()
                        Text("The more prominent the blue highlight, the more often that code has changed.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                    }
                    .background(.bar)
                }
            }
            .background(Color(nsColor: .textBackgroundColor), ignoresSafeAreaEdges: .top)
            .overlay(alignment: .topTrailing) {
                if historyMode == .abstraction, let project = selectedProject {
                    let revision = GitRevision(commitID: currentSnapshot?.id.commitID)
                    AbstractionScorePanel(project: project, revision: revision,
                                          projectReload: revision == .workingTree ? historyReload : 0) {
                        historyMode = nil
                    }
                    .id(revision)
                    .id(project.id)
                    .padding(12)
                }
            }
    }

    private var projects: [GitProject] { workspace.projects }
    private var selectedProjectID: URL? { workspace.selectedProjectID }
    private var selectedProject: GitProject? { workspace.selectedProject }
    private var showsCommitComparison: Bool { historyMode == .compare }

    private var currentSnapshot: SnapshotSelection? {
        guard snapshotSelection?.id.projectID == selectedProjectID else { return nil }
        return snapshotSelection
    }

    private var currentHistory: Result<GitCommitGraph, GitCommitGraph.LoadError>? {
        history?.projectID == selectedProjectID ? history?.result : nil
    }

    private var preferredHistoryHeight: CGFloat? {
        guard case .success(let graph) = currentHistory else { return nil }
        return GitCommitGraphScrollView.fittingHeight(for: graph)
    }

    private var comparison: GitCommitComparison? {
        guard showsCommitComparison, case .success(let graph) = currentHistory else { return nil }
        if let manualComparison, let resolved = graph.comparison(between: manualComparison.base, and: manualComparison.target) {
            return resolved
        }
        return graph.defaultComparison(selectedCommitID: currentSnapshot?.id.commitID)
    }

    private var diffRequest: ComparisonDiff.Request? {
        guard let projectID = selectedProjectID, let comparison else { return nil }
        return .init(projectID: projectID, comparison: comparison, reload: comparison.includesWorkingTree ? historyReload : 0)
    }

    private var currentDiff: Result<GitCommitDiff.Changes, Error>? {
        diff?.request == diffRequest ? diff?.result : nil
    }

    private var navigatorChanges: GitCommitDiff.Changes? {
        guard case .success(let changes) = currentDiff else { return nil }
        return changes
    }

    private var lifetimeRequest: LifetimeSnapshot.Request? {
        guard historyMode == .codeLifetime, let projectID = selectedProjectID else { return nil }
        let revision = GitRevision(commitID: currentSnapshot?.id.commitID)
        return .init(projectID: projectID, revision: revision, reload: revision == .workingTree ? historyReload : 0)
    }

    private var currentLifetime: CodeLifetime? {
        lifetime?.request == lifetimeRequest ? lifetime?.result : nil
    }

    private var navigatorRoot: ProjectNavigatorItem? {
        if let snapshot = currentSnapshot {
            guard case .loaded(let root) = snapshot.state else { return nil }
            return root
        }
        return selectedProject?.root
    }

    private var projectNavigator: some View {
        VStack(spacing: 0) {
            navigatorContents
            if !showsCommitComparison, let snapshot = currentSnapshot {
                Divider()
                HStack {
                    let shortID = String(snapshot.id.commitID.prefix(8))
                    Text("Commit \(shortID)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Working Tree", systemImage: "arrow.uturn.backward") {
                        selectCommit(nil, in: snapshot.id.projectID)
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help("Return to the working tree")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
        }
    }

    @ViewBuilder
    private var navigatorContents: some View {
        if let snapshot = currentSnapshot {
            switch snapshot.state {
            case .loading:
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Loading Commit Files")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loaded(let root):
                navigator(root: root)
            case .unreadable:
                Text("Couldn’t read this commit’s files.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if let project = selectedProject {
            navigator(root: project.root)
        } else {
            Color.clear
        }
    }

    private func navigator(root: ProjectNavigatorItem) -> some View {
        ProjectNavigator(root: root, selection: $navigatorSelection, changes: navigatorChanges,
                         comparisonSelection: showsCommitComparison ? $diffSelection : nil, lifetime: currentLifetime?.paths)
    }

    private var gitHistoryPane: some View {
        Group {
            if let project = selectedProject {
                GitCommitGraphPane(
                    history: currentHistory,
                    selectedCommitID: currentSnapshot?.id.commitID,
                    comparison: comparison,
                    selectCommit: { selectCommit($0, in: project.id) },
                    changeComparison: { updated in
                        guard selectedProjectID == project.id, showsCommitComparison else { return }
                        manualComparison = updated
                    }
                )
                .id(project.id)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
    }

    private func selectCommit(_ commitID: String?, in projectID: URL) {
        guard selectedProjectID == projectID else { return }
        manualComparison = nil
        guard currentSnapshot?.id.commitID != commitID else { return }
        navigatorSelection = nil
        diffSelection = nil
        snapshotSelection = commitID.map {
            SnapshotSelection(id: .init(projectID: projectID, commitID: $0))
        }
    }

    private func loadHistory() async {
        guard let project = selectedProject else { return }
        let result = await project.loadCommitGraph()
        guard !Task.isCancelled, selectedProjectID == project.id else { return }
        history = ProjectHistory(projectID: project.id, result: result)
    }

    private func loadDiff() async {
        guard let request = diffRequest, let project = selectedProject else { return }
        let result: Result<GitCommitDiff.Changes, Error>
        do {
            result = .success(try await project.loadChanges(for: request.comparison))
        } catch {
            result = .failure(error)
        }
        guard !Task.isCancelled, diffRequest == request else { return }
        let changes = try? result.get()
        if let diffSelection, let navigatorRoot, navigatorRoot.item(at: diffSelection) == nil,
           changes?.lineCounts(for: diffSelection) == nil {
            self.diffSelection = nil
        }
        diff = ComparisonDiff(request: request, result: result)
    }

    private func loadSelectedSnapshot() async {
        guard let id = currentSnapshot?.id, let project = selectedProject else { return }
        let state: SnapshotSelection.State
        do {
            state = .loaded(try await project.loadSnapshot(commitID: id.commitID))
        } catch {
            state = .unreadable
        }
        guard !Task.isCancelled, currentSnapshot?.id == id else { return }
        snapshotSelection?.state = state
    }

    private func loadLifetime() async {
        guard let request = lifetimeRequest, let project = selectedProject else { return }
        if lifetime?.request == request { return }
        guard let result = try? await project.loadCodeLifetime(for: request.revision),
              !Task.isCancelled, lifetimeRequest == request else { return }
        lifetime = LifetimeSnapshot(request: request, result: result)
    }

    private var projectSidebar: some View {
        ScrollViewReader { scroll in
            List {
                ForEach(projects) { project in
                    let isSelected = selectedProjectID == project.id
                    Button {
                        isProjectSidebarFocused = true
                        workspace.selectProject(project.id)
                    } label: {
                        Label {
                            Text(project.root.name)
                                .foregroundStyle(isSelected ? Color.white : Color.primary)
                        } icon: {
                            Image(systemName: "folder")
                                .symbolRenderingMode(.monochrome)
                                .foregroundStyle(isSelected ? Color.white : Color.accentColor)
                        }
                            .modifier(ProjectSidebarRow(alignment: .leading, height: projectRowHeight,
                                                        fill: isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear)))
                    }
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .help(project.id.path)
                    .id(project.id)
                    .listRowInsets(.horizontal, 0)
                }
                addProjectRow
            }
            .listStyle(.sidebar)
            .buttonStyle(.plain)
            .focusable()
            .focused($isProjectSidebarFocused)
            .focusEffectDisabled()
            .onDeleteCommand(perform: closeSelectedProject)
            .onMoveCommand(perform: moveProjectSelection)
            .onChange(of: selectedProjectID, initial: true) {
                if let selectedProjectID { scroll.scrollTo(selectedProjectID) }
            }
        }
        .navigationSplitViewColumnWidth(min: 160, ideal: 220, max: 320)
    }

    private var addProjectRow: some View {
        Button(action: addProject) {
            Image(systemName: "plus")
                .modifier(ProjectSidebarRow(alignment: .center, height: addProjectRowHeight,
                                            fill: AnyShapeStyle(.quaternary)))
        }
        .padding(.top, projects.isEmpty ? 0 : 8)
        .listRowInsets(.horizontal, 0)
        .accessibilityLabel("Add Git Project")
        .help("Add Git Project")
    }

    private func moveProjectSelection(_ direction: MoveCommandDirection) {
        let current = projects.firstIndex { $0.id == selectedProjectID }
        let next: Int
        switch direction {
        case .up: next = (current ?? projects.count) - 1
        case .down: next = (current ?? -1) + 1
        default: return
        }
        if projects.indices.contains(next) { workspace.selectProject(projects[next].id) }
    }

    private func addProject() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.prompt = String(localized: "Add Project")
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        openProject(directory, alreadyAccessing: true)
    }

    private func openDroppedDirectories(_ directories: [URL]) {
        for directory in directories {
            openProject(directory)
        }
    }

    private func openProject(_ directory: URL, alreadyAccessing: Bool = false) {
        do {
            try workspace.openProject(directory, alreadyAccessing: alreadyAccessing)
        } catch {
            importError = (error as? GitProject.ImportError) ?? .unreadable(directory.lastPathComponent)
        }
    }

    private func closeSelectedProject() {
        guard selectedProjectID != nil else { return }
        navigatorSelection = nil
        workspace.closeSelectedProject()
    }

    @ViewBuilder
    private var filePreview: some View {
        if projects.isEmpty {
            openProjectPrompt
        } else if showsCommitComparison, let project = selectedProject {
            if let request = diffRequest {
                GitCommitDiffPreview(
                    project: project,
                    comparison: request.comparison,
                    changes: currentDiff,
                    selection: $diffSelection,
                    navigatorRoot: navigatorRoot
                )
                .id(request)
            } else if case .success = currentHistory {
                Text("Two nodes are needed to show a comparison.")
                    .foregroundStyle(.secondary)
            }
        } else if let selection = navigatorSelection, let file = selection.item.file, let project = selectedProject {
            FilePreview(file: file, name: selection.item.name, project: project,
                        reload: currentSnapshot == nil ? historyReload : 0,
                        lifetime: currentLifetime.map { .init(commitID: $0.commitID, path: selection.path) })
                .id(ObjectIdentifier(selection.item))
        } else {
            Color.clear
        }
    }

    private var openProjectPrompt: some View {
        HStack(spacing: 12) {
            Text("Open a Project to Browse")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button(action: addProject) {
                Image(systemName: "plus")
                    .foregroundStyle(.tint)
                    .padding(4)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Open Git Project")
            .help("Open Git Project")
        }
        .font(.system(size: 26, weight: .medium))
        .padding(.horizontal, 12)
    }

    private struct HistoryRequest: Equatable {
        let projectID: URL?
        let reload: Int
    }

    private struct ProjectHistory {
        let projectID: URL
        let result: Result<GitCommitGraph, GitCommitGraph.LoadError>
    }

    private struct ComparisonDiff {
        struct Request: Hashable {
            let projectID: URL
            let comparison: GitCommitComparison
            let reload: Int
        }

        let request: Request
        let result: Result<GitCommitDiff.Changes, Error>
    }

    private struct LifetimeSnapshot {
        struct Request: Hashable {
            let projectID: URL
            let revision: GitRevision
            let reload: Int
        }

        let request: Request
        let result: CodeLifetime
    }

    private struct SnapshotSelection {
        struct ID: Equatable {
            let projectID: URL
            let commitID: String
        }

        enum State {
            case loading
            case loaded(ProjectNavigatorItem)
            case unreadable
        }

        let id: ID
        var state: State = .loading
    }
}

private enum HistoryMode: Int, CaseIterable {
    case codeLifetime, compare, abstraction

    var title: String {
        switch self {
        case .codeLifetime: String(localized: "Code Lifetime")
        case .compare: String(localized: "Compare Commits")
        case .abstraction: String(localized: "Code Abstraction Quality")
        }
    }

    var symbolName: String {
        switch self {
        case .codeLifetime: "waveform.path.ecg"
        case .compare: "plusminus"
        case .abstraction: "list.clipboard"
        }
    }
}

private struct HistoryModeControl: NSViewRepresentable {
    @Binding var selection: HistoryMode?
    let hasProject: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.segmentCount = HistoryMode.allCases.count
        control.trackingMode = .selectAny
        control.selectedSegmentBezelColor = NSColor(named: "AccentColor") ?? .controlAccentColor
        control.target = context.coordinator
        control.action = #selector(Coordinator.changeSelection(_:))
        for mode in HistoryMode.allCases {
            let title = mode.title
            control.setImage(NSImage(systemSymbolName: mode.symbolName, accessibilityDescription: title),
                             forSegment: mode.rawValue)
            control.setToolTip(title, forSegment: mode.rawValue)
            control.setWidth(36, forSegment: mode.rawValue)
        }
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.selection = $selection
        for mode in HistoryMode.allCases {
            control.setSelected(selection == mode, forSegment: mode.rawValue)
            control.setEnabled(hasProject, forSegment: mode.rawValue)
        }
    }

    final class Coordinator: NSObject {
        var selection: Binding<HistoryMode?>?

        @objc func changeSelection(_ control: NSSegmentedControl) {
            guard let selection else { return }
            let next = HistoryMode.allCases.first {
                $0 != selection.wrappedValue && control.isSelected(forSegment: $0.rawValue)
            }
            for mode in HistoryMode.allCases {
                control.setSelected(mode == next, forSegment: mode.rawValue)
            }
            selection.wrappedValue = next
        }
    }
}

private struct ProjectFolderDrop: DropDelegate {
    let openDirectories: ([URL]) -> Void

    private static let readingOptions: [NSPasteboard.ReadingOptionKey: Any] = [
        .urlReadingFileURLsOnly: true,
        .urlReadingContentsConformToTypes: [UTType.directory.identifier]
    ]

    func validateDrop(info: DropInfo) -> Bool {
        NSPasteboard(name: .drag).canReadObject(forClasses: [NSURL.self], options: Self.readingOptions)
    }

    func performDrop(info: DropInfo) -> Bool {
        let directories = NSPasteboard(name: .drag)
            .readObjects(forClasses: [NSURL.self], options: Self.readingOptions) as? [URL] ?? []
        guard !directories.isEmpty else { return false }
        openDirectories(directories)
        return true
    }
}

private struct ProjectSidebarRow: ViewModifier {
    let alignment: Alignment
    let height: CGFloat
    let fill: AnyShapeStyle

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: height, alignment: alignment)
            .background(fill, in: .rect(cornerRadius: 8))
            .contentShape(.rect)
    }
}

#Preview("Project Navigator") {
    ProjectNavigator(root: ProjectNavigatorSample.root, selection: .constant(nil))
}
