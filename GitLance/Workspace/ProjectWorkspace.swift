import Foundation
import Observation

@Observable
final class ProjectWorkspace {
    private static let sessionKey = "openProjectSession"

    private let defaults: UserDefaults
    private var entries: [Entry] = []
    private(set) var selectedProjectID: URL?

    var projects: [GitProject] { entries.map(\.project) }

    var selectedProject: GitProject? {
        entries.first { $0.project.id == selectedProjectID }?.project
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        guard let data = defaults.data(forKey: Self.sessionKey),
              var session = try? PropertyListDecoder().decode(Session.self, from: data) else { return }

        var refreshedBookmarks = false
        for (index, bookmark) in session.bookmarks.enumerated() {
            var isStale = false
            guard let directory = try? URL(resolvingBookmarkData: bookmark,
                                           options: [.withSecurityScope, .withoutUI, .withoutMounting],
                                           bookmarkDataIsStale: &isStale) else { continue }
            let access = GitProject.DirectoryAccess(directory)
            let id = GitProject.identifier(for: directory)
            if entries.contains(where: { $0.project.id == id }) {
                if index == session.selectedIndex { selectedProjectID = id }
                continue
            }
            guard let project = try? GitProject(directoryAccess: access, id: id) else { continue }

            if isStale, let renewedBookmark = try? access.bookmark() {
                session.bookmarks[index] = renewedBookmark
                refreshedBookmarks = true
            }
            entries.append(Entry(project: project, bookmark: session.bookmarks[index]))
            if index == session.selectedIndex { selectedProjectID = id }
        }
        selectedProjectID = selectedProjectID ?? entries.first?.project.id
        if refreshedBookmarks { save(session) }
    }

    func openProject(_ directory: URL, alreadyAccessing: Bool) throws {
        let access = GitProject.DirectoryAccess(directory, alreadyAccessing: alreadyAccessing)
        let id = GitProject.identifier(for: directory)
        if entries.contains(where: { $0.project.id == id }) {
            selectProject(id)
            return
        }

        let project = try GitProject(directoryAccess: access, id: id)
        let bookmark = try? access.bookmark()
        entries.append(Entry(project: project, bookmark: bookmark))
        selectProject(id)
        if bookmark == nil { throw GitProject.ImportError.cannotRemember(project.root.name) }
    }

    func selectProject(_ id: URL?) {
        guard selectedProjectID != id else { return }
        selectedProjectID = id

        var bookmarks: [Data] = []
        var selectedIndex: Int?
        for entry in entries {
            guard let bookmark = entry.bookmark else { continue }
            if entry.project.id == id { selectedIndex = bookmarks.count }
            bookmarks.append(bookmark)
        }
        save(Session(bookmarks: bookmarks, selectedIndex: selectedIndex))
    }

    func closeSelectedProject() {
        guard let index = entries.firstIndex(where: { $0.project.id == selectedProjectID }) else { return }
        entries.remove(at: index)
        let nextID = entries.isEmpty ? nil : entries[min(index, entries.count - 1)].project.id
        selectProject(nextID)
    }

    private func save(_ session: Session) {
        if let data = try? PropertyListEncoder().encode(session) {
            defaults.set(data, forKey: Self.sessionKey)
        }
    }

    private struct Entry {
        let project: GitProject
        let bookmark: Data?
    }

    private struct Session: Codable {
        var bookmarks: [Data]
        let selectedIndex: Int?
    }
}
