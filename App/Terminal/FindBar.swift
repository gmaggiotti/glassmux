import AppKit
import GlassmuxCore
import Observation
import SwiftUI

/// What a terminal pane's find bar shows and what it asks the pane to do.
@MainActor
@Observable
final class FindBarModel {
    var search = TerminalSearch()
    /// Bumped whenever a search starts, so the bar takes focus again (⌘F
    /// while it's already open).
    var focusRequests = 0

    @ObservationIgnored var onType: (String) -> Void = { _ in }
    @ObservationIgnored var onNavigate: (_ next: Bool) -> Void = { _ in }
    @ObservationIgnored var onClose: () -> Void = {}
    @ObservationIgnored var onFieldFocus: () -> Void = {}
}

/// The find bar over a terminal pane's top-right corner, like Ghostty's:
/// searches as you type, Enter / ⇧Enter step through matches, Esc closes.
struct FindBar: View {
    let model: FindBarModel
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find", text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
                .frame(minWidth: 120)
                // Return ends up here whatever the field editor does with it;
                // Shift comes from the event that submitted.
                .onSubmit { model.onNavigate(!NSEvent.modifierFlags.contains(.shift)) }
                .onExitCommand { model.onClose() }
            Text(model.search.countLabel)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
            Button {
                model.onNavigate(false)
            } label: {
                Image(systemName: "chevron.up")
            }
            .help("Previous Match (⇧⌘G)")
            Button {
                model.onNavigate(true)
            } label: {
                Image(systemName: "chevron.down")
            }
            .help("Next Match (⌘G)")
            Button {
                model.onClose()
            } label: {
                Image(systemName: "xmark")
            }
            .help("Close (Esc)")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.separator))
        .onChange(of: text) { _, new in model.onType(new) }
        .onChange(of: model.focusRequests) { takeFocus() }
        .onChange(of: focused) { _, isFocused in if isFocused { model.onFieldFocus() } }
        .onAppear { takeFocus() }
    }

    /// Show the needle the search started with (a selection, or the last
    /// one) and put the cursor in the field.
    private func takeFocus() {
        if text != model.search.needle { text = model.search.needle }
        focused = true
    }
}
