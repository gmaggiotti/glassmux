import AppKit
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
        /// Most urgent status of its agents (or its own).
        var status: AgentStatus?
        /// Workspace-level report detail, if any.
        var statusDetail: String
        var age: String
        /// Blocked or finished, and not looked at yet: the dot.
        var attention: Attention?
        var agents: [AgentRow]
        /// Estimated cost of its agents, if any have done work.
        var cost: String?

        /// A workspace that is just one agent of the same name: show the
        /// agent inline instead of as a child row.
        var soloAgent: AgentRow? {
            agents.count == 1 && agents[0].name == name ? agents[0] : nil
        }
    }

    struct AgentRow: Identifiable, Equatable {
        var id: PaneID { pane }
        let workspace: WorkspaceID
        let pane: PaneID
        var name: String
        var status: AgentStatus
        var detail: String
        var age: String
        /// "blocked", "done", "idle" …
        var label: String
        var attention: Attention?
        var branch: String?
        var focused: Bool
        var resumes: Bool
        /// Set once the agent has used the model.
        var usage: Usage?
    }

    struct Usage: Equatable {
        var cost: String
        var tokens: String
    }

    enum AgentAction { case reveal, copyBranch, restart, close }

    enum Item: Hashable {
        case workspace(WorkspaceID)
        case agent(WorkspaceID, PaneID)
    }

    var rows: [Row] = []
    var selection: WorkspaceID?

    @ObservationIgnored var onSelect: ((WorkspaceID) -> Void)?
    @ObservationIgnored var onFocusAgent: ((WorkspaceID, PaneID) -> Void)?
    @ObservationIgnored var onAgentAction: ((PaneID, AgentAction) -> Void)?
    @ObservationIgnored var onRename: ((WorkspaceID) -> Void)?
    @ObservationIgnored var onClose: ((WorkspaceID) -> Void)?
    @ObservationIgnored var onNew: (() -> Void)?

    /// The highlighted item: the focused agent row when it has its own row,
    /// else the selected workspace.
    var selectedItem: Item? {
        guard let id = selection, let row = rows.first(where: { $0.id == id }) else { return nil }
        if row.soloAgent == nil, let agent = row.agents.first(where: \.focused) {
            return .agent(id, agent.pane)
        }
        return .workspace(id)
    }
}

struct SidebarView: View {
    let model: SidebarModel

    var body: some View {
        List(
            selection: Binding(
                get: { model.selectedItem },
                set: { item in
                    switch item {
                    case let .workspace(id)?: model.onSelect?(id)
                    case let .agent(ws, pane)?: model.onFocusAgent?(ws, pane)
                    case nil: break
                    }
                }
            )
        ) {
            Section("Workspaces") {
                ForEach(model.rows) { row in
                    WorkspaceRow(row: row)
                        .tag(SidebarModel.Item.workspace(row.id))
                        .contextMenu {
                            Button("Rename…", systemImage: "pencil") { model.onRename?(row.id) }
                            if let solo = row.soloAgent { agentActions(solo) }
                            Divider()
                            Button("Close Workspace", systemImage: "xmark.rectangle") { model.onClose?(row.id) }
                        }
                    if row.soloAgent == nil {
                        ForEach(row.agents) { agent in
                            AgentRowView(agent: agent)
                                .padding(.leading, 18)
                                .tag(SidebarModel.Item.agent(row.id, agent.pane))
                                .contextMenu { agentActions(agent) }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button {
                    model.onNew?()
                } label: {
                    Label("New Workspace", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .help("New Workspace (⌘T)")
                Spacer()
            }
            .padding(10)
        }
    }

    @ViewBuilder
    private func agentActions(_ agent: SidebarModel.AgentRow) -> some View {
        Button("Reveal Worktree in Finder", systemImage: "folder") { model.onAgentAction?(agent.pane, .reveal) }
        if let branch = agent.branch {
            Button("Copy Branch Name (\(branch))", systemImage: "doc.on.doc") {
                model.onAgentAction?(agent.pane, .copyBranch)
            }
        }
        Button(agent.resumes ? "Resume Agent" : "Restart Agent", systemImage: "arrow.clockwise") {
            model.onAgentAction?(agent.pane, .restart)
        }
        Button("Close Agent…", systemImage: "xmark.square") { model.onAgentAction?(agent.pane, .close) }
    }
}

private struct WorkspaceRow: View {
    let row: SidebarModel.Row

    var body: some View {
        if let solo = row.soloAgent {
            AgentRowView(agent: solo, title: row.name, shortcut: row.position, paneCount: row.paneCount)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    // The workspace itself is a shell; its agents get robot rows.
                    StatusIcon(status: nil, isAgent: false)
                    Text(row.name).fontWeight(.medium).lineLimit(1)
                    if let attention = row.attention { AttentionDot(attention: attention) }
                    Spacer(minLength: 4)
                    if row.position < 9 {
                        Text("⌘\(row.position + 1)").font(.caption).foregroundStyle(.tertiary)
                    }
                }
                HStack(spacing: 4) {
                    if !row.statusDetail.isEmpty {
                        Text(row.statusDetail).lineLimit(1)
                    } else {
                        Text(row.detail).lineLimit(1).truncationMode(.head)
                    }
                    if !row.agents.isEmpty {
                        Text("· \(row.agents.count) agent\(row.agents.count == 1 ? "" : "s")")
                        if let cost = row.cost { Text("· \(cost)") }
                    } else if row.paneCount > 1 {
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
}

/// One agent: status icon, name, "status · age", what it's doing, branch.
private struct AgentRowView: View {
    let agent: SidebarModel.AgentRow
    var title: String?
    var shortcut: Int?
    var paneCount = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                StatusIcon(status: agent.status, isAgent: true, attention: agent.attention)
                Text(title ?? agent.name).fontWeight(.medium).lineLimit(1)
                if let attention = agent.attention { AttentionDot(attention: attention) }
                Spacer(minLength: 4)
                Text("\(agent.label) · \(agent.age)")
                    .font(.caption)
                    .foregroundStyle(StatusIcon.labelStyle(agent.status, attention: agent.attention))
            }
            Group {
                if !agent.detail.isEmpty {
                    Text(agent.detail).lineLimit(2).truncationMode(.tail)
                }
                HStack(spacing: 4) {
                    if let branch = agent.branch {
                        Image(systemName: "arrow.triangle.branch")
                        Text(branch).lineLimit(1)
                    }
                    if paneCount > 1 { Text("· \(paneCount) panes") }
                    if let usage = agent.usage {
                        Spacer(minLength: 4)
                        Text(usage.cost).monospacedDigit().lineLimit(1).layoutPriority(1)
                            .help("\(usage.tokens) tokens, estimated cost. ⌥⌘I shows the trace.")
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

/// Orange: blocked on you. Green: finished, and you haven't looked yet.
private struct AttentionDot: View {
    let attention: Attention

    var body: some View {
        Circle().fill(attention == .blocked ? Color.orange : Color.green).frame(width: 7, height: 7)
            .help(attention == .blocked ? "Blocked: needs you" : "Done: you haven't looked yet")
    }
}

/// What a row or pane is: a robot for agents, a terminal for shells. The
/// icon is tinted with the agent's status color (blue working, orange
/// blocked, green done), so it shows what it is and what it's doing.
struct StatusIcon: View {
    let status: AgentStatus?
    let isAgent: Bool
    var attention: Attention? = nil

    var body: some View {
        Group {
            if isAgent {
                // A template asset (Tabler's "robot" icon, MIT), tinted like a symbol.
                Image("Robot").renderingMode(.template).resizable().scaledToFit()
                    .frame(width: 14, height: 14)
            } else {
                Image(systemName: "terminal")
            }
        }
        .foregroundStyle(Self.color(status, attention: attention))
        .frame(width: 16)
        .help(isAgent ? "Agent: \(attention == .done ? "done" : status?.label ?? "starting")" : "Terminal")
    }

    /// Idle is green only while the finished work is unseen; after that
    /// it's quiet, so green keeps meaning "something new to look at".
    static func color(_ status: AgentStatus?, attention: Attention? = nil) -> Color {
        switch status {
        case nil, .starting: .secondary
        case .working: .blue
        case .waiting: .orange
        case .idle: attention == .done ? .green : .secondary
        case .exited: .gray
        }
    }

    /// The "status · age" text: colored when it wants you, else secondary.
    static func labelStyle(_ status: AgentStatus, attention: Attention?) -> AnyShapeStyle {
        if status == .waiting { return AnyShapeStyle(.orange) }
        if attention == .done { return AnyShapeStyle(.green) }
        return AnyShapeStyle(.secondary)
    }
}
