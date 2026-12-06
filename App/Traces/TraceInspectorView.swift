import AppKit
import GlassmuxCore
import Observation
import SwiftUI

/// What the trace inspector shows: the focused agent of the selected
/// workspace (or its first agent when a plain shell pane has focus).
@MainActor
@Observable
final class TraceInspectorModel {
    enum Content: Equatable {
        case noAgent
        case notClaude(name: String, command: String)
        case agent(name: String, trace: AgentTrace?)
    }

    var content: Content = .noAgent
    @ObservationIgnored var onAppear: (() -> Void)?
}

struct TraceInspectorView: View {
    let model: TraceInspectorModel

    var body: some View {
        Group {
            switch model.content {
            case .noAgent:
                ContentUnavailableView {
                    Label("No agent here", systemImage: "chart.bar.xaxis")
                } description: {
                    Text(
                        "Start one with File → New Agent… (⇧⌘A). Its prompts, tool calls, tokens and cost show up here."
                    )
                }
            case let .notClaude(name, command):
                ContentUnavailableView {
                    Label(name, systemImage: "sparkles")
                } description: {
                    Text(
                        "Traces come from Claude Code's and Codex's transcripts. “\(command)” doesn't write any glassmux can read yet."
                    )
                }
            case let .agent(name, nil):
                ContentUnavailableView {
                    Label(name, systemImage: "sparkles")
                } description: {
                    Text("No activity yet. Prompts and tool calls appear here as the agent works.")
                }
            case let .agent(name, trace?):
                TraceDetail(name: name, trace: trace)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { model.onAppear?() }
    }
}

private struct TraceDetail: View {
    let name: String
    let trace: AgentTrace
    /// Long agent runs can have thousands of turns; the newest matter.
    private static let turnLimit = 200

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                header
                totals
                TokenBreakdown(usage: trace.usage)
                if trace.byModel.count > 1 { models }
                footnote
                Divider()
                Text("Timeline").font(.headline)
                let turns = Array(trace.turns.suffix(Self.turnLimit).reversed())
                ForEach(Array(turns.enumerated()), id: \.element.id) { index, turn in
                    TurnView(turn: turn, initiallyExpanded: index == 0)
                }
                if trace.turns.count > Self.turnLimit {
                    Text("Showing the latest \(Self.turnLimit) of \(trace.turns.count) turns.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(14)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(name, systemImage: "sparkles").font(.headline)
            Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
    }

    private var subtitle: String {
        let models = trace.byModel.map(\.model).joined(separator: ", ")
        let sessions = "\(trace.sessions) session\(trace.sessions == 1 ? "" : "s")"
        return models.isEmpty ? sessions : "\(models) · \(sessions)"
    }

    private var totals: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                Stat(
                    title: "Cost", value: trace.costIsUnknown ? "—" : TraceFormat.cost(trace.cost),
                    symbol: "dollarsign.circle")
                Stat(title: "Tokens", value: TraceFormat.tokens(trace.usage.total), symbol: "number")
            }
            GridRow {
                Stat(title: "Prompts", value: "\(trace.prompts)", symbol: "text.bubble")
                Stat(
                    title: "Tool calls", value: "\(trace.toolCalls)", symbol: "wrench.and.screwdriver",
                    note: trace.failedTools > 0 ? "\(trace.failedTools) failed" : nil)
            }
        }
    }

    private var models: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("By model").font(.subheadline).fontWeight(.medium)
            ForEach(trace.byModel) { m in
                HStack {
                    Text(m.model).lineLimit(1)
                    Spacer()
                    Text("\(TraceFormat.tokens(m.usage.total)) · \(TraceFormat.cost(m.cost))")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.caption)
            }
        }
    }

    private var footnote: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(
                "Estimated at Anthropic list prices (\(Pricing.builtInAsOf))\(trace.usesReportedCost ? ", or Claude Code's own total where it's higher" : ""). Subscription plans aren't billed per token."
            )
            if !trace.unpricedModels.isEmpty {
                Text(
                    "No price for \(trace.unpricedModels.joined(separator: ", ")); its tokens are counted but not its cost. Add it to ~/.glassmux/pricing.json."
                )
                .foregroundStyle(.orange)
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct Stat: View {
    let title: String
    let value: String
    let symbol: String
    var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: symbol).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3).fontWeight(.semibold).monospacedDigit()
            // Always takes the line, so tiles in a row stay the same height.
            Text(note ?? " ").font(.caption2).foregroundStyle(.red)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// Where the tokens went. Cache reads usually dominate an agent's prompt,
/// which is the healthy case: they're the cheap kind.
private struct TokenBreakdown: View {
    let usage: TokenUsage

    var body: some View {
        let rows: [(String, Int, Color)] = [
            ("Cache read", usage.cacheRead, .green),
            ("Cache write", usage.cacheWrite, .blue),
            ("Input", usage.input, .purple),
            ("Output", usage.output, .orange),
        ]
        let total = max(usage.total, 1)
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                HStack(spacing: 1) {
                    ForEach(rows, id: \.0) { row in
                        if row.1 > 0 {
                            row.2.frame(width: max(2, geo.size.width * CGFloat(row.1) / CGFloat(total)))
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 3))
            }
            .frame(height: 8)
            ForEach(rows, id: \.0) { row in
                HStack(spacing: 6) {
                    Circle().fill(row.2).frame(width: 7, height: 7)
                    Text(row.0)
                    Spacer()
                    Text(TraceFormat.tokens(row.1)).monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.caption)
            }
        }
    }
}

private struct TurnView: View {
    let turn: Turn
    @State private var expanded: Bool

    init(turn: Turn, initiallyExpanded: Bool) {
        self.turn = turn
        _expanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(turn.tools) { ToolRow(tool: $0) }
                if !turn.reply.isEmpty {
                    Text(turn.reply)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .padding(.top, 2)
                }
            }
            .padding(.top, 4)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(turn.prompt.isEmpty ? "(continued session)" : turn.prompt)
                    .font(.callout)
                    .foregroundStyle(turn.prompt.isEmpty ? .secondary : .primary)
                    .lineLimit(3)
                Text(meta)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() } }
        }
        .contextMenu {
            if !turn.prompt.isEmpty {
                Button("Copy Prompt", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(turn.prompt, forType: .string)
                }
            }
        }
    }

    private var meta: String {
        var parts: [String] = []
        if let start = turn.start { parts.append(start.formatted(date: .omitted, time: .shortened)) }
        parts.append(TraceFormat.cost(turn.cost))
        parts.append("\(TraceFormat.tokens(turn.usage.total)) tok")
        parts.append("\(turn.tools.count) tool\(turn.tools.count == 1 ? "" : "s")")
        if turn.failedTools > 0 { parts.append("\(turn.failedTools) failed") }
        if turn.subagents > 0 { parts.append("\(turn.subagents) subagent\(turn.subagents == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }
}

private struct ToolRow: View {
    let tool: ToolCall

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: tool.failed == true ? "xmark.octagon.fill" : Self.symbol(tool.name))
                .foregroundStyle(tool.failed == true ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .frame(width: 14)
            Text(tool.name).fontWeight(.medium)
            Text(tool.summary)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(tool.summary)
            Spacer(minLength: 4)
            // No result yet: still running, or interrupted. Either way, no duration.
            if let duration = tool.duration {
                Text(TraceFormat.duration(duration)).monospacedDigit().foregroundStyle(.tertiary)
            }
        }
        .font(.caption)
        .padding(.leading, tool.subagent ? 14 : 0)
    }

    static func symbol(_ tool: String) -> String {
        switch tool {
        case "Bash", "BashOutput", "KillShell": "terminal"
        case "Read", "NotebookRead": "doc.text"
        case "Edit", "MultiEdit", "Write", "NotebookEdit": "pencil"
        case "Grep", "Glob", "ToolSearch": "magnifyingglass"
        case "WebFetch", "WebSearch": "globe"
        case "Task", "Agent": "person.2"
        case "TodoWrite": "checklist"
        default: tool.hasPrefix("mcp__") ? "puzzlepiece.extension" : "wrench"
        }
    }
}
