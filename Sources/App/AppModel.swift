import AgePonyCore
import CryptoKit
import Foundation
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    @Published var entries: [EntryRef] = []
    @Published var searchText = ""
    @Published var syncStatus: SyncStatus?
    @Published var lastError: String?
    /// 2.0 rc4: keys another device added to `.age-recipients` that this
    /// one has not been asked about. The Sync screen asks, one at a time.
    @Published var pendingDeviceKeys: [String] = []

    /// 3.0: what kind of age keys the open passage store uses, and whether
    /// that can still be changed. Nil for a pass store or no store.
    @Published var storeKeys: StoreKeys?

    struct StoreKeys: Equatable {
        let postQuantum: Bool
        /// A classic key sits in a post-quantum store; saving is blocked.
        let blocked: Bool
        /// Empty store listing only this device: the kind is still a choice.
        let canChoose: Bool
    }

    /// Lives here rather than in StoreListView so the Settings sheet's
    /// presentation state sits outside any re-keyed subtree and can never
    /// be dropped by a language-change rebuild.
    @Published var showingSettings = false

    /// In-app language override ("" follows the system). Published so the
    /// root view rebuilds the moment the Settings picker changes it; the
    /// didSet persists the choice and re-points this process's lookups.
    @Published var language: String = AppLanguage.current {
        didSet {
            guard language != oldValue else { return }
            AppLanguage.select(language)
        }
    }

    /// 3.0: where the open format's store lives; set by `openStore`.
    @Published var storeLocation: StoreLocation = .appStorage
    /// 3.0: the store's folder cannot be reached. Nothing is open.
    @Published var folderLost = false

    /// The folder's name, for a folder store.
    var folderName: String? {
        if case .folder(let url) = storeLocation { return url.lastPathComponent }
        return nil
    }

    var format: StoreFormat { StorePaths.currentFormat }
    private(set) var store: PassStore?
    private(set) var git: GitSync?

    var engine: CryptoBackend { EngineProvider.engine(for: format) }

    var visibleEntries: [EntryRef] {
        let base = entries.filter { !$0.hidden }
        guard !searchText.isEmpty else { return base }
        let needle = searchText.lowercased()
        return base.filter { $0.name.lowercased().contains(needle) }
    }

    func openStore() {
        do {
            let location = StorePaths.location(for: format)
            storeLocation = location
            let root: URL
            switch location {
            case .appStorage:
                root = StorePaths.appStorageRoot(for: format)
                try FileManager.default.createDirectory(
                    at: root, withIntermediateDirectories: true
                )
            case .folder(let url):
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                      isDirectory.boolValue else {
                    closeLostFolder()
                    return
                }
                root = url
            case .lostFolder:
                closeLostFolder()
                return
            }
            folderLost = false
            let inAppStorage = location == .appStorage
            let store = try PassStore.open(root: root.path, format: format)
            self.store = store
            #if DEBUG
            // Demo seeding is passage-only; pass stores start from imported
            // keys and a real .gpg-id. Held back until the tour is done so
            // the onboarding import/try slides see a genuinely empty store.
            // Never into a folder: that one belongs to the person.
            // Nor into a store that has a remote (PassPonyAndroid #20): a
            // clone with no entries yet met every other condition, and
            // the seeded files, written without a commit, left it unable
            // to sync in either direction.
            if inAppStorage, format == .passage,
               UserDefaults.standard.bool(forKey: "passpony.onboardingCompleted"),
               !Self.hasRemote(root) {
                if try store.entries().isEmpty { try seedDemoStore(store) }
                // Screenshots want a remote on the Sync screen. The store
                // lives in the app group, which outlasts a reinstall, so a
                // simulator the app was run on by hand already has demo
                // entries and no remote: give it one here too, not only
                // when the entries were seeded on this launch.
                if ProcessInfo.processInfo.arguments.contains("-seedDemoStore") {
                    Self.giveDemoStoreARemote(root: root, format: format)
                    self.store = try PassStore.open(root: root.path, format: format)
                }
            }
            #endif
            // A folder store has no git, even when the folder holds a
            // .git from a desktop: it syncs through its folder.
            self.git = nil
            if inAppStorage { self.git = try? GitSync.open(root: root.path) }
            // 3.0: see DeviceKeys.pinPostQuantum. Best effort; a store it
            // could not pin still opens. Loading the engine first is what
            // creates the identities file on a fresh install.
            if format == .passage, let opened = self.store {
                _ = engine
                DeviceKeys.pinPostQuantum(store: opened, git: git)
            }
            #if DEBUG
            // Screenshots: on a fresh simulator the identities file was
            // made just above, which marks the keys as not backed up again
            // after PassPonyApp.init said they were. Say so once more, or
            // the backup banner sits on top of the store list.
            if ProcessInfo.processInfo.arguments.contains("-seedDemoStore") {
                KeyBackupState.markBackedUp()
            }
            #endif
            refresh()
            rebuildPasskeyIndex()
            StorePaths.applyBackupChoice()
            // 3.0: a folder store has no sync step to hang this on, so
            // this phone lists its key, and looks for keys other devices
            // added, whenever the store is opened.
            if !inAppStorage, format == .passage, !folderLost {
                Task { await joinRecipients() }
            }
        } catch {
            lastError = error.ponyMessage
        }
    }

    /// 3.0: look at a folder store again, because whatever syncs the
    /// folder may have changed it while the app was away. Called when the
    /// app comes back to the front and from the list's Reload. Nothing
    /// watches the folder. A no-op for a store in PassPony's storage.
    func reloadFolderStore() async {
        guard storeLocation != .appStorage else { return }
        if store == nil || folderLost {
            openStore()
            return
        }
        refresh()
        if folderLost { return }
        rebuildPasskeyIndex()
        if format == .passage { await joinRecipients() }
    }

    /// 3.0: back in the foreground with a store in app storage. The
    /// AutoFill extension writes there too (a new passkey, #10), so read
    /// the entry list again. A folder store has `reloadFolderStore`.
    ///
    /// Only the list, and only when it changed. `refresh` also replaces
    /// every identity iOS holds for AutoFill, and doing that on each
    /// return left a moment in which a sign-in right afterwards found no
    /// passkey. The extension registers what it saves by itself.
    func refreshAfterReturn() {
        StorePaths.applyBackupChoice()
        guard storeLocation == .appStorage, let store else { return }
        guard let now = try? store.entries(), now != entries else { return }
        entries = now
    }

    /// 3.0: the entry this one is a sync tool's conflict copy of, or nil.
    func conflictCopy(of name: String) -> ConflictCopy? {
        conflictOf(name: name)
    }

    /// 3.0: keep a conflict copy as the entry it is a copy of. The copy is
    /// read first, so an unreadable one changes nothing; then it is saved
    /// under the original name and the copy is removed.
    func keepConflictCopy(_ copy: String) -> Bool {
        guard let store, let original = conflictOf(name: copy)?.original else { return false }
        do {
            var content = try store.readEntry(name: copy, backend: engine)
            defer { content.resetBytes(in: 0..<content.count) }
            try store.writeEntry(name: original, content: content, backend: engine)
            try store.removeEntry(name: copy)
            try? git?.commitPaths(
                paths: [fileName(original), fileName(copy)],
                message: commitMessageEdit(name: original)
            )
            PasskeyIndex.updateEntry(original, content: content, format: format)
            PasskeyIndex.updateEntry(copy, content: nil, format: format)
            refresh()
            return true
        } catch {
            lastError = error.ponyMessage
            return false
        }
    }

    /// The folder is gone or PassPony lost access to it: show nothing
    /// rather than another store.
    private func closeLostFolder() {
        store = nil
        git = nil
        entries = []
        syncStatus = nil
        storeKeys = nil
        folderLost = true
    }

    /// 3.0: open the folder the person picked as this format's store.
    /// Nothing is copied or moved.
    /// A folder that already holds a store of the other format is opened
    /// as what it is, so this can change the selected format.
    /// False when PassPony could not keep access to the folder.
    @discardableResult
    func useFolder(_ url: URL, asFormat: StoreFormat? = nil) -> Bool {
        let target = asFormat ?? format
        do {
            try StorePaths.setFolder(url, for: target)
        } catch {
            return false
        }
        if target != format {
            StorePaths.currentFormat = target
            objectWillChange.send()
        }
        openStore()
        return true
    }

    /// How many entries `format`'s store holds in PassPony's storage, when
    /// that is where it lives now: what a move into a folder would carry.
    /// Zero when that format is already a folder store.
    func movableEntryCount(for format: StoreFormat) -> Int {
        guard StorePaths.location(for: format) == .appStorage else { return 0 }
        let root = StorePaths.appStorageRoot(for: format)
        guard FileManager.default.fileExists(atPath: root.path),
              let store = try? PassStore.open(root: root.path, format: format) else { return 0 }
        return ((try? store.entries()) ?? []).count
    }

    /// 3.0: move `asFormat`'s store from PassPony's storage into the
    /// folder. The files are copied and checked (`StoreMove.copy`); only
    /// then does the store switch to the folder, and only after it opened
    /// there is the copy in PassPony's storage removed, `.git` included: a
    /// folder store has no git, so the history and the remote setting do
    /// not come along.
    func moveIntoFolder(_ url: URL, asFormat: StoreFormat) async -> StoreMove.Outcome {
        let root = StorePaths.appStorageRoot(for: asFormat)
        let outcome = await Task.detached(priority: .userInitiated) {
            StoreMove.copy(from: root, to: url)
        }.value
        guard case .done = outcome else { return outcome }
        guard useFolder(url, asFormat: asFormat) else {
            return .failed(L("PassPony couldn't get access to that folder."))
        }
        if store != nil, storeLocation != .appStorage {
            try? FileManager.default.removeItem(at: root)
        }
        return outcome
    }

    /// 3.0: copy the folder store into PassPony's storage and use that
    /// from now on. The folder keeps its copy: deleting it here would
    /// delete it on every device the folder syncs to.
    func moveToAppStorage() async -> StoreMove.Outcome {
        guard case .folder(let url) = storeLocation else {
            return .failed(L("The store's folder is no longer available."))
        }
        let root = StorePaths.appStorageRoot(for: format)
        let outcome = await Task.detached(priority: .userInitiated) { () -> StoreMove.Outcome in
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            return StoreMove.copy(from: url, to: root)
        }.value
        if case .done = outcome { useAppStorage() }
        return outcome
    }

    /// 3.0: back to PassPony's own storage for this format. The folder
    /// and its files stay as they are.
    func useAppStorage() {
        StorePaths.clearFolder(for: format)
        openStore()
    }

    func refresh() {
        guard let store else { return }
        // 3.0: the folder went away while the store was open. Stop
        // showing entries that can no longer be read.
        if case .folder(let url) = storeLocation {
            var isDirectory: ObjCBool = false
            if !FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
                || !isDirectory.boolValue {
                closeLostFolder()
                return
            }
        }
        do {
            entries = try store.entries()
            syncStatus = try? git?.status()
            storeKeys = format == .passage
                ? StoreKeys(
                    postQuantum: DeviceKeys.postQuantum(store: store),
                    blocked: DeviceKeys.listedType(store) == .mixed,
                    canChoose: entries.isEmpty && DeviceKeys.canChooseKind(store: store)
                )
                : nil
            AutofillIdentities.sync(entries: entries)
        } catch {
            lastError = error.ponyMessage
        }
    }

    func readEntry(_ name: String) throws -> Data {
        guard let store else { throw StoreError.NoStore }
        return try store.readEntry(name: name, backend: engine)
    }

    /// Returns false (with `lastError` set) when the entry wasn't written,
    /// so a sheet can stay open and say why instead of closing on nothing.
    @discardableResult
    func saveEntry(name: String, content: Data, isNew: Bool) -> Bool {
        guard let store else {
            lastError = StoreError.NoStore.ponyMessage
            return false
        }
        do {
            try store.writeEntry(name: name, content: content, backend: engine)
            let file = "\(name).\(format == .passage ? "age" : "gpg")"
            let message = isNew ? commitMessageAdd(name: name)
                                : commitMessageEdit(name: name)
            try? git?.commitPaths(paths: [file], message: message)
            PasskeyIndex.updateEntry(name, content: content, format: format)
            refresh()
            return true
        } catch {
            lastError = error.ponyMessage
            return false
        }
    }

    enum AddResult { case saved, exists, failed }

    /// 3.0: save a brand-new entry without ever replacing one. `.exists`
    /// means an entry with that name is already there, including one that
    /// arrived in the folder after the list was last loaded; the caller
    /// asks before replacing it with `saveEntry`.
    func addEntry(name: String, content: Data) -> AddResult {
        guard let store else {
            lastError = StoreError.NoStore.ponyMessage
            return .failed
        }
        do {
            try store.addEntry(name: name, content: content, backend: engine)
            try? git?.commitPaths(paths: [fileName(name)], message: commitMessageAdd(name: name))
            PasskeyIndex.updateEntry(name, content: content, format: format)
            refresh()
            return .saved
        } catch StoreError.EntryExists {
            return .exists
        } catch {
            lastError = error.ponyMessage
            return .failed
        }
    }

    struct ImportOutcome {
        var added = 0
        var replaced = 0
        var merged = 0
        var skipped = 0
        var failed = 0
    }

    /// 3.0: write the logins picked from another password manager's
    /// export, one commit each. A new name is added. A name that is taken
    /// follows `onExisting`: left alone, replaced by `content`, or read,
    /// passed through `merge` and saved (left alone when that changes
    /// nothing). A failure is counted and does not stop the rest. The
    /// store is not safe to use from two threads, so this stays on the
    /// main one and steps aside every few entries to let `progress` show.
    func importEntries(
        _ items: [(name: String, content: Data, merge: (Data) -> Data)],
        onExisting: ImportConflict,
        progress: (Int) -> Void
    ) async -> ImportOutcome {
        var outcome = ImportOutcome()
        guard let store else {
            lastError = StoreError.NoStore.ponyMessage
            outcome.failed = items.count
            return outcome
        }
        for (index, item) in items.enumerated() {
            progress(index)
            if index % 5 == 4 { await Task.yield() }
            do {
                do {
                    try store.addEntry(name: item.name, content: item.content, backend: engine)
                    try? git?.commitPaths(paths: [fileName(item.name)], message: commitMessageAdd(name: item.name))
                    PasskeyIndex.updateEntry(item.name, content: item.content, format: format)
                    outcome.added += 1
                } catch StoreError.EntryExists {
                    let content: Data
                    switch onExisting {
                    case .skip:
                        outcome.skipped += 1
                        continue
                    case .replace:
                        content = item.content
                    case .merge:
                        let old = try store.readEntry(name: item.name, backend: engine)
                        content = item.merge(old)
                        if content == old {
                            outcome.skipped += 1
                            continue
                        }
                    }
                    try store.writeEntry(name: item.name, content: content, backend: engine)
                    try? git?.commitPaths(paths: [fileName(item.name)], message: commitMessageEdit(name: item.name))
                    PasskeyIndex.updateEntry(item.name, content: content, format: format)
                    if onExisting == .merge { outcome.merged += 1 } else { outcome.replaced += 1 }
                }
            } catch {
                lastError = error.ponyMessage
                outcome.failed += 1
            }
        }
        refresh()
        return outcome
    }

    /// Import any logins Umbra handed off via the shared inbox: encrypt
    /// each into the store, commit, and clear it. Writing needs only the
    /// store's recipients (public keys), so this runs without an unlock.
    func importInbox() {
        guard let store, !CredentialInbox.isEmpty else { return }
        let pending = CredentialInbox.pending()
        guard !pending.isEmpty else { return }

        var imported = false
        let ext = format == .passage ? "age" : "gpg"
        for cred in pending {
            let name = uniqueEntryName(base: "web/\(cred.host)")
            var body = cred.password + "\n"
            if !cred.username.isEmpty { body += "username: \(cred.username)\n" }
            if !cred.url.isEmpty { body += "url: \(cred.url)\n" }
            do {
                try store.writeEntry(name: name, content: Data(body.utf8), backend: engine)
                try? git?.commitPaths(paths: ["\(name).\(ext)"], message: commitMessageAdd(name: name))
                CredentialInbox.remove(id: cred.id)
                imported = true
            } catch {
                // Leave the item in the inbox to retry on the next launch.
                lastError = error.ponyMessage
            }
        }
        if imported { refresh() }
    }

    /// A store path that does not collide with an existing entry.
    private func uniqueEntryName(base: String) -> String {
        guard let store else { return base }
        if !store.hasEntry(name: base) { return base }
        var i = 2
        while store.hasEntry(name: "\(base)-\(i)") { i += 1 }
        return "\(base)-\(i)"
    }

    /// Move/rename. Core semantics: passage always re-encrypts the moved
    /// entry; pass re-encrypts only when the resolved key set differs.
    func moveEntry(from: String, to: String) -> Bool {
        guard let store else { return false }
        // 3.0: a move never lands on top of another entry.
        if store.hasEntry(name: to) {
            lastError = L("An entry named \(to) already exists.")
            return false
        }
        do {
            try store.moveEntry(from: from, to: to, backend: engine)
            let ext = format == .passage ? "age" : "gpg"
            try? git?.commitPaths(
                paths: ["\(from).\(ext)", "\(to).\(ext)"],
                message: commitMessageRename(from: from, to: to)
            )
            PasskeyIndex.renameEntry(from: from, to: to, format: format)
            refresh()
            return true
        } catch {
            lastError = error.ponyMessage
            return false
        }
    }

    // MARK: - 2.0 rc1: HOTP, Authenticator import, keys backup

    func hasEntry(_ name: String) -> Bool {
        store?.hasEntry(name: name) ?? false
    }

    private func fileName(_ name: String) -> String {
        "\(name).\(format == .passage ? "age" : "gpg")"
    }

    /// Next HOTP code, pass-otp style: the counter is advanced and the
    /// entry written and committed ("Increment HOTP counter for <name>.")
    /// before the code is returned, so a code is never shown whose counter
    /// was not saved.
    func advanceHotp(name: String, content: Data) throws -> HotpAdvance {
        guard let store else { throw StoreError.NoStore }
        let next = try entryHotpNext(content: content)
        try store.writeEntry(name: name, content: next.content, backend: engine)
        try? git?.commitPaths(paths: [fileName(name)], message: commitMessageHotpIncrement(name: name))
        refresh()
        return next
    }

    /// Write OTP-only entries (the URI as the whole entry, what
    /// `pass otp insert` writes), one commit each with pass-otp's message.
    /// Returns how many were written before any failure, which is rethrown.
    func addOtpEntries(_ items: [(name: String, uri: String)]) throws -> Int {
        guard let store else { throw StoreError.NoStore }
        var written = 0
        defer { refresh() }
        for item in items {
            try store.writeEntry(name: item.name, content: Data("\(item.uri)\n".utf8), backend: engine)
            try? git?.commitPaths(paths: [fileName(item.name)], message: commitMessageOtpAdd(name: item.name))
            written += 1
        }
        return written
    }

    /// Import an identities file (plain or passphrase-protected) for the
    /// passage store and reopen so entries waiting on that key decrypt. The
    /// scrypt work runs off the main actor.
    func importAgeIdentities(_ data: Data, passphrase: String?) async throws -> AgeIdentityStore.ImportResult {
        let result = try await Task.detached(priority: .userInitiated) {
            try AgeIdentityStore.importIdentitiesFile(data, passphrase: passphrase)
        }.value
        openStore()
        return result
    }

    /// An encrypted `.passpony` backup of every key on this device: the age
    /// identities file and each file in pgp-keys/, encrypted to the
    /// canonical recovery code (see PassPonyCore docs/BACKUP.md).
    func buildBackup(recoveryCode: String) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            var sections: [BackupSection] = []
            if let text = AgeIdentityStore.exportText() {
                sections.append(BackupSection(kind: backupKindAgeIdentities(), name: "", data: Data(text.utf8)))
            }
            if let key = SshKeyStore.load() {
                sections.append(BackupSection(kind: backupKindSshPrivateKey(), name: "", data: Data(key.privateKey.utf8)))
            }
            let keyFiles = (try? FileManager.default.contentsOfDirectory(
                at: PGPKeyStore.keyDirectory, includingPropertiesForKeys: nil
            )) ?? []
            for url in keyFiles.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                if let data = try? Data(contentsOf: url) {
                    sections.append(BackupSection(kind: backupKindPgpSecretKey(), name: url.lastPathComponent, data: data))
                }
            }
            var plaintext = backupEncode(sections: sections)
            defer { plaintext.resetBytes(in: 0..<plaintext.count) }
            return try Age.encrypt(plaintext: plaintext, passphrase: recoveryCode)
        }.value
    }

    struct RestoreResult {
        var identitiesAdded = 0
        var identitiesPresent = 0
        var pgpKeysAdded = 0
        var pgpKeysPresent = 0
        var unknownSections = 0
        /// The backup's SSH key became this app's key (it had none).
        var sshKeyRestored = false
        /// The backup's SSH key differs from the one this app has; the
        /// caller asks before `replaceSshKey`. Nothing was changed yet.
        var sshKeyToConfirm: SshKey?
    }

    /// Restore a `.passpony` backup with the canonical recovery code. Age
    /// identities are merged, never replacing what is here; a PGP key file
    /// is added unless an identical one is present, and a different file
    /// under the same name is kept beside it. A wrong code or a damaged
    /// backup throws before anything is written.
    func restoreBackup(_ data: Data, recoveryCode: String) async throws -> RestoreResult {
        let result = try await Task.detached(priority: .userInitiated) { () throws -> RestoreResult in
            var plaintext = try AgeIdentityStore.decryptWithPassphrase(data, passphrase: recoveryCode)
            let sections: [BackupSection]
            do {
                sections = try backupDecode(plaintext: plaintext)
            } catch {
                plaintext.resetBytes(in: 0..<plaintext.count)
                throw error
            }
            plaintext.resetBytes(in: 0..<plaintext.count)
            var r = RestoreResult()
            for section in sections {
                switch section.kind {
                case backupKindAgeIdentities():
                    let text = String(decoding: section.data, as: UTF8.self)
                    let imported = try AgeIdentityStore.importIdentities(text)
                    r.identitiesAdded += imported.added
                    r.identitiesPresent += imported.alreadyPresent
                case backupKindPgpSecretKey():
                    if try AppModel.restorePgpKey(name: section.name, data: section.data) {
                        r.pgpKeysAdded += 1
                    } else {
                        r.pgpKeysPresent += 1
                    }
                case backupKindSshPrivateKey():
                    guard let restored = try? sshImportKey(data: section.data, passphrase: nil) else {
                        r.unknownSections += 1
                        continue
                    }
                    let current = SshKeyStore.load()
                    if current == nil && !SshKeyStore.hasKey {
                        try SshKeyStore.save(restored)
                        r.sshKeyRestored = true
                    } else if current?.fingerprint != restored.fingerprint {
                        r.sshKeyToConfirm = restored
                    }
                default:
                    r.unknownSections += 1
                }
            }
            return r
        }.value
        if result.identitiesAdded == 0, result.identitiesPresent > 0,
           result.identitiesPresent == AgeIdentityStore.identityCount() {
            KeyBackupState.markBackedUp()
        }
        openStore()
        return result
    }

    /// True when written, false when an identical file was already there.
    nonisolated private static func restorePgpKey(name: String, data: Data) throws -> Bool {
        PGPKeyStore.ensureDirectory()
        let safe = URL(fileURLWithPath: name.isEmpty ? "restored-key.asc" : name).lastPathComponent
        let base = (safe as NSString).deletingPathExtension
        let ext = (safe as NSString).pathExtension
        var target = PGPKeyStore.keyDirectory.appendingPathComponent(safe)
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            if (try? Data(contentsOf: target)) == data { return false }
            let candidate = ext.isEmpty ? "\(base)-restored-\(n)" : "\(base)-restored-\(n).\(ext)"
            target = PGPKeyStore.keyDirectory.appendingPathComponent(candidate)
            n += 1
        }
        try data.write(to: target, options: [.completeFileProtection])
        return true
    }

    /// The user chose the backup's SSH key over the one this app had.
    func replaceSshKey(_ key: SshKey) throws {
        try SshKeyStore.save(key)
    }

    /// Pin an SSH host's key after the user confirmed its fingerprint
    /// (from `GitError.UnknownHostKey`); the caller then retries.
    func trustHost(_ host: String, key: HostKey) throws {
        try SshKeyStore.trust(host: host, key: key)
    }

    // MARK: - 2.0 rc4: devices sharing a store

    /// List this device in `.age-recipients` (committing and pushing when
    /// that changed anything), then look for keys other devices added. A
    /// failed push leaves the commit for the next Push; the sync itself
    /// already succeeded.
    func joinRecipients() async {
        guard let store else { return }
        let git = self.git
        let format = self.format
        let pending = await Task.detached(priority: .userInitiated) { () -> [String] in
            if DeviceKeys.join(format: format, store: store, git: git) {
                git?.setSsh(ssh: SshKeyStore.config())
                try? git?.push()
            }
            return DeviceKeys.pending(format: format, store: store)
        }.value
        pendingDeviceKeys = pending
        refresh()
    }

    /// After a clone: the keys already listed are the store's own choice.
    func joinAfterClone() async {
        if let store { DeviceKeys.baseline(format: format, store: store) }
        await joinRecipients()
    }

    /// The person recognized `key`: re-encrypt what this device can read,
    /// commit, push.
    func approveDeviceKey(_ key: String) async throws -> ReencryptReport {
        guard let store else { throw StoreError.NoStore }
        let git = self.git
        let format = self.format
        let backend = engine
        let (report, pending) = try await Task.detached(priority: .userInitiated) { () -> (ReencryptReport, [String]) in
            let report = try DeviceKeys.approve(format: format, store: store, backend: backend, git: git, key: key)
            if !report.rewritten.isEmpty {
                git?.setSsh(ssh: SshKeyStore.config())
                try git?.push()
            }
            return (report, DeviceKeys.pending(format: format, store: store))
        }.value
        pendingDeviceKeys = pending
        refresh()
        return report
    }

    /// The person did not recognize `key`: take it out of the file, push.
    func removeDeviceKey(_ key: String) async throws {
        guard let store else { throw StoreError.NoStore }
        let git = self.git
        let format = self.format
        let pending = try await Task.detached(priority: .userInitiated) { () -> [String] in
            try DeviceKeys.remove(format: format, store: store, git: git, key: key)
            git?.setSsh(ssh: SshKeyStore.config())
            try git?.push()
            return DeviceKeys.pending(format: format, store: store)
        }.value
        pendingDeviceKeys = pending
        refresh()
    }

    /// "Later": stop asking until the next sync.
    func deferDeviceKeys() {
        pendingDeviceKeys = []
    }

    /// 3.0: make the empty passage store post-quantum or classic. A no-op
    /// once the store has entries or lists another device's key; changing
    /// an existing store is a migration, which is its own flow.
    func chooseStoreKeys(postQuantum: Bool) {
        guard let store, format == .passage, storeKeys?.canChoose == true else { return }
        DeviceKeys.chooseKind(store: store, git: git, postQuantum: postQuantum)
        refresh()
    }

    // MARK: - 3.0: moving a classic store to post-quantum keys

    /// True when the identities file holds a post-quantum key: one a keys
    /// backup carries. A device key does not count here, since the point
    /// is a key that survives losing this iPhone.
    var hasPostQuantumKey: Bool {
        !AgeIdentityStore.softwareRecipients(postQuantum: true).isEmpty
    }

    /// Give this device a post-quantum identity ahead of moving the store,
    /// so the keys backup made before the move already holds it. The store
    /// itself is not touched.
    func createPostQuantumKey() {
        AgeIdentityStore.ensureIdentity(postQuantum: true)
    }

    /// Folders that stop a move; see `DeviceKeys.classicFolders`.
    func postQuantumBlockers() async -> [String] {
        guard format == .passage else { return [] }
        return await Task.detached { DeviceKeys.classicFolders() }.value
    }

    /// Entries not yet on post-quantum keys; see `AgeHeader.classicEntries`.
    func classicEntryCount() async -> Int {
        guard format == .passage else { return 0 }
        return await Task.detached {
            AgeHeader.classicEntries(root: StorePaths.storeRoot(for: .passage))
        }.value
    }

    /// Move the open passage store to post-quantum keys, or finish a move;
    /// see `DeviceKeys.moveToPostQuantum`. Pushes when it can; a failed
    /// push leaves the commit for the next Push.
    func moveToPostQuantum() async throws -> ReencryptReport {
        guard let store, format == .passage else { throw StoreError.NoStore }
        let git = self.git
        let backend = engine
        let (report, pending) = try await Task.detached(priority: .userInitiated) { () -> (ReencryptReport, [String]) in
            let report = try DeviceKeys.moveToPostQuantum(store: store, backend: backend, git: git)
            git?.setSsh(ssh: SshKeyStore.config())
            _ = try? git?.push()
            return (report, DeviceKeys.pending(format: .passage, store: store))
        }.value
        pendingDeviceKeys = pending
        refresh()
        return report
    }

    // MARK: - 3.0: device key (Secure Enclave)

    enum DeviceKeyError: Error {
        /// Nothing outside this phone could read the store if it were lost.
        case needsRecovery
    }

    /// True when Settings should offer to create a device key: a passage
    /// store is open, this device has an Enclave, and it has no device key
    /// of the store's kind yet.
    var canCreateDeviceKey: Bool {
        guard let keys = storeKeys, format == .passage, EnclaveAgeIdentity.isAvailable else { return false }
        return !EnclaveAgeIdentity.exists(postQuantum: keys.postQuantum)
    }

    /// Make this device's Secure Enclave key for the open store's kind,
    /// list it in `.age-recipients` and push. Refused until a key that
    /// lives somewhere else can read the store: a backed-up software
    /// identity, another device's key already listed, or a recovery key
    /// pasted with the request. A device key
    /// cannot be backed up, so without that a lost phone is a lost store.
    func createDeviceKey(recoveryKey: String? = nil) async throws {
        guard let store, format == .passage else { throw StoreError.NoStore }
        // A pasted recovery key is the third way to satisfy the rule
        // below: once listed, it is a key that lives somewhere else.
        if let recoveryKey {
            try DeviceKeys.addRecoveryKey(recoveryKey, store: store, backend: engine, git: git)
        }
        let postQuantum = DeviceKeys.postQuantum(store: store)
        let software = AgeIdentityStore.softwareRecipients(postQuantum: postQuantum)
        let own = DeviceKeys.ownKeys()
        let listed = ((try? store.rootRecipients()) ?? nil).map { recipientsIn(text: $0) } ?? []
        let elsewhere = listed.contains { !own.contains($0) }
        guard (KeyBackupState.backedUp && !software.isEmpty) || elsewhere else {
            throw DeviceKeyError.needsRecovery
        }
        _ = try EnclaveAgeIdentity.create(postQuantum: postQuantum)
        await joinRecipients()
    }

    /// True for a pending key that can only be removed; see `DeviceKeys.outdated`.
    func isOutdatedDeviceKey(_ key: String) -> Bool {
        guard let store else { return false }
        return DeviceKeys.outdated(store: store, key: key)
    }

    // MARK: - 2.0 rc3: passkeys

    /// Rebuild the passkey index from every entry, off the main actor, then
    /// re-register identities with iOS. Runs on every store open, which
    /// covers a clone, a format switch and a key import (entries that only
    /// just became readable), and after a sync brings in changes.
    func rebuildPasskeyIndex() {
        let format = self.format
        // 3.0: rebuilding decrypts every entry. With a device key that
        // needs the owner, so wait for the unlock (which calls this again)
        // and keep the index as it is meanwhile; never prompt from a
        // background task or replace the index with partial results.
        if UnlockGate.deviceKeyNeedsUnlock { return }
        Task.detached(priority: .utility) {
            let root = StorePaths.storeRoot(for: format).path
            guard let store = try? PassStore.open(root: root, format: format) else { return }
            PasskeyIndex.rebuild(store: store, backend: EngineProvider.engine(for: format), format: format)
            await MainActor.run { self.refresh() }
        }
    }

    /// Delete one passkey from an entry: rewrite the entry without that
    /// line, commit, update the index. Returns the new content so the
    /// detail screen shows it without decrypting again.
    func removePasskey(name: String, content: Data, credentialId: Data) throws -> Data {
        guard let store else { throw StoreError.NoStore }
        let next = entryRemovePasskey(content: content, credentialId: credentialId)
        try store.writeEntry(name: name, content: next, backend: engine)
        try? git?.commitPaths(paths: [fileName(name)], message: commitMessagePasskeyRemove(name: name))
        PasskeyIndex.updateEntry(name, content: next, format: format)
        refresh()
        return next
    }

    func markKeysBackedUp() {
        KeyBackupState.markBackedUp()
        objectWillChange.send()
    }

    func deleteEntry(_ name: String) {
        guard let store else { return }
        do {
            try store.removeEntry(name: name)
            let file = "\(name).\(format == .passage ? "age" : "gpg")"
            try? git?.commitPaths(paths: [file], message: commitMessageRemove(name: name))
            PasskeyIndex.updateEntry(name, content: nil, format: format)
            refresh()
        } catch {
            lastError = error.ponyMessage
        }
    }

    #if DEBUG
    /// App Store screenshots: make the demo store a git clone with nothing
    /// to push and an example SSH remote, so Sync shows a configured store.
    /// The store is committed in a scratch folder, cloned into place (which
    /// sets up the tracking branch), then pointed at a remote that is never
    /// contacted. On any failure the plain demo store is put back.
    private static func giveDemoStoreARemote(root: URL, format: StoreFormat) {
        let fm = FileManager.default
        let origin = StorePaths.container.appendingPathComponent("demo-origin", isDirectory: true)
        try? fm.removeItem(at: origin)
        do {
            try fm.moveItem(at: root, to: origin)
            _ = try GitSync.`init`(root: origin.path, format: format)
            _ = try GitSync.cloneWithSsh(url: origin.path, dest: root.path, depth: nil, ssh: SshKeyStore.config())
            try GitSync.open(root: root.path).setRemote(url: "git@git.example.com:pony/passwords.git")
        } catch {
            if !fm.fileExists(atPath: root.path) { try? fm.moveItem(at: origin, to: root) }
        }
    }

    /// Screenshot-grade demo store: enough folders and entries to look
    /// lived-in, TOTP on several so the ring shows, usernames and urls on
    /// most. Every credential is fake. DEBUG builds only, passage only,
    /// seeded once into an empty store after the tour completes.
    /// True when the store at `root` is a git repository with a remote:
    /// a clone, or a store that has been published. Read from git's own
    /// config file, so it needs no open repository.
    private static func hasRemote(_ root: URL) -> Bool {
        let config = (try? String(contentsOf: root.appendingPathComponent(".git/config"), encoding: .utf8)) ?? ""
        return config.split(whereSeparator: \.isNewline)
            .contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("[remote ") }
    }

    private func seedDemoStore(_ store: PassStore) throws {
        let demo: [(String, String)] = [
            ("web/github.com", "tr0ut-mantle-vivid-42\nusername: pony\nurl: github.com\notpauth://totp/GitHub:pony?secret=JBSWY3DPEHPK3PXP&issuer=GitHub\n"),
            ("web/gitlab.com", "brindle-ox-cardigan-7\nusername: pony\nurl: gitlab.com\n"),
            ("web/google.com", "quartz-lantern-mirth-19\nusername: pony.rider\notpauth://totp/Google:pony.rider?secret=NBSWY3DPO5XXE3DE&issuer=Google\n"),
            ("web/amazon.com", "saddle-comet-birch-88\nusername: pony@example.com\nurl: amazon.com\n"),
            ("web/netflix.com", "velvet-abacus-north-3\nusername: pony@example.com\n"),
            ("web/reddit.com", "gable-onyx-pretzel-51\nusername: pony_rider\n"),
            ("web/wikipedia.org", "ember-latch-copper-24\nusername: PonyRider\n"),
            ("mail/fastmail.com", "battery-staple-orchard-6\nusername: pony@example.com\notpauth://totp/Fastmail:pony?secret=MFRGGZDFMZTWQ2LK&issuer=Fastmail\n"),
            ("mail/proton.me", "walnut-frost-gallop-77\nusername: pony@proton.me\n"),
            ("finance/paypal.com", "cinder-maple-quill-30\nusername: pony@example.com\notpauth://totp/PayPal:pony?secret=JBSWY3DPEHPK3PXQ&issuer=PayPal\n"),
            ("finance/wise.com", "harbor-tulip-anvil-12\nusername: pony@example.com\n"),
            ("finance/bank.example", "hunter2-but-much-longer\nurl: bank.example\nnote: ask branch for wire limits\n"),
            ("work/vpn", "juniper-cobalt-relay-9\nusername: ppony\n"),
            ("work/vpn-2fa", "otpauth://totp/Work%20VPN:ppony?secret=JBSWY3DPEHPK3PXQ&issuer=Work%20VPN\n"),
            ("work/slack.com", "pommel-drift-signal-64\nusername: pony@example.com\nurl: slack.com\n"),
            ("work/jira.example.com", "griffin-mortar-plume-28\nusername: ppony\n"),
            ("wifi/home", "pony-passphrase-9000\n"),
            ("wifi/office", "stable-gateway-4242\n"),
            ("dev/registry.example.com", "tarpit-nimbus-octave-55\nusername: pony-dev\n"),
        ]
        for (name, content) in demo {
            var bytes = Data(content.utf8)
            // A passkey for the GitHub entry, so the passkeys section shows
            // up in screenshots; made like a real registration.
            if name == "web/github.com" {
                let key = P256.Signing.PrivateKey()
                let point = key.publicKey.rawRepresentation
                if let passkey = try? passkeyRegister(
                    rpId: "github.com",
                    userHandle: Data("pony".utf8),
                    username: "pony",
                    userDisplayName: "pony",
                    keyPkcs8: key.derRepresentation,
                    x: Data(point.prefix(32)),
                    y: Data(point.suffix(32)),
                    userVerified: true
                ) {
                    bytes = entryAddPasskey(content: bytes, value: passkey.value)
                }
            }
            try store.writeEntry(name: name, content: bytes, backend: engine)
        }
    }
    #endif
}
