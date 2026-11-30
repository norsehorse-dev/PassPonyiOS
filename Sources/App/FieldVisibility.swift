import SwiftUI

/// 3.0: which `key: value` fields are shown as plain text. Everything else
/// is hidden until asked for, like the password. Nothing about this is
/// stored in the entry, so the file stays a plain pass file.
enum FieldVisibility {
    private static let plainKeys: Set<String> = ["username", "login", "user", "email", "url"]

    static func isPlain(_ key: String) -> Bool {
        plainKeys.contains(key.trimmingCharacters(in: .whitespaces).lowercased())
    }

    static func mask(_ value: String) -> String {
        String(repeating: "•", count: max(8, min(value.count, 24)))
    }
}

/// A text field for a hidden field's value on the edit screen: dots until
/// the eye is tapped.
struct RevealableField: View {
    let title: String
    @Binding var text: String
    @State private var revealed = false

    var body: some View {
        HStack {
            Group {
                if revealed {
                    TextField(title, text: $text)
                } else {
                    SecureField(title, text: $text)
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
    }
}
