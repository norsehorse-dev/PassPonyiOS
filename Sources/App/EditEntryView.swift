import SwiftUI

/// Rename or move an entry (a rename into another folder is a move: the
/// same operation, `pass mv` semantics via the core).
struct MoveEntryView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let currentName: String
    var onMoved: () -> Void

    @State private var newName: String
    @State private var error: String?

    init(currentName: String, onMoved: @escaping () -> Void) {
        self.currentName = currentName
        self.onMoved = onMoved
        _newName = State(initialValue: currentName)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("New name") {
                    TextField("folder/name", text: $newName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red).font(.footnote) }
                }
            }
            .navigationTitle("Move / rename")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Move") {
                        // 3.0 (#10): a pasted address is not a folder path.
                        if model.moveEntry(from: currentName, to: EntryName.clean(newName)) {
                            dismiss()
                            onMoved()
                        } else {
                            error = model.lastError
                        }
                    }
                    .disabled(
                        EntryName.clean(newName).isEmpty
                            || EntryName.clean(newName) == currentName
                            || EntryName.endsInFolder(newName)
                    )
                }
            }
        }
    }
}

/// The user's decision about the entry's `otpauth://` line, made in the
/// setup sheet or with the section's buttons and applied only on Save.
/// The same three states as Android's `OtpauthEdit`.
enum OtpauthEdit: Equatable {
    /// Leave whatever the entry has alone.
    case unchanged
    /// Add a code, or replace the existing one, with this URI.
    case set(String)
    /// Drop the existing code. Never offered for an OTP-only entry, whose
    /// URI is its first line; the codec refuses that removal.
    case remove
}

/// Field-level editing over the byte-faithful core helpers: only the value
/// bytes of changed fields, the first line (if changed), and since 1.1 the
/// one `otpauth://` line are rewritten; unknown lines, ordering, spacing,
/// and trailing-newline style all survive untouched (the P1 round-trip
/// guarantee, now user-facing).
///
/// 3.0 (#10): the screen is laid out like New entry (username, password,
/// websites, one-time code, fields, notes), a field can be taken out
/// (every line with that name goes, through the core's set-field-values
/// with no values) and its label changed (`EntryText.renameField`, which
/// rewrites the name where it stands). The URI the setup sheet produces
/// is held here, in view state, until Save; it never reaches navigation
/// or persisted state.
struct EditEntryView: View {
    /// One row of the Fields section: a field the entry had when it was
    /// opened (`originalKey`), or one being added.
    private struct FieldRow: Identifiable {
        let id = UUID()
        let originalKey: String?
        var label: String
        var value: String
        var cleanLabel: String {
            label.replacingOccurrences(of: ":", with: " ")
                .split(whereSeparator: \.isNewline).joined(separator: " ")
                .trimmingCharacters(in: .whitespaces)
        }
        /// A new row counts once it has both a label and a value.
        var isReady: Bool { !cleanLabel.isEmpty && !value.isEmpty }
        var isBlank: Bool { cleanLabel.isEmpty && value.isEmpty }
    }

    /// The field shown as the username, when the entry has one.
    private static let usernameKeys = ["username", "login", "user"]

    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let name: String
    let original: Data
    var onSave: () -> Void
    /// The OTP-only case: the codec refuses to remove a URI that is the
    /// entry's first line, so this sheet offers to delete the entry
    /// instead, and the caller pops its now-stale detail view.
    var onDeleted: () -> Void
    /// 3.0 (#10): shown in place of the entry's own screen, the way the
    /// system's Passwords app edits, and not as a sheet over it. The
    /// caller decides what "closed" means, through `onCancel`.
    var embedded = false
    var onCancel: () -> Void = {}

    @State private var password: String
    @State private var username: String
    /// The entry's other fields, then any being added (#7).
    @State private var rows: [FieldRow]
    /// Fields taken out with the minus button; gone on Save.
    @State private var removedKeys: [String] = []
    /// 3.0: the entry's websites, one `url:` line each.
    @State private var websites: [WebsiteRow]
    /// 3.0: the plain lines under the fields.
    @State private var notes: String
    @State private var otpauthEdit: OtpauthEdit = .unchanged
    @State private var showingOtpSetup: Bool
    @State private var showingGenerator = false
    @State private var confirmingDelete = false
    /// Why the last Save failed; the sheet stays open to show it.
    @State private var saveError: String?

    private let fieldKeys: [String]
    /// Which of the entry's fields is its username; nil when it has none.
    private let usernameKey: String?
    private let originalUsername: String
    private let originalValues: [String: String]
    private let originalPassword: String
    private let originalNotes: String
    private let originalWebsites: [String]
    /// The entry's code as loaded (TOTP or HOTP), as its summary line; nil
    /// when it has none.
    private let originalTotp: String?
    /// Line 1 is the URI (what `pass otp insert` writes): no password to edit.
    private let otpOnly: Bool

    /// `openOtpSetup` opens the setup sheet on arrival (the detail screen's
    /// "Set up one-time code" shortcut); it is a flag, not a secret.
    init(
        name: String,
        original: Data,
        openOtpSetup: Bool = false,
        embedded: Bool = false,
        onSave: @escaping () -> Void,
        onDeleted: @escaping () -> Void = {},
        onCancel: @escaping () -> Void = {}
    ) {
        self.name = name
        self.original = original
        self.onSave = onSave
        self.onDeleted = onDeleted
        self.embedded = embedded
        self.onCancel = onCancel
        let fields = entryFields(content: original)
        // First occurrence wins, matching the codec's set-field semantics.
        let pairs = Dictionary(
            fields.map { ($0.key, $0.value) },
            uniquingKeysWith: { first, _ in first }
        )
        var seen = Set<String>()
        // Passkey lines are shown and deleted on the detail screen, never
        // edited as text: one changed byte would break the passkey.
        // 3.0: websites have their own section, since there can be several.
        let keys = fields.map(\.key).filter {
            $0 != "passkey" && $0 != Websites.key && seen.insert($0).inserted
        }
        let userKey = keys.first { Self.usernameKeys.contains($0.lowercased()) }
        self.usernameKey = userKey
        self.originalUsername = userKey.flatMap { pairs[$0] } ?? ""
        _username = State(initialValue: userKey.flatMap { pairs[$0] } ?? "")
        self.fieldKeys = keys.filter { $0 != userKey }
        _rows = State(initialValue: keys.filter { $0 != userKey }.map {
            FieldRow(originalKey: $0, label: $0, value: pairs[$0] ?? "")
        })
        let urls = fields.filter { $0.key == Websites.key }
            .map { $0.value.trimmingCharacters(in: .whitespacesAndNewlines) }
        self.originalWebsites = urls
        _websites = State(initialValue: Websites.rows(urls))
        self.originalValues = pairs
        let pw = String(data: entryPassword(content: original), encoding: .utf8) ?? ""
        self.originalPassword = pw
        self.originalTotp = entryOtpKind(content: original) == nil
            ? nil
            : (entryOtpSummaryLine(content: original) ?? "")
        self.otpOnly = entryIsOtpOnly(content: original)
        let notes = entryNotes(content: original)
        self.originalNotes = notes
        _notes = State(initialValue: notes)
        _password = State(initialValue: pw)
        _showingOtpSetup = State(initialValue: openOtpSetup)
    }

    var body: some View {
        if embedded {
            form.navigationBarBackButtonHidden(true)
        } else {
            NavigationStack { form }
        }
    }

    /// Leave the editor: a sheet is dismissed, an embedded one tells the
    /// screen it sits in.
    private func close() {
        if embedded { onCancel() } else { dismiss() }
    }

    private var form: some View {
        Group {
            Form {
                if let saveError {
                    Section {
                        Text(saveError)
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }
                }
                // No "(optional)" here: nothing else on this screen says it.
                Section("Username") {
                    TextField("username", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                if otpOnly {
                    // Line 1 is the URI, so there is no password to edit;
                    // the code section below owns that line.
                    Section {
                        Text("This entry is a one-time code only.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section("Password") {
                        HStack {
                            RevealableField(title: L("Password"), text: $password)
                            Button("Generate") {
                                password = PasswordGenerator.generate()
                            }
                            .buttonStyle(.borderless)
                            Button {
                                showingGenerator = true
                            } label: {
                                Image(systemName: "slider.horizontal.3")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Generator settings")
                        }
                    }
                }
                Section {
                    WebsiteRowsEditor(rows: $websites)
                } header: {
                    Text("Websites")
                } footer: {
                    Text("Swipe a row left to remove it.")
                }
                otpauthSection
                Section {
                    ForEach($rows) { $row in
                        FieldRowEditor(label: $row.label, value: $row.value)
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            if let key = rows[index].originalKey { removedKeys.append(key) }
                        }
                        rows.remove(atOffsets: offsets)
                    }
                    Button {
                        rows.append(FieldRow(originalKey: nil, label: "", value: ""))
                    } label: {
                        Label("Add another field", systemImage: "plus")
                    }
                    .buttonStyle(.borderless)
                } header: {
                    Text("Fields")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if labelProblem {
                            Text("Each field needs its own label.")
                                .foregroundStyle(.red)
                        } else {
                            Text("A new field is hidden like the password, unless it is named username, login, user, email or url.")
                        }
                        Text("Swipe a row left to remove it.")
                    }
                }
                Section {
                    TextEditor(text: $notes)
                        .frame(minHeight: 110)
                } header: {
                    Text("Notes")
                } footer: {
                    if notes.split(separator: "\n").contains(where: { $0.contains(":") }) {
                        Text("A line with a colon in it is saved as a field, not as a note.")
                    }
                }
            }
            .navigationTitle("Edit \(name.components(separatedBy: "/").last ?? name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { close() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!hasChanges || labelProblem)
                }
            }
            .sheet(isPresented: $showingOtpSetup) {
                TOTPSetupSheet { uri in
                    otpauthEdit = .set(uri)
                }
            }
            .sheet(isPresented: $showingGenerator) {
                GeneratorSheet { generated in
                    password = generated
                }
            }
            .confirmationDialog(
                "Delete entry?",
                isPresented: $confirmingDelete,
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    model.deleteEntry(name)
                    if !embedded { dismiss() }
                    onDeleted()
                }
            } message: {
                Text("This deletes \"\(name)\" from the store. This can't be undone.")
            }
        }
    }

    /// The one-time code section's five states: no code, a pending new
    /// code, an existing code, a pending replacement, and a pending
    /// removal. Each shows the summary that applies and the actions that
    /// make sense from there; nothing is written until Save.
    @ViewBuilder
    private var otpauthSection: some View {
        Section("One-time code") {
            switch otpauthEdit {
            case .set(let uri):
                if let pending = otpSummaryLine(uri: uri) {
                    Text(pending)
                }
                if originalTotp == nil {
                    Text("Added when you save.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Replaces the current code when you save.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button("Change…") { showingOtpSetup = true }
                    Spacer()
                    if originalTotp == nil {
                        Button("Remove") { otpauthEdit = .unchanged }
                    } else {
                        Button("Keep current code") { otpauthEdit = .unchanged }
                    }
                }
                .buttonStyle(.borderless)
            case .remove:
                Text("Removed when you save.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Undo") { otpauthEdit = .unchanged }
                    .buttonStyle(.borderless)
            case .unchanged:
                if let originalTotp {
                    if !originalTotp.isEmpty {
                        Text(originalTotp)
                    }
                    HStack {
                        Button("Replace…") { showingOtpSetup = true }
                        Spacer()
                        if otpOnly {
                            Button("Delete entry", role: .destructive) { confirmingDelete = true }
                        } else {
                            Button("Remove", role: .destructive) { otpauthEdit = .remove }
                        }
                    }
                    .buttonStyle(.borderless)
                    if otpOnly {
                        Text("A code-only entry keeps its code. To get rid of it, delete the entry.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("No one-time code")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("Add one-time code…") { showingOtpSetup = true }
                        .buttonStyle(.borderless)
                }
            }
        }
    }

    /// Setting a URI always counts. Removing counts only when there is a
    /// code to remove: the codec's remove is a no-op on an entry without
    /// one, so Save must not light up for it.
    private var otpauthChanged: Bool {
        switch otpauthEdit {
        case .unchanged: return false
        case .set: return true
        case .remove: return originalTotp != nil
        }
    }

    /// The rows that will be written: the entry's own, and new ones that
    /// are filled in.
    private var liveRows: [FieldRow] {
        rows.filter { $0.originalKey != nil || $0.isReady }
    }

    /// A label is missing, used twice, or is a name another part of this
    /// screen owns. Save waits until that is sorted out.
    private var labelProblem: Bool {
        let reserved = Set(["passkey", Websites.key] + Self.usernameKeys)
        var seen = Set<String>()
        for row in liveRows {
            let label = row.cleanLabel
            if label.isEmpty { return true }
            // A field that keeps the name it came with is never the problem.
            if row.originalKey != label, reserved.contains(label.lowercased()) { return true }
            if !seen.insert(label).inserted { return true }
        }
        // A new row with a value and no label, or the other way round.
        return rows.contains { $0.originalKey == nil && !$0.isBlank && !$0.isReady }
    }

    private var hasChanges: Bool {
        password != originalPassword
            || username != originalUsername
            || !removedKeys.isEmpty
            || rows.contains { row in
                guard let key = row.originalKey else { return row.isReady }
                return row.value != originalValues[key] || row.cleanLabel != key
            }
            || notes != originalNotes
            || Websites.cleaned(websites) != originalWebsites
            || otpauthChanged
    }

    /// Password first (if changed), then the username, fields taken out,
    /// each changed field in the entry's own order (value, then label),
    /// new fields, websites, notes, and the one-time code last. Each step
    /// rewrites only its own slice of the bytes.
    private func save() {
        var content = original
        if password != originalPassword {
            content = entrySetPassword(content: content, password: Data(password.utf8))
        }
        if username != originalUsername {
            let key = usernameKey ?? "username"
            if username.isEmpty {
                content = entrySetFieldValues(content: content, key: key, values: [])
            } else {
                content = entrySetField(content: content, key: key, value: username)
            }
        }
        for key in removedKeys {
            content = entrySetFieldValues(content: content, key: key, values: [])
        }
        for row in rows {
            guard let key = row.originalKey else { continue }
            if row.value != originalValues[key] {
                content = entrySetField(content: content, key: key, value: row.value)
            }
            if row.cleanLabel != key {
                content = EntryText.renameField(content: content, from: key, to: row.cleanLabel)
            }
        }
        for row in rows where row.originalKey == nil && row.isReady {
            content = entrySetField(content: content, key: row.cleanLabel, value: row.value)
        }
        let urls = Websites.cleaned(websites)
        if urls != originalWebsites {
            content = entrySetFieldValues(content: content, key: Websites.key, values: urls)
        }
        if notes != originalNotes {
            content = entrySetNotes(content: content, notes: notes)
        }
        switch otpauthEdit {
        case .unchanged:
            break
        case .set(let uri):
            content = entrySetOtpauth(content: content, uri: uri)
        case .remove:
            if originalTotp != nil {
                content = entryRemoveOtpauth(content: content)
            }
        }
        guard model.saveEntry(name: name, content: content, isNew: false) else {
            saveError = model.lastError
            return
        }
        onSave()
        close()
    }
}
