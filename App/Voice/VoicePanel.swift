import AppKit
import GlassmuxCore
import SwiftUI

/// What the voice panel shows; `VoiceController` drives it.
@MainActor
@Observable
final class VoicePanelModel {
    static let autoSendKey = "voiceAutoSend"

    var draft = VoiceDraft(target: nil)
    /// Agents the target menu offers, in sidebar order.
    var agents: [String] = []
    /// The pane that was focused when listening began, also in the menu.
    var focused: VoiceTarget?
    /// Send as soon as the key is released (the default); off, the panel
    /// waits for Enter.
    var autoSend = UserDefaults.standard.object(forKey: autoSendKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoSend, forKey: Self.autoSendKey) }
    }
    /// Started by holding ⌥Space (vs. clicking the toolbar mic): what ends it.
    var byKey = true
    /// Bumped to move keyboard focus into the text field.
    var focusRequest = 0

    @ObservationIgnored var onSend: (() -> Void)?
    /// The panel's content changed size (a target picked, an error shown).
    @ObservationIgnored var onResize: (() -> Void)?

    func pick(_ target: VoiceTarget) {
        draft.target = target
        draft.error = nil
        onResize?()
    }
}

struct VoicePanelView: View {
    @Bindable var model: VoicePanelModel
    @FocusState private var textFocused: Bool

    private var listening: Bool { model.draft.phase == .listening }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: listening ? "mic.fill" : "mic")
                    .foregroundStyle(listening ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                Text(
                    listening
                        ? "Listening… \(model.byKey ? "release ⌥Space" : "click the mic again") when done"
                        : "Check it, then send"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                Spacer()
                target
            }
            TextField(listening ? "Listening…" : "Nothing heard; type here", text: $model.draft.text)
                .textFieldStyle(.plain)
                .font(.title3)
                .focused($textFocused)
                .disabled(listening)
                .onSubmit { model.onSend?() }
            if let error = model.draft.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Toggle("Send on release", isOn: $model.autoSend)
                    .toggleStyle(.checkbox)
                Spacer()
                Text(listening ? "esc cancel" : "↩ send · esc cancel")
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
        }
        .padding(14)
        .frame(width: 520)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
        .onChange(of: model.focusRequest) { textFocused = true }
    }

    @ViewBuilder private var target: some View {
        Menu {
            if let focused = model.focused, !model.agents.contains(focused.label) {
                Button(focused.label) { model.pick(focused) }
                Divider()
            }
            ForEach(model.agents, id: \.self) { name in
                Button(name) { model.pick(.agent(name)) }
            }
        } label: {
            Text(model.draft.target.map { "→ \($0.label)" } ?? "→ pick where to send it")
                .fontWeight(.semibold)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}

/// A borderless panel that can take the keyboard, so the text can be
/// edited and Enter/Esc work. It floats as a child of the main window.
final class VoicePanel: NSPanel {
    var onCancel: (() -> Void)?

    init(content: NSView) {
        super.init(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        contentView = content
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Esc, from the text field or anywhere in the panel.
    override func cancelOperation(_: Any?) {
        onCancel?()
    }
}
