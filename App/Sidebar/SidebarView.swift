import GlassmuxCore
import Observation
import SwiftUI

/// What the sidebar shows. The workspace controller writes it; the view
/// only reads it and reports clicks back.
@MainActor
@Observable
final class SidebarModel {
    struct Row: Identifiable, Equatable {
        let id: WorkspaceID
        var name: String
        /// Focused pane's directory, abbreviated with ~.
        var detail: String
        var paneCount: Int
        var position: Int
    }

    var rows: [Row] = []
    var selection: WorkspaceID?

    @ObservationIgnored var onSelect: ((WorkspaceID) -> Void)?
    @ObservationIgnored var onRename: ((WorkspaceID) -> Void)?
    @ObservationIgnored var onClose: ((WorkspaceID) -> Void)?
    @ObservationIgnored var onNew: (() -> Void)?
}

struct SidebarView: View {
    let model: SidebarModel

    var body: some View {
        List(selection: Binding(
            get: { model.selection },
            set: { if let id = $0 { model.onSelect?(id) } }
        )) {
            Section("Workspaces") {
                ForEach(model.rows) { row in
                    SidebarRow(row: row)
                        .tag(row.id)
                        .contextMenu {
                            Button("Rename…", systemImage: "pencil") { model.onRename?(row.id) }
                            Divider()
                            Button("Close Workspace", systemImage: "xmark.rectangle") { model.onClose?(row.id) }
                        }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button { model.onNew?() } label: {
                    Label("New Workspace", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .help("New Workspace (⌘T)")
                Spacer()
            }
            .padding(10)
        }
    }
}

private struct SidebarRow: View {
    let row: SidebarModel.Row

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "terminal")
                    .foregroundStyle(.secondary)
                Text(row.name)
                    .fontWeight(.medium)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if row.position < 9 {
                    Text("⌘\(row.position + 1)")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            HStack(spacing: 4) {
                Text(row.detail)
                    .lineLimit(1)
                    .truncationMode(.head)
                if row.paneCount > 1 {
                    Text("· \(row.paneCount) panes")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.leading, 22)
        }
        .padding(.vertical, 3)
    }
}
