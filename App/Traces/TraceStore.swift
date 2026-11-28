import Foundation
import GlassmuxCore
import Observation

/// Keeps each Claude Code agent's trace up to date. Reading happens on a
/// background queue, one incremental `TraceReader` per agent, so a big
/// transcript never blocks the UI. Refreshes are cheap (only new bytes are
/// read) and coalesced: a refresh asked for while one runs runs once after.
@MainActor
@Observable
final class TraceStore {
    /// Keyed by agent name (unique across the window).
    private(set) var traces: [String: AgentTrace] = [:]

    @ObservationIgnored let pricing: Pricing
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var readers: [String: TraceReader] = [:]
    @ObservationIgnored private var running: Set<String> = []
    @ObservationIgnored private var pending: [String: PaneAgent] = [:]
    /// Transcript folders Claude Code told us about in hook payloads.
    @ObservationIgnored private var reportedDirs: [String: URL] = [:]
    @ObservationIgnored private let queue = DispatchQueue(label: "dev.glassmux.traces", qos: .utility)

    init(pricing: Pricing) {
        self.pricing = pricing
    }

    /// Hooks carry the transcript's exact path; prefer it over the folder
    /// name we derive, in case Claude Code's naming ever changes.
    func noteTranscript(_ path: String, forAgent name: String) {
        reportedDirs[name] = URL(fileURLWithPath: path).deletingLastPathComponent()
    }

    func refresh(_ agent: PaneAgent) {
        guard let scope = scope(for: agent) else { return }
        let name = agent.name
        if running.contains(name) {
            pending[name] = agent
            return
        }
        running.insert(name)
        let reader = readers[name] ?? TraceReader(scope: scope, pricing: pricing)
        reader.scope = scope
        readers[name] = reader
        queue.async {
            let trace = reader.refresh()
            Task { @MainActor in self.finish(name, trace) }
        }
    }

    func forget(_ name: String) {
        readers[name] = nil
        traces[name] = nil
        reportedDirs[name] = nil
        pending[name] = nil
    }

    private func finish(_ name: String, _ trace: AgentTrace) {
        running.remove(name)
        if readers[name] != nil, traces[name] != trace {
            traces[name] = trace
            onChange?()
        }
        if let next = pending.removeValue(forKey: name) { refresh(next) }
    }

    /// An agent with its own worktree owns every session run there. One
    /// that shares a directory only owns the conversation it started.
    private func scope(for agent: PaneAgent) -> TraceReader.Scope? {
        guard AgentWorkspace.isClaude(agent.launch.agent) else { return nil }
        let workdir = agent.launch.workdir
        let dir = reportedDirs[agent.name] ?? ClaudeTranscripts.projectDir(for: workdir.dir)
        if workdir.repo != nil { return .allSessions(dir) }
        guard let id = agent.sessionID else { return nil }
        return .sessions(dir, ids: [id])
    }
}
