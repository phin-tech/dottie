import SwiftUI
import AppKit
import DottieKit

/// A single actionable entry in the ⌘K Command Palette.
struct PaletteAction: Identifiable {
    let id: String
    let title: String
    let category: String
    let symbol: String
    let shortcut: String?
    let run: () -> Void
}

/// Spotlight-style keyboard command palette (⌘K) for tools, arrange actions, themes, animations, scripts,
/// and extension commands.
struct CommandPalette: View {
    var actions: [PaletteAction]
    var onDismiss: () -> Void

    @State private var query = ""
    @State private var selectedIndex = 0
    @FocusState private var searchFocused: Bool

    private var filtered: [PaletteAction] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return actions }
        let terms = q.split(separator: " ")
        return actions.filter { action in
            let haystack = "\(action.category) \(action.title)".lowercased()
            return terms.allSatisfy { haystack.contains($0) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("Type a command, tool, or theme…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($searchFocused)
                    .onSubmit { runSelected() }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                Text("Esc")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider()

            if filtered.isEmpty {
                VStack(spacing: 6) {
                    Text("No matching commands")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(filtered.enumerated()), id: \.element.id) { index, action in
                                PaletteRow(action: action, isSelected: index == selectedIndex)
                                    .id(action.id)
                                    .onTapGesture {
                                        onDismiss()
                                        action.run()
                                    }
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 340)
                    .onChange(of: selectedIndex) { _, idx in
                        if filtered.indices.contains(idx) {
                            withAnimation(.easeOut(duration: 0.1)) {
                                proxy.scrollTo(filtered[idx].id, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
        .frame(width: 480)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.primary.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.28), radius: 24, y: 12)
        .onAppear {
            selectedIndex = 0
            DispatchQueue.main.async { searchFocused = true }
        }
        .onChange(of: query) { _, _ in selectedIndex = 0 }
        .onKeyPress(.upArrow) {
            if !filtered.isEmpty {
                selectedIndex = (selectedIndex - 1 + filtered.count) % filtered.count
            }
            return .handled
        }
        .onKeyPress(.downArrow) {
            if !filtered.isEmpty {
                selectedIndex = (selectedIndex + 1) % filtered.count
            }
            return .handled
        }
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
    }

    private func runSelected() {
        guard filtered.indices.contains(selectedIndex) else { return }
        let action = filtered[selectedIndex]
        onDismiss()
        action.run()
    }
}

private struct PaletteRow: View {
    var action: PaletteAction
    var isSelected: Bool
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: action.symbol)
                .font(.system(size: 13))
                .frame(width: 18)
                .foregroundStyle(isSelected ? .white : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(action.title)
                    .font(.callout)
                    .foregroundStyle(isSelected ? .white : .primary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(action.category)
                .font(.caption2)
                .foregroundStyle(isSelected ? .white.opacity(0.8) : .secondary)
            if let shortcut = action.shortcut {
                Text(shortcut)
                    .font(.caption2)
                    .monospaced()
                    .foregroundStyle(isSelected ? .white : .secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(isSelected ? Color.white.opacity(0.2) : Color.primary.opacity(0.08))
                    )
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isSelected ? Color.accentColor : (isHovered ? Color.primary.opacity(0.07) : .clear))
        )
        .contentShape(RoundedRectangle(cornerRadius: 6))
        .onHover { isHovered = $0 }
    }
}
