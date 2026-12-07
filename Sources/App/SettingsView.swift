import SwiftUI
import UniformTypeIdentifiers

/// Store settings: format switch (the plan's open decision, now a user
/// choice), OpenPGP key import for pass stores, and the way in to the
/// Diagnostics screen.
struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("passpony.onboardingCompleted") private var onboardingCompleted = true

    @State private var format = StorePaths.currentFormat
    @State private var keyFiles: [String] = []
    @State private var importing = false
    @State private var initializing = false
    @State private var reencrypting = false
    @State private var keyPassphrase = ""
    @State private var lockedKeys: [String] = []
    @State private var gpgIDLines: [String] = []
    @State private var message: String?
    @State private var importingAge = false
    @State private var ageKeys: [AgeIdentityStore.PublicKey] = []
    @State private var confirmingDeviceKey = false
    @State private var askingRecoveryKey = false
    @State private var recoveryKey = ""
    @State private var agePresent = false
    @State private var pickingFolder = false
    @State private var locksOnLeave = UnlockGate.locksOnLeave
    @State private var skipsDeviceBackup = StorePaths.skipsDeviceBackup

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Store format", selection: $format) {
                        Text("passage (age)").tag(StoreFormat.passage)
                        Text("pass (OpenPGP)").tag(StoreFormat.pass)
                    }
                    .onChange(of: format) { _, newValue in
                        StorePaths.currentFormat = newValue
                        model.openStore()
                    }
                } footer: {
                    Text("Each format keeps its own store. Switching never touches the other store's data.")
                }

                // 3.0: where this format's store is kept.
                Section {
                    if let folder = model.folderName {
                        Text("This store is kept in the folder \(folder).")
                        Button("Use a different folder…") { pickingFolder = true }
                        Button("Move to PassPony's storage") { moveOut() }
                        Button("Stop using this folder") {
                            model.useAppStorage()
                            refreshKeys()
                        }
                    } else if model.folderLost {
                        Text("The store's folder is no longer available.")
                        Button("Use a different folder…") { pickingFolder = true }
                        Button("Stop using this folder") {
                            model.useAppStorage()
                            refreshKeys()
                        }
                    } else {
                        Text("This store is kept in PassPony's own storage.")
                        Button("Use a folder…") { pickingFolder = true }
                    }
                } header: {
                    Text("Storage")
                } footer: {
                    Text("A folder is for syncing the encrypted files with another app, such as Syncthing. Git sync works only with PassPony's own storage. Stopping leaves the folder and its files as they are.")
                }
                .storeFolderPicker(isPresented: $pickingFolder) { result in
                    // A folder holding the other format switches to it.
                    format = model.format
                    if let result { message = result }
                    refreshKeys()
                }

                if format == .pass {
                    Section("OpenPGP keys") {
                        if keyFiles.isEmpty {
                            Text("No keys imported. A pass store needs at least a public key matching its .gpg-id (and the secret key to decrypt).")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(keyFiles, id: \.self) { name in
                            Label(name, systemImage: "key")
                        }
                        .onDelete(perform: deleteKeys)
                        Button {
                            importing = true
                        } label: {
                            Label("Import key file…", systemImage: "square.and.arrow.down")
                        }
                    }

                    if !lockedKeys.isEmpty {
                        Section {
                            ForEach(lockedKeys, id: \.self) { file in
                                Label(file, systemImage: "lock")
                                    .foregroundStyle(.orange)
                            }
                            SecureField("Key passphrase", text: $keyPassphrase)
                            Button("Unlock") { unlockKeys() }
                                .disabled(keyPassphrase.isEmpty)
                        } header: {
                            Text("Locked keys")
                        } footer: {
                            Text("The passphrase is cached for \(Int(UnlockGate.gracePeriod / 60)) minutes (shared with autofill), then cleared.")
                        }
                    }

                    Section {
                        if gpgIDLines.isEmpty {
                            Button {
                                initializing = true
                            } label: {
                                Label("Initialize store with key…", systemImage: "key")
                            }
                            .disabled(keyFiles.isEmpty)
                        } else {
                            ForEach(gpgIDLines, id: \.self) { line in
                                Text(line)
                                    .font(.caption.monospaced())
                            }
                        }
                    } header: {
                        Text("Store recipients (.gpg-id)")
                    } footer: {
                        Text(gpgIDLines.isEmpty
                             ? "A pass store encrypts to the keys listed in its .gpg-id. Initialize once with your imported keys."
                             : "To change the keys of a store in use, use Re-encrypt store.")
                    }
                }

                if format == .passage {
                    Section {
                        (agePresent
                            ? Text("Identities file present.")
                            : Text("No identities imported. A passage store needs the age identity it was encrypted to."))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        AgeKeyRows(keys: ageKeys) { message = L("Public key copied.") }
                        Button {
                            importingAge = true
                        } label: {
                            Label("Import identities file…", systemImage: "square.and.arrow.down")
                        }
                        .ageIdentitiesImporter(isPresented: $importingAge) { result in
                            message = result
                            refreshKeys()
                        }
                    } header: {
                        Text("Age identities")
                    }
                    // 3.0: the store's key kind; a choice while it is empty.
                    Section {
                        StoreKeysChoice(showMove: true)
                    }
                    .onChange(of: model.storeKeys) { _, _ in refreshKeys() }

                    // 3.0: a key that lives in this iPhone's Secure Enclave.
                    if model.canCreateDeviceKey {
                        Section {
                            Button {
                                confirmingDeviceKey = true
                            } label: {
                                Label("Create device key…", systemImage: "lock.iphone")
                            }
                            .confirmationDialog(
                                "Create a device key?",
                                isPresented: $confirmingDeviceKey,
                                titleVisibility: .visible
                            ) {
                                Button("Create device key") { createDeviceKey() }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text("The key is made inside this iPhone's Secure Enclave and can't be copied or backed up. Using it needs Face ID, Touch ID or your passcode. Your other keys keep working.")
                            }
                            // Shown when nothing outside this iPhone could
                            // open the store yet: back up, or paste a key.
                            .alert("Add a recovery key", isPresented: $askingRecoveryKey) {
                                TextField("age1…", text: $recoveryKey)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                Button("Add and create device key") {
                                    let key = recoveryKey
                                    recoveryKey = ""
                                    createDeviceKey(recoveryKey: key)
                                }
                                Button("Cancel", role: .cancel) { recoveryKey = "" }
                            } message: {
                                Text("A device key can't be backed up, so another key has to be able to open this store first. Back up your keys on the Backup screen, or paste the public key of a key you keep somewhere else, such as on your computer.")
                            }
                        } footer: {
                            Text("A device key protects your store on this iPhone. It is added next to your existing key, which you still need as the way back in if this iPhone is lost.")
                        }
                    }
                }

                // 3.0 (#10): no grace window, for those who want none.
                Section {
                    Toggle("Lock when leaving the app", isOn: $locksOnLeave)
                        .onChange(of: locksOnLeave) { _, on in
                            UnlockGate.locksOnLeave = on
                            // Whoever flips this is inside the unlocked app.
                            if on { UnlockGate.markUnlocked() }
                        }
                } header: {
                    Text("Lock")
                } footer: {
                    Text("PassPony normally stays unlocked for \(Int(UnlockGate.gracePeriod / 60)) minutes after you leave it, and AutoFill shares that time. With this on, it locks as soon as you leave, and AutoFill asks every time.")
                    if !UnlockGate.verifiesOwner {
                        Text("This device has no passcode, so PassPony has nothing to lock with, and passkeys are used without confirming it's you. Set a passcode in the Settings app to change that.")
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    NavigationLink {
                        BackupView()
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Back up and restore keys")
                                Text("Encrypted backup, plain export, restore")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "externaldrive")
                        }
                    }
                    // 3.0 (#10): the keys are in a device backup whatever
                    // the store is; the store only when it is in app storage.
                    Toggle("Keep the store and keys out of device backups", isOn: $skipsDeviceBackup)
                        .onChange(of: skipsDeviceBackup) { _, on in StorePaths.skipsDeviceBackup = on }
                } header: {
                    Text("Backup")
                } footer: {
                    Text("An iCloud or computer backup of this device includes your store and your keys. Only a device key and passkeys kept in the Secure Enclave stay out. Turn this on to leave the store and keys out too. Your git remote or folder and your key backup file are then the only other copies, so make sure you have them.")
                }

                Section {
                    NavigationLink {
                        SshKeyView()
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("SSH key and trusted hosts")
                                Text("For ssh:// and git@host: remotes")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "key.horizontal")
                        }
                    }
                } header: {
                    Text("SSH")
                }

                Section("Maintenance") {
                    Button {
                        reencrypting = true
                    } label: {
                        Label("Re-encrypt store…", systemImage: "arrow.triangle.2.circlepath.circle")
                    }
                    // 3.0: the system's credential exchange, iOS 26 and later.
                    if #available(iOS 26.0, *) {
                        NavigationLink {
                            CredentialExportView()
                        } label: {
                            Label("Export to another app…", systemImage: "square.and.arrow.up.on.square")
                        }
                    }
                }

                // Live in-app override, applied immediately: Text picks it
                // up via the root locale environment (RootView), formatted
                // strings via L(_:). Language names stay in their own
                // language on purpose (verbatim, not localized).
                Section {
                    Picker(selection: $model.language) {
                        Text("System").tag("")
                        Text(verbatim: "English").tag("en")
                        Text(verbatim: "Español").tag("es")
                        Text(verbatim: "Français").tag("fr")
                        Text(verbatim: "Deutsch").tag("de")
                        Text(verbatim: "简体中文").tag("zh-Hans")
                        Text(verbatim: "Português (Brasil)").tag("pt-BR")
                        Text(verbatim: "Русский").tag("ru")
                    } label: {
                        Label("Language", systemImage: "globe")
                    }
                    // Replay the first-run tour. Closing the sheet first
                    // lets RootView swap straight to the carousel; the
                    // interactive slides adapt when the store already has
                    // entries or keys.
                    Button {
                        model.showingSettings = false
                        onboardingCompleted = false
                    } label: {
                        Label("Show welcome tour again", systemImage: "book")
                    }
                }

                Section {
                    LabeledContent("Version", value: appVersion)
                    Link(destination: URL(string: Self.appRepoURL)!) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("PassPony on GitHub")
                                    .foregroundStyle(.primary)
                                Text("The full app source (Apache-2.0).")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "chevron.left.forwardslash.chevron.right")
                        }
                    }
                    Link(destination: URL(string: Self.coreRepoURL)!) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Crypto core on GitHub")
                                    .foregroundStyle(.primary)
                                Text("Open source (Apache-2.0). Inspect the cryptography.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "chevron.left.forwardslash.chevron.right")
                        }
                    }
                    Link(destination: URL(string: "mailto:norsehorse@norsehor.se")!) {
                        Label("Contact", systemImage: "envelope")
                    }
                } header: {
                    Text("About")
                }

                // 3.0: passkeys kept in the Secure Enclave, outside any store.
                // Always there on hardware that can hold one, since the
                // switch that allows them lives on that screen.
                if DevicePasskeys.isAvailable || !DevicePasskeys.all().isEmpty {
                    Section {
                        NavigationLink {
                            DevicePasskeysView()
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Passkeys on this device")
                                    Text("Kept in the Secure Enclave. They don't sync or back up.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "iphone")
                            }
                        }
                    }
                }

                Section {
                    NavigationLink {
                        DiagnosticsView()
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Diagnostics")
                                Text("Version, store, and sync details for a support message. No secrets.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "stethoscope")
                        }
                    }
                } header: {
                    Text("Diagnostics")
                }

                Section {
                    ForEach(Self.otherApps.indices, id: \.self) { index in
                        let app = Self.otherApps[index]
                        Link(destination: URL(string: app.url)!) {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(app.name)
                                        .foregroundStyle(.primary)
                                    Text(app.tagline)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: app.icon)
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                } header: {
                    Text("More from NorseHorse")
                } footer: {
                    Text("Other apps from the same developer.")
                }

            }
            // What an action did, where it can be seen whatever the
            // scroll position (#10: it used to be the last row of a long
            // form). Goes away by itself, or when tapped.
            .safeAreaInset(edge: .bottom) {
                if let message {
                    Text(message)
                        .font(.footnote)
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                        .onTapGesture { self.message = nil }
                        .task(id: message) {
                            try? await Task.sleep(nanoseconds: 6_000_000_000)
                            if !Task.isCancelled { self.message = nil }
                        }
                        .accessibilityAddTraits(.isStaticText)
                }
            }
            // Re-key the form in place on language change: the sheet stays
            // presented, only its content rebuilds in the new language.
            .id(model.language)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $importing,
                allowedContentTypes: [.data, .text],
                allowsMultipleSelection: true
            ) { result in
                importKeys(result)
            }
            .sheet(isPresented: $initializing, onDismiss: { refreshKeys() }) {
                InitializeStoreView()
            }
            .sheet(isPresented: $reencrypting) {
                ReencryptView()
            }
            .onAppear { refreshKeys() }
        }
    }

    // MARK: - About / other apps

    private static let appRepoURL = "https://github.com/norsehorse-dev/PassPonyiOS"
    private static let coreRepoURL = "https://github.com/norsehorse-dev/PassPonyCore"

    /// App names render verbatim (brand names, never translated); taglines
    /// are LocalizedStringKey and resolve through the catalog.
    /// One treatment for every row: the app's symbol in the accent color.
    private static let otherApps: [(name: String, tagline: LocalizedStringKey, icon: String, url: String)] = [
        ("PGPony", "OpenPGP messages, files, and keys", "envelope.fill",
         "https://apps.apple.com/us/app/pgpony/id6759994432"),
        ("AgePony", "File encryption with age", "lock.fill",
         "https://apps.apple.com/app/id6774821172"),
        ("QuorumPony", "Quorum key backup and recovery", "person.3.fill",
         "https://apps.apple.com/us/app/quorumpony-key-backup/id6783608628"),
        ("CarrierPony", "PGP chat and encrypted files", "paperplane.fill",
         "https://apps.apple.com/us/app/carrierpony-pgp-chat-files/id6786930072"),
        ("BurnPony", "Self-destructing encrypted messages", "flame.fill",
         "https://apps.apple.com/us/app/burnpony/id6788513233"),
        ("RelayPony", "Encrypted file transfer", "arrow.left.arrow.right",
         "https://apps.apple.com/us/app/relaypony-file-transfer/id6785085525"),
        // App Store id not available here; the product site, as Android links.
        ("VaultPony", "VeraCrypt-compatible encrypted vaults on your device", "lock.rectangle.stack.fill",
         "https://vaultpony.app"),
        ("ScrubPony", "Strip metadata from photos", "photo",
         "https://apps.apple.com/us/app/scrubpony-strip-metadata/id6803265054"),
        ("TapPony", "Webhooks from NFC tags", "wave.3.right",
         "https://apps.apple.com/us/app/tappony-webhook-automation/id6817057965"),
    ]

    /// Marketing version from the bundle so the displayed version tracks
    /// the real build instead of a hardcoded value.
    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    private func createDeviceKey(recoveryKey: String? = nil) {
        Task {
            do {
                try await model.createDeviceKey(recoveryKey: recoveryKey)
                message = L("Device key created. Re-encrypt so your existing entries can be opened with it.")
                // Existing entries are not addressed to the new key until
                // they are re-encrypted, so offer that right away.
                if !model.entries.isEmpty { reencrypting = true }
            } catch AppModel.DeviceKeyError.needsRecovery {
                askingRecoveryKey = true
            } catch let error as DeviceKeys.RecoveryKeyError {
                // DeviceKeys is app-only, so the shared error table (also
                // built into the AutoFill extension) does not know it.
                message = error.ponyMessage
            } catch {
                message = error.ponyMessage
            }
            refreshKeys()
        }
    }

    private func moveOut() {
        Task {
            switch await model.moveToAppStorage() {
            case .done:
                message = L("Your store is now in PassPony's storage. The folder still has its copy.")
            case .clash(let names):
                let list = names.prefix(5).joined(separator: ", ")
                message = L("Nothing was moved. PassPony's storage already has files with these names: \(list)")
            case .failed(let reason):
                message = L("Nothing was moved: \(reason)")
            }
            refreshKeys()
        }
    }

    private func refreshKeys() {
        PGPKeyStore.ensureDirectory()
        let files = (try? FileManager.default.contentsOfDirectory(
            at: PGPKeyStore.keyDirectory, includingPropertiesForKeys: nil
        )) ?? []
        keyFiles = files.map(\.lastPathComponent).sorted()
        let gpgID = StorePaths.storeRoot(for: .pass).appendingPathComponent(".gpg-id")
        gpgIDLines = (try? String(contentsOf: gpgID, encoding: .utf8))?
            .split(whereSeparator: \.isNewline)
            .map(String.init) ?? []
        // Building the engine is what discovers locked keys — opening the
        // store alone never decrypts, so we must actually load here.
        if format == .pass {
            _ = try? PGPonyEngine(
                keyDirectory: PGPKeyStore.keyDirectory,
                passphrase: PassphraseCache.load()
            )
        }
        lockedKeys = PGPKeyStore.lockedKeyFiles
        agePresent = AgeIdentityStore.hasIdentities
        ageKeys = AgeIdentityStore.publicKeys()
    }

    private func unlockKeys() {
        let attempt = keyPassphrase
        keyPassphrase = ""
        // Load the engine directly with the candidate passphrase, then
        // inspect what's still locked — that's the pass/fail signal.
        _ = try? PGPonyEngine(
            keyDirectory: PGPKeyStore.keyDirectory,
            passphrase: attempt
        )
        let stillLocked = PGPKeyStore.lockedKeyFiles
        if stillLocked.isEmpty {
            PassphraseCache.save(attempt)
            message = L("Key unlocked.")
            model.openStore()
        } else if stillLocked.contains(where: { $0.contains("wrong passphrase") }) {
            message = L("Wrong passphrase.")
        } else {
            // Some keys unlocked, others need a different passphrase.
            PassphraseCache.save(attempt)
            message = L("Unlocked some keys; \(stillLocked.count) still locked.")
            model.openStore()
        }
        lockedKeys = stillLocked
        refreshKeys()
    }

    private func importKeys(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        PGPKeyStore.ensureDirectory()
        var imported = 0
        for url in urls {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let dest = PGPKeyStore.keyDirectory.appendingPathComponent(url.lastPathComponent)
            do {
                let data = try Data(contentsOf: url)
                try data.write(to: dest, options: [.completeFileProtection])
                imported += 1
            } catch {
                message = L("Couldn't import \(url.lastPathComponent).")
            }
        }
        if imported > 0 {
            message = L("Imported \(imported) key files.")
        }
        refreshKeys()
        model.openStore()
    }

    private func deleteKeys(at offsets: IndexSet) {
        for index in offsets {
            let url = PGPKeyStore.keyDirectory.appendingPathComponent(keyFiles[index])
            try? FileManager.default.removeItem(at: url)
        }
        refreshKeys()
        model.openStore()
    }
}
