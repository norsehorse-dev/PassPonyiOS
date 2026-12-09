import SwiftUI

struct EntryDetailView: View {
    @EnvironmentObject var model: AppModel
    let name: String

    @Environment(\.dismiss) private var dismiss
    @State private var content: Data?
    @State private var revealed = false
    /// 3.0: which hidden fields are showing, by position in the entry.
    @State private var revealedFields: Set<Int> = []
    @State private var error: String?
    /// 3.0 (#10): editing happens on this screen, in place of the entry,
    /// the way the system's Passwords app does it, and not in a sheet.
    @State private var editing = false
    /// Whether the editor opens straight into the one-time code setup
    /// (the "Set up one-time code" shortcut). A flag, never a secret.
    @State private var editOpensOtp = false
    @State private var showingMove = false
    @State private var showingShare = false
    /// The last HOTP code shown; kept until the screen goes.
    @State private var hotpCode: String?
    @State private var hotpError: String?
    /// The passkey waiting on the delete confirmation: its public ids only.
    @State private var deletingPasskey: PasskeyRef?
    @State private var passkeyError: String?
    /// 3.0: which conflict-copy action is waiting on its confirmation.
    @State private var confirmingKeep = false
    @State private var confirmingDeleteCopy = false

    private struct PasskeyRef {
        let credentialId: Data
        let rpId: String
    }

    var body: some View {
        Group {
            if editing, let content {
                EditEntryView(
                    name: name,
                    original: content,
                    openOtpSetup: editOpensOtp,
                    embedded: true,
                    onSave: {
                        load()
                        endEditing()
                    },
                    // The entry is gone; this screen is stale. Pop it.
                    onDeleted: { dismiss() },
                    onCancel: { endEditing() }
                )
            } else {
                entryList
            }
        }
        .navigationTitle(name.components(separatedBy: "/").last ?? name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !editing {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Edit") {
                        editOpensOtp = false
                        editing = true
                    }
                    .disabled(content == nil)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if let content, !hasTotp(content) {
                            Button {
                                editOpensOtp = true
                                editing = true
                            } label: {
                                Label("Set up one-time code", systemImage: "timer")
                            }
                        }
                        Button {
                            showingMove = true
                        } label: {
                            Label("Move / rename", systemImage: "folder")
                        }
                        // 3.0: to one person, by a key their phone shows.
                        Button {
                            showingShare = true
                        } label: {
                            Label("Share…", systemImage: "square.and.arrow.up")
                        }
                        .disabled(content == nil)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .sheet(isPresented: $showingShare) {
            if let content {
                ShareEntryView(name: name, content: content)
            }
        }
        .sheet(isPresented: $showingMove) {
            MoveEntryView(currentName: name) {
                // Name changed; this detail view is stale. Pop it.
                dismiss()
            }
        }
        .alert(
            "Delete this passkey?",
            isPresented: Binding(
                get: { deletingPasskey != nil },
                set: { if !$0 { deletingPasskey = nil } }
            ),
            presenting: deletingPasskey
        ) { passkey in
            Button("Delete passkey", role: .destructive) { removePasskey(passkey) }
            Button("Cancel", role: .cancel) {}
        } message: { passkey in
            Text("You won't be able to sign in to \(passkey.rpId) with it anymore. Remove it from your account on the site too.")
        }
        .task { load() }
        .onDisappear {
            content = nil // no lingering plaintext
            deletingPasskey = nil
            editing = false
        }
    }

    private func endEditing() {
        editing = false
        editOpensOtp = false
    }

    /// The entry as it is read: the same order as the New entry and Edit
    /// screens (username, password, websites, one-time code, fields,
    /// notes), then its passkeys.
    private var entryList: some View {
        List {
            if let conflict = model.conflictCopy(of: name) {
                Section {
                    Text("This is a conflict copy of \(conflict.original). Two devices changed that entry before they had synced, and the sync app kept both versions.")
                        .font(.footnote)
                    Button("Keep this version") { confirmingKeep = true }
                        .confirmationDialog(
                            "This version replaces \(conflict.original), and the copy is removed.",
                            isPresented: $confirmingKeep,
                            titleVisibility: .visible
                        ) {
                            Button("Keep this version") {
                                if model.keepConflictCopy(name) {
                                    dismiss()
                                } else {
                                    error = model.lastError
                                }
                            }
                            Button("Cancel", role: .cancel) {}
                        }
                    Button("Delete this copy", role: .destructive) { confirmingDeleteCopy = true }
                        .confirmationDialog(
                            "The copy is deleted. \(conflict.original) stays as it is.",
                            isPresented: $confirmingDeleteCopy,
                            titleVisibility: .visible
                        ) {
                            Button("Delete this copy", role: .destructive) {
                                model.deleteEntry(name)
                                dismiss()
                            }
                            Button("Cancel", role: .cancel) {}
                        }
                } header: {
                    Label("Sync conflict", systemImage: "exclamationmark.triangle")
                }
            }
            if let content {
                let fields = shownFields(content)
                usernameSection(fields)
                if entryIsOtpOnly(content: content) {
                    // Line 1 is the URI (`pass otp insert`): there is no
                    // password to show, and 1.0 showed the URI as one.
                    websitesSection(fields)
                    otpSection(content, caption: "This entry is a one-time code only.")
                } else {
                    passwordSection(content)
                    websitesSection(fields)
                    if hasTotp(content) {
                        otpSection(content, caption: nil)
                    }
                }
                otherFieldsSection(fields)
                notesSection(content)
                passkeysSection(content)
            } else if let error {
                Text(error).foregroundStyle(.red)
            } else {
                ProgressView()
            }
        }
    }

    private func load() {
        do {
            content = try model.readEntry(name)
        } catch {
            self.error = error.ponyMessage
        }
    }

    /// Whether the entry carries an `otpauth://` line, TOTP or (2.0) HOTP.
    /// Cheap: a parse of already-decrypted bytes, no re-decryption.
    private func hasTotp(_ content: Data) -> Bool {
        entryOtpKind(content: content) != nil
    }

    @ViewBuilder
    private func otpSection(_ content: Data, caption: LocalizedStringKey?) -> some View {
        if entryOtpKind(content: content) == .hotp {
            hotpSection(content, caption: caption)
        } else {
            totpSection(content, caption: caption)
        }
    }

    /// Counter-based code: nothing is shown until asked. "Show next code"
    /// advances the counter, saves and commits the entry, then shows the
    /// code, the same as `pass otp code`.
    @ViewBuilder
    private func hotpSection(_ content: Data, caption: LocalizedStringKey?) -> some View {
        Section {
            if let line = entryOtpSummaryLine(content: content) {
                Text(verbatim: line).font(.footnote).foregroundStyle(.secondary)
            }
            if let hotpCode {
                HStack {
                    Text(verbatim: groupedCode(hotpCode))
                        .font(.system(.title2, design: .monospaced))
                        .textSelection(.enabled)
                    Spacer()
                    Button {
                        Clipboard.copyEphemeral(Data(hotpCode.utf8))
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                }
            }
            Button("Show next code") {
                do {
                    let advance = try model.advanceHotp(name: name, content: content)
                    self.content = advance.content
                    hotpCode = advance.code
                    hotpError = nil
                } catch {
                    hotpError = error.ponyMessage
                }
            }
            if let hotpError {
                Text(hotpError).font(.footnote).foregroundStyle(.red)
            }
        } header: {
            Text("One-time code")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Each code uses up one counter value and is saved to the entry, the same as pass otp code.")
                if let caption { Text(caption) }
            }
        }
    }

    private func groupedCode(_ code: String) -> String {
        guard code.count == 6 || code.count == 8 else { return code }
        let mid = code.index(code.startIndex, offsetBy: code.count / 2)
        return "\(code[..<mid]) \(code[mid...])"
    }

    @ViewBuilder
    private func passwordSection(_ content: Data) -> some View {
        let password = entryPassword(content: content)
        // 3.0: an entry can have no password (a secret note, or one that
        // holds only a passkey). Its first line is empty and there is
        // nothing to show or copy.
        if !password.isEmpty {
        Section("Password") {
            HStack {
                Text(
                    revealed
                        ? (String(data: password, encoding: .utf8) ?? "•binary•")
                        : FieldVisibility.fixedMask
                )
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
                Spacer()
                Button {
                    revealed.toggle()
                } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                Button {
                    Clipboard.copyEphemeral(password)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
            }
        }
        }
    }

    /// 2.0 rc3: each passkey as one line, site and account, with delete.
    /// The passkey itself is never shown or copied.
    @ViewBuilder
    private func passkeysSection(_ content: Data) -> some View {
        let passkeys = entryPasskeys(content: content)
        if !passkeys.isEmpty {
            Section {
                ForEach(passkeys, id: \.credentialId) { passkey in
                    HStack {
                        Image(systemName: "person.badge.key")
                            .foregroundStyle(.secondary)
                        if passkey.username.isEmpty {
                            Text("Passkey for \(passkey.rpId)")
                        } else {
                            Text("Passkey for \(passkey.rpId), \(passkey.username)")
                        }
                        Spacer()
                        Button(role: .destructive) {
                            deletingPasskey = PasskeyRef(credentialId: passkey.credentialId, rpId: passkey.rpId)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Delete passkey")
                    }
                }
                if let passkeyError {
                    Text(passkeyError).font(.footnote).foregroundStyle(.red)
                }
            } header: {
                Text("Passkeys")
            }
        }
    }

    private func removePasskey(_ passkey: PasskeyRef) {
        guard let content else { return }
        do {
            self.content = try model.removePasskey(name: name, content: content, credentialId: passkey.credentialId)
            passkeyError = nil
        } catch {
            passkeyError = error.ponyMessage
        }
    }

    /// One field of the entry with its position among all of them, which
    /// is what `revealedFields` goes by: an entry can repeat a key.
    private struct ShownField: Identifiable {
        let id: Int
        let key: String
        let value: String
    }

    private static let usernameKeys = ["username", "login", "user"]

    /// Every field but the passkey lines, whose value is a key and which
    /// have their own section.
    private func shownFields(_ content: Data) -> [ShownField] {
        entryFields(content: content).enumerated()
            .filter { $0.element.key != "passkey" }
            .map { ShownField(id: $0.offset, key: $0.element.key, value: $0.element.value) }
    }

    /// The field the Edit screen treats as the username: the first one
    /// named username, login or user.
    private func usernameField(_ fields: [ShownField]) -> ShownField? {
        fields.first { Self.usernameKeys.contains($0.key.lowercased()) }
    }

    private func copyButton(_ value: String) -> some View {
        Button {
            Clipboard.copyEphemeral(Data(value.utf8))
        } label: {
            Image(systemName: "doc.on.doc")
        }
        .buttonStyle(.borderless)
    }

    @ViewBuilder
    private func usernameSection(_ fields: [ShownField]) -> some View {
        if let username = usernameField(fields), !username.value.isEmpty {
            Section("Username") {
                HStack {
                    Text(verbatim: username.value)
                        .textSelection(.enabled)
                    Spacer()
                    copyButton(username.value)
                }
            }
        }
    }

    @ViewBuilder
    private func websitesSection(_ fields: [ShownField]) -> some View {
        let sites = fields.filter { $0.key == Websites.key }
        if !sites.isEmpty {
            Section("Websites") {
                ForEach(sites) { site in
                    HStack {
                        Text(verbatim: site.value)
                            .textSelection(.enabled)
                        Spacer()
                        copyButton(site.value)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func otherFieldsSection(_ fields: [ShownField]) -> some View {
        let username = usernameField(fields)?.id
        let others = fields.filter { $0.id != username && $0.key != Websites.key }
        if !others.isEmpty {
            Section("Fields") {
                ForEach(others) { field in
                    let index = field.id
                    let hidden = !FieldVisibility.isPlain(field.key)
                    let showing = !hidden || revealedFields.contains(index)
                    HStack {
                        Text(field.key).foregroundStyle(.secondary)
                        Spacer()
                        if showing {
                            Text(field.value)
                                .textSelection(.enabled)
                        } else {
                            Text(verbatim: FieldVisibility.mask(field.value))
                                .font(.system(.body, design: .monospaced))
                        }
                        if hidden {
                            Button {
                                if revealedFields.contains(index) {
                                    revealedFields.remove(index)
                                } else {
                                    revealedFields.insert(index)
                                }
                            } label: {
                                Image(systemName: showing ? "eye.slash" : "eye")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(showing ? Text("Hide value") : Text("Show value"))
                        }
                        copyButton(field.value)
                    }
                }
            }
        }
    }

    /// 3.0: the plain lines under the fields, which nothing showed before.
    @ViewBuilder
    private func notesSection(_ content: Data) -> some View {
        let notes = entryNotes(content: content)
        if !notes.isEmpty {
            Section("Notes") {
                Text(verbatim: notes)
                    .textSelection(.enabled)
            }
        }
    }

    @ViewBuilder
    private func totpSection(_ content: Data, caption: LocalizedStringKey?) -> some View {
        Section {
            TOTPRingView(content: content)
        } header: {
            Text("One-time code")
        } footer: {
            if let caption {
                Text(caption)
            }
        }
    }
}
