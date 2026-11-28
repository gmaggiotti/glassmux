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
        var status: AgentStatus?
        var statusDetail: String
        /// Time since the status changed ("3m").
        var age: String
        var needsAttention: Bool
        var branch: String?
        var agent: String?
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
                StatusIcon(status: row.status, isAgent: row.agent != nil)
                Text(row.name)
                    .fontWeight(.medium)
                    .lineLimit(1)
                if row.needsAttention {
                    Circle().fill(.orange).frame(width: 7, height: 7)
                        .help("Waiting for you")
                }
                Spacer(minLength: 4)
                if let status = row.status {
                    Text("\(status.rawValue) · \(row.age)")
                        .font(.caption)
                        .foregroundStyle(status == .waiting ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                } else if row.position < 9 {
                    Text("⌘\(row.position + 1)")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            Group {
                if row.status != nil, !row.statusDetail.isEmpty {
                    Text(row.statusDetail)
                        .lineLimit(2)
                        .truncationMode(.tail)
                }
                HStack(spacing: 4) {
                    if let branch = row.branch {
                        Image(systemName: "arrow.triangle.branch")
                        Text(branch).lineLimit(1)
                    } else {
                        Text(row.detail)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                    if row.paneCount > 1 {
                        Text("· \(row.paneCount) panes")
                    }
                }
                .foregroundStyle(.tertiary)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.leading, 22)
        }
        .padding(.vertical, 3)
    }
}

/// Terminal icon for shells; a colored status symbol for agents.
private struct StatusIcon: View {
    let status: AgentStatus?
    let isAgent: Bool

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(color)
            .frame(width: 16)
            .help(status?.rawValue ?? "shell")
    }

    private var symbol: String {
        switch status {
        case nil: isAgent ? "sparkles" : "terminal"
        case .starting: "hourglass"
        case .working: "bolt.fill"
        case .waiting: "exclamationmark.bubble.fill"
        case .idle: "checkmark.circle.fill"
        case .exited: "stop.circle"
        }
    }

    private var color: Color {
        switch status {
        case nil: .secondary
        case .starting: .secondary
        case .working: .blue
        case .waiting: .orange
        case .idle: .green
        case .exited: .gray
        }
    }
}
