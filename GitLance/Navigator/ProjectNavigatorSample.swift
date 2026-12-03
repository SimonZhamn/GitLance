enum ProjectNavigatorSample {
    static let selectedFile = ProjectNavigatorItem("ElevationChart.swift")

    static let root = ProjectNavigatorItem("TrailNotes", [
        .init("App", [
            .init("TrailNotesApp.swift"),
            .init("WorkspaceView.swift"),
        ]),
        .init("Features", [
            .init("Routes", [
                .init("RouteCanvas.swift"),
                .init("RoutePicker.swift"),
                selectedFile,
                .init("TrailSegmentAccessibilityAnnotation.swift"),
            ]),
            .init("Journal", [
                .init("EntryEditor.swift"),
                .init("EntryList.swift"),
                .init("PhotoAttachmentView.swift"),
            ]),
        ]),
        .init("Services", [
            .init("LocationService.swift"),
            .init("RouteArchive.swift"),
            .init("SearchIndex.swift"),
        ]),
        .init("Resources", [
            .init("Assets.xcassets"),
            .init("SampleRoutes.json"),
        ]),
        .init("Tests", [
            .init("RouteArchiveTests.swift"),
            .init("SearchIndexTests.swift"),
        ]),
        .init("README.md"),
    ])
}
