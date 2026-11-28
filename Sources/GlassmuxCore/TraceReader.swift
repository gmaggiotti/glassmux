import Foundation

/// Where Claude Code keeps an agent's transcripts.
public enum ClaudeTranscripts {
    /// `~/.claude` (or `CLAUDE_CONFIG_DIR`).
    public static func configDir(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["CLAUDE_CONFIG_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
    }

    /// Claude Code names a project's folder after its directory with every
    /// character that isn't a letter or digit replaced by "-".
    public static func projectDir(for dir: URL, environment: [String: String] = ProcessInfo.processInfo.environment)
        -> URL
    {
        let encoded = String(dir.standardizedFileURL.path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        return configDir(environment: environment)
            .appendingPathComponent("projects", isDirectory: true)
            .appendingPathComponent(encoded, isDirectory: true)
    }
}

/// Reads one agent's transcripts and keeps up with them as they grow: each
/// file is read from where the last refresh stopped. Not thread-safe; the
/// app uses one per agent on a background queue.
public final class TraceReader: @unchecked Sendable {
    /// Which transcripts belong to the agent.
    public enum Scope: Equatable, Sendable {
        /// Every session in the folder: the agent has its own worktree, so
        /// everything run there is its work.
        case allSessions(URL)
        /// Only these sessions (an agent sharing a directory with others).
        case sessions(URL, ids: [String])
    }

    private struct FileState {
        var offset: UInt64 = 0
        var builder: TraceBuilder
    }

    public var scope: Scope
    private let pricing: Pricing
    private var files: [URL: FileState] = [:]

    public init(scope: Scope, pricing: Pricing) {
        self.scope = scope
        self.pricing = pricing
    }

    /// Read whatever was appended since the last call and return the
    /// agent's whole trace.
    public func refresh() -> AgentTrace {
        let (main, subagents) = transcriptFiles()
        for url in main + subagents { read(url) }
        return AgentTrace.merge(
            main: main.compactMap { files[$0]?.builder },
            subagents: subagents.compactMap { files[$0]?.builder })
    }

    private func transcriptFiles() -> (main: [URL], subagents: [URL]) {
        let fm = FileManager.default
        let dir: URL
        var ids: [String]?
        switch scope {
        case let .allSessions(d): dir = d
        case let .sessions(d, list): (dir, ids) = (d, list)
        }
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        let sessions = ids ?? names.filter { $0.hasSuffix(".jsonl") }.map { String($0.dropLast(6)) }
        var main: [URL] = []
        var subagents: [URL] = []
        for id in sessions.sorted() {
            let file = dir.appendingPathComponent(id + ".jsonl")
            if fm.fileExists(atPath: file.path) { main.append(file) }
            let subDir = dir.appendingPathComponent(id).appendingPathComponent("subagents")
            for name in ((try? fm.contentsOfDirectory(atPath: subDir.path)) ?? []).sorted()
            where name.hasSuffix(".jsonl") {
                subagents.append(subDir.appendingPathComponent(name))
            }
        }
        return (main, subagents)
    }

    /// Consume complete lines appended since the last read. A partial last
    /// line (Claude Code is mid-write) waits for the next refresh.
    private func read(_ url: URL) {
        var state = files[url] ?? FileState(builder: TraceBuilder(pricing: pricing))
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        if size < state.offset { state = FileState(builder: TraceBuilder(pricing: pricing)) }  // rewritten
        guard size > state.offset else {
            files[url] = state
            return
        }
        try? handle.seek(toOffset: state.offset)
        guard let data = try? handle.read(upToCount: Int(size - state.offset)),
            let lastNewline = data.lastIndex(of: UInt8(ascii: "\n"))
        else {
            files[url] = state
            return
        }
        var lineStart = data.startIndex
        for i in data.startIndex...lastNewline where data[i] == UInt8(ascii: "\n") {
            if i > lineStart { state.builder.consume(line: data[lineStart..<i]) }
            lineStart = i + 1
        }
        state.offset += UInt64(lastNewline - data.startIndex + 1)
        files[url] = state
    }
}
