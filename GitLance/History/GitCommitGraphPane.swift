import AppKit
import SwiftUI

struct GitCommitGraphPane: View {
    let history: Result<GitCommitGraph, GitCommitGraph.LoadError>?
    let selectedCommitID: String?
    let comparison: GitCommitComparison?
    let selectCommit: (String?) -> Void
    let changeComparison: (GitCommitComparison) -> Void
    @State private var columnWidth = GitCommitGraphScrollView.defaultColumnWidth

    var body: some View {
        Group {
            switch history {
            case .success(let graph):
                GitCommitGraphViewport(
                    graph: graph,
                    selectedCommitID: selectedCommitID,
                    columnWidth: $columnWidth,
                    comparison: comparison,
                    selectCommit: selectCommit,
                    changeComparison: changeComparison
                )
            case .failure(let error):
                status(Text(error.localizedDescription))
            case nil:
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Loading Git History")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func status(_ message: Text) -> some View {
        message
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
    }
}
