import SwiftUI

struct NumberSettingField: View {
    private enum EditState {
        case synced
        case edited(String)
    }

    let title: String
    @Binding var value: Int
    @State private var edit = EditState.synced
    @FocusState private var isFocused: Bool

    init(_ title: String, value: Binding<Int>) {
        self.title = title
        _value = value
    }

    var body: some View {
        let displayedValue = String(value)
        TextField(title, text: Binding(
            get: {
                if case .edited(let text) = edit { return text }
                return displayedValue
            },
            set: { text in
                // AppKit can write back the displayed text when an untouched field submits.
                if case .synced = edit, text == displayedValue { return }
                edit = .edited(text)
            }
        ))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .focused($isFocused)
            .accessibilityLabel(title)
            .onSubmit { commit() }
            .onChange(of: isFocused) { if !isFocused { commit() } }
            .onDisappear { commit() }
    }

    private func commit() {
        // Commit after editing so an unfinished history count cannot discard entries.
        guard case .edited(let text) = edit else { return }
        edit = .synced
        if let number = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), number != value {
            value = number
        }
    }
}
