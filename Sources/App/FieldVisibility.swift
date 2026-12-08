import SwiftUI

/// 3.0: which `key: value` fields are shown as plain text. Everything else
/// is hidden until asked for, like the password. Nothing about this is
/// stored in the entry, so the file stays a plain pass file.
enum FieldVisibility {
    private static let plainKeys: Set<String> = ["username", "login", "user", "email", "url"]

    static func isPlain(_ key: String) -> Bool {
        plainKeys.contains(key.trimmingCharacters(in: .whitespaces).lowercased())
    }

    /// What stands in for any hidden value. One length for all of them: a
    /// dot per character told anyone looking how long the secret was (#10).
    static let fixedMask = String(repeating: "•", count: 8)

    static func mask(_ value: String) -> String { fixedMask }
}

/// A text field for a hidden value on the New entry and Edit screens.
///
/// Three states (3.0, #10):
/// - holding something and left alone: a mask of one fixed length;
/// - being typed in, hidden: a secure field, as before;
/// - the eye tapped: plain text. This is the one to use for changing a
///   character or two, because iOS empties a secure field as soon as
///   something is typed into text it already held.
struct RevealableField: View {
    let title: String
    @Binding var text: String
    @State private var revealed = false
    /// The mask was tapped: show the secure field and put the cursor in it.
    @State private var typing = false
    @FocusState private var focused: Bool

    private var masked: Bool { !revealed && !typing && !focused && !text.isEmpty }

    var body: some View {
        HStack {
            Group {
                if revealed {
                    TextField(title, text: $text)
                        .focused($focused)
                } else if masked {
                    Text(verbatim: FieldVisibility.fixedMask)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            typing = true
                            DispatchQueue.main.async { focused = true }
                        }
                        .accessibilityLabel(Text(verbatim: title))
                        .accessibilityAddTraits(.isButton)
                } else {
                    SecureField(title, text: $text)
                        .focused($focused)
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            Button {
                revealed.toggle()
            } label: {
                Image(systemName: revealed ? "eye.slash" : "eye")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(revealed ? Text("Hide value") : Text("Show value"))
        }
        .onChange(of: focused) { _, isFocused in
            if !isFocused { typing = false }
        }
    }
}

/// One `label: value` row on the New entry and Edit screens (3.0, #10):
/// the same row on both, with a button that takes it out.
struct FieldRowEditor: View {
    @Binding var label: String
    @Binding var value: String
    var onRemove: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                TextField("Label (e.g. recovery code)", text: $label)
                    .font(.caption)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if FieldVisibility.isPlain(label) {
                    TextField("Value", text: $value)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } else {
                    RevealableField(title: L("Value"), text: $value)
                }
            }
            Button(role: .destructive, action: onRemove) {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Remove field")
        }
    }
}
