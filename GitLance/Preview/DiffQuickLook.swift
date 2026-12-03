import AppKit
import SwiftUI

enum FloatingLabelStyle {
    static let background = NSColor.windowBackgroundColor
    static let border = NSColor.separatorColor
    static let borderWidth: CGFloat = 1
}

@Observable
final class DiffQuickLook {
    private static let changesKey = "diffQuickLookChanges"

    var isPresented = true {
        didSet {
            guard isPresented != oldValue else { return }
            updatePanel()
        }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let summary = Summary()
    @ObservationIgnored private var monitoring: [URL: Task<Void, Never>] = [:]
    @ObservationIgnored private var changes: [Change]
    @ObservationIgnored private var captureSequence: Int
    @ObservationIgnored private var panel: NSPanel?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        changes = defaults.data(forKey: Self.changesKey).flatMap {
            try? PropertyListDecoder().decode([Change].self, from: $0)
        } ?? []
        let latest = changes.max { $0.sequence < $1.sequence }
        captureSequence = latest?.sequence ?? 0
        summary.change = latest
    }

    func trackProjects(_ projects: [GitProject]) {
        let openProjectIDs = Set(projects.map(\.id))
        for id in Set(monitoring.keys).subtracting(openProjectIDs) {
            monitoring.removeValue(forKey: id)?.cancel()
        }
        let openChanges = changes.filter { openProjectIDs.contains($0.projectID) }
        if openChanges.count != changes.count {
            changes = openChanges
            saveChanges()
        }
        for project in projects where monitoring[project.id] == nil {
            startTracking(project)
        }
        updatePanel()
    }

    private func nextCaptureSequence() -> Int {
        captureSequence += 1
        return captureSequence
    }

    private func saveChanges() {
        summary.change = changes.max { $0.sequence < $1.sequence }
        if changes.isEmpty {
            defaults.removeObject(forKey: Self.changesKey)
        } else if let data = try? PropertyListEncoder().encode(changes) {
            defaults.set(data, forKey: Self.changesKey)
        }
    }

    private func startTracking(_ project: GitProject) {
        monitoring[project.id] = Task { [weak self] in
            let events = GitWorkingTreeEvents(directory: project.id)
            var snapshot: GitWorkingTreeSnapshot?

            @MainActor func refresh() async {
                guard let sequence = self?.nextCaptureSequence() else { return }
                guard let updated = try? await project.captureWorkingTree(replacing: snapshot), !Task.isCancelled else { return }
                snapshot = updated.snapshot
                guard let counts = updated.changes, let self else { return }
                self.changes.removeAll { $0.projectID == project.id }
                self.changes.append(Change(projectID: project.id, projectName: project.root.name, counts: counts, sequence: sequence))
                self.saveChanges()
            }

            await refresh()
            if let events {
                defer { withExtendedLifetime(events) {} }
                for await _ in events.changes { await refresh() }
            } else {
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(2)) } catch { break }
                    await refresh()
                }
            }
        }
    }

    private func updatePanel() {
        guard isPresented else {
            panel?.orderOut(nil)
            return
        }

        let panel = self.panel ?? makePanel()
        self.panel = panel
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    private func makePanel() -> NSPanel {
        let contentRect = NSRect(x: 0, y: 0, width: 256, height: 56)
        let hostingView = NSHostingView(rootView: Pill(summary: summary) { [weak self] in self?.isPresented = false })
        hostingView.sizingOptions = []

        let panel = NSPanel(contentRect: contentRect,
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovable = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = hostingView
        if let frame = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: frame.maxX - panel.frame.width - 20, y: frame.minY + 20))
        }
        return panel
    }

    fileprivate struct Change: Codable {
        let projectID: URL
        let projectName: String
        let counts: GitCommitDiff.LineCounts
        let sequence: Int
    }

    @Observable
    fileprivate final class Summary {
        var change: Change?
    }

    private struct Pill: View {
        let summary: Summary
        let close: () -> Void

        var body: some View {
            HStack(spacing: 6) {
                if let change = summary.change {
                    Text(verbatim: "\(change.projectName):")
                        .lineLimit(1)
                        .help(Text(verbatim: change.projectName))
                    HStack(spacing: 6) {
                        Text(verbatim: "+\(change.counts.added)")
                            .foregroundStyle(Color(nsColor: .systemGreen))
                        Text(verbatim: "-\(change.counts.deleted)")
                            .foregroundStyle(Color(nsColor: .systemRed))
                    }
                    .monospacedDigit()
                    .fixedSize()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("Added \(change.counts.added) lines, removed \(change.counts.deleted) lines"))
                } else {
                    Text("No Changes Yet")
                }
            }
            .font(.callout.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.leading, 36)
            .padding(.trailing, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: FloatingLabelStyle.background), in: .capsule)
            .overlay {
                Capsule()
                    .strokeBorder(Color(nsColor: FloatingLabelStyle.border), lineWidth: FloatingLabelStyle.borderWidth)
                    .allowsHitTesting(false)
            }
            .contentShape(.capsule)
            .gesture(WindowDragGesture())
            .overlay(alignment: .leading) {
                Button("Close Diff Quick Look", systemImage: "xmark.circle.fill", action: close)
                    .labelStyle(.iconOnly)
                    .buttonStyle(CloseButtonStyle())
                    .padding(.leading, 2)
            }
            .allowsWindowActivationEvents(true)
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
        }
    }

    private struct CloseButtonStyle: ButtonStyle {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered = false

        func makeBody(configuration: Configuration) -> some View {
            let scale = HoverPressScale.value(isHovered: isHovered, isPressed: configuration.isPressed)
            configuration.label
                .font(.system(size: 13))
                .foregroundStyle(Color(nsColor: .systemGray))
                .scaleEffect(scale)
                .animation(reduceMotion ? nil : HoverPressScale.animation, value: scale)
                .frame(width: 32, height: 32)
                .contentShape(.circle)
                .onHover { isHovered = $0 }
        }
    }
}
