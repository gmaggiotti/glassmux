import AppKit
import GlassmuxCore
import SwiftUI

/// What the user asked for in the New Agent sheet.
struct AgentRequest: Sendable {
    enum Placement: String, CaseIterable, Identifiable, Sendable {
        case newWorkspace = "New Workspace"
        case splitRight = "Split Right"
        case splitDown = "Split Down"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .newWorkspace: "plus.square.on.square"
            case .splitRight: "rectangle.split.2x1"
            case .splitDown: "rectangle.split.1x2"
            }
        }
    }

    var name: String
    /// "claude", "codex", "gemini", or the custom command line.
    var agent: String
    var prompt: String?
    var directory: URL
    var useWorktree: Bool
    var placement: Placement
}

@MainActor
@Observable
final class NewAgentModel {
    enum Kind: String, CaseIterable, Identifiable {
        case claude = "Claude Code"
        case codex = "Codex"
        case gemini = "Gemini"
        case custom = "Custom"
        var id: String { rawValue }
    }

    var name: String
    var kind: Kind = .claude
    var customCommand = ""
    var prompt = ""
    var useWorktree = true
    var placement: AgentRequest.Placement = .newWorkspace
    var directory: URL { didSet { refreshRepo() } }
    var error: String?
    var isWorking = false
    private(set) var repoRoot: URL?
    private(set) var repoBranch: String?

    @ObservationIgnored let takenNames: Set<String>
    @ObservationIgnored let worktreesDir: URL
    /// Whether there's a pane to split (otherwise only "New Workspace").
    @ObservationIgnored let canSplit: Bool
    @ObservationIgnored var onCreate: ((AgentRequest) -> Void)?
    @ObservationIgnored var onCancel: (() -> Void)?

    init(directory: URL, takenNames: Set<String>, worktreesDir: URL, canSplit: Bool) {
        self.directory = directory
        self.takenNames = takenNames
        self.worktreesDir = worktreesDir
        self.canSplit = canSplit
        var n = 1
        while takenNames.contains("agent-\(n)") { n += 1 }
        name = "agent-\(n)"
        refreshRepo()
    }

    private func refreshRepo() {
        repoRoot = Git.mainRepoRoot(directory)
        repoBranch = repoRoot.flatMap { Git.currentBranch($0) }
    }

    var agentCommand: String {
        switch kind {
        case .claude: "claude"
        case .codex: "codex"
        case .gemini: "gemini"
        case .custom: customCommand.trimmingCharacters(in: .whitespaces)
        }
    }

    /// Problem with the current input, shown under the name field.
    var nameProblem: String? {
        if name.isEmpty { return nil }
        if (try? AgentWorkspace.validateName(name)) == nil {
            return "Use letters, digits, '-' and '_' (max 40)."
        }
        if takenNames.contains(name) { return "\(name) is already used by a workspace or agent." }
        return nil
    }

    var canCreate: Bool {
        !name.isEmpty && nameProblem == nil && !agentCommand.isEmpty && !isWorking
    }

    /// One line explaining where the agent will run.
    var placementNote: String {
        guard let repo = repoRoot else {
            return "Not a git repository: the agent runs directly in this folder."
        }
        guard useWorktree else {
            return
                "Runs in \(repo.lastPathComponent) itself, on its current branch\(repoBranch.map { " (\($0))" } ?? "")."
        }
        let dest = worktreesDir.appendingPathComponent(repo.lastPathComponent).appendingPathComponent(
            name.isEmpty ? "<name>" : name)
        return
            "New worktree \(Self.tilde(dest.path)) on branch glassmux/\(name.isEmpty ? "<name>" : name), from \(repoBranch ?? "HEAD"). Your checkout isn't touched."
    }

    func create() {
        guard canCreate else { return }
        error = nil
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        onCreate?(
            AgentRequest(
                name: name, agent: agentCommand,
                prompt: trimmedPrompt.isEmpty ? nil : trimmedPrompt,
                directory: directory, useWorktree: useWorktree && repoRoot != nil,
                placement: canSplit ? placement : .newWorkspace))
    }

    static func tilde(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}

struct NewAgentSheet: View {
    @Bindable var model: NewAgentModel
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("New Agent", systemImage: "sparkles")
                .font(.title2.weight(.semibold))

            Form {
                TextField("Name", text: $model.name, prompt: Text("fix-login"))
                    .focused($nameFocused)
                if let problem = model.nameProblem {
                    Text(problem).font(.caption).foregroundStyle(.red)
                }

                Picker("Agent", selection: $model.kind) {
                    ForEach(NewAgentModel.Kind.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                if model.kind == .custom {
                    TextField("Command", text: $model.customCommand, prompt: Text("aider --model sonnet"))
                }

                Picker("Open in", selection: $model.placement) {
                    ForEach(AgentRequest.Placement.allCases) { placement in
                        Label(placement.rawValue, systemImage: placement.symbol).tag(placement)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(!model.canSplit)
                .help("Run several agents side by side in the current workspace by opening them in a split")

                LabeledContent("Folder") {
                    HStack {
                        Text(NewAgentModel.tilde(model.directory.path))
                            .lineLimit(1)
                            .truncationMode(.head)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Choose…") { chooseFolder() }
                    }
                }

                Toggle("Use a git worktree (own folder and branch)", isOn: $model.useWorktree)
                    .disabled(model.repoRoot == nil)
                Text(model.placementNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Prompt (optional)")
                    TextEditor(text: $model.prompt)
                        .font(.body.monospaced())
                        .frame(minHeight: 90)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(.separator))
                }
                .padding(.top, 6)
            }
            // Not .grouped: that style scrolls and has no natural height, so
            // inside an AppKit sheet it collapsed to nothing.
            .formStyle(.columns)

            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if model.isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { model.onCancel?() }
                    .keyboardShortcut(.cancelAction)
                Button("Start Agent") { model.create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canCreate)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear { nameFocused = true }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = model.directory
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            model.directory = url
        }
    }
}
