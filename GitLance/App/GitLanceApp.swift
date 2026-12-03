//
//  GitLanceApp.swift
//  GitLance
//

import SwiftUI

@main
struct GitLanceApp: App {
    @State private var workspace = ProjectWorkspace()
    @State private var quickLook = DiffQuickLook()

    var body: some Scene {
        WindowGroup {
            ContentView(workspace: workspace, quickLook: quickLook)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .windowToolbarLabelStyle(fixed: .iconOnly)
        .onChange(of: workspace.projects.map(\.id), initial: true) {
            quickLook.trackProjects(workspace.projects)
        }
    }
}
