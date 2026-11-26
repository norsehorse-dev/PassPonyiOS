// 2.0 rc4: devices sharing a passage store through its root
// `.age-recipients`, so syncing is all it takes. No secret key leaves a
// device; each one lists its own public key.
//
// - join: after a sync, clone or publish, this device's `age1...` keys are
//   added to the file (created if the store has none) and committed, so
//   everything saved from then on, here or anywhere, is readable by every
//   listed device.
// - pending: keys in the file this device has not been asked about. Older
//   entries are only readable by whoever wrote them, so a device that can
//   read them has to re-encrypt them for the new key. That step always
//   asks the person first (approve or remove): anyone who can push to the
//   repo can add a key, and silently re-encrypting to it would hand them
//   the store.
//
// 3.0: a store is post-quantum or classic, never both, because age will
// not encrypt one file to both kinds. `postQuantum(store:)` says which a
// store is, and a device only ever lists its key of that kind. A classic
// key in a post-quantum store comes from a device on an older PassPony;
// nothing can be saved while it is listed, so it is always asked about and
// can only be removed (`outdated`).
//
// Which keys this device has already been asked about is kept on the
// device, per store format, never in the repo. pass (OpenPGP) stores are
// left alone: `.gpg-id` stays the person's to edit.

import Foundation

enum DeviceKeys {
    static let recipientsFile = ".age-recipients"

    private static func prefKey(_ format: StoreFormat) -> String {
        format == .passage ? "passpony.deviceKeys.seen.passage" : "passpony.deviceKeys.seen.pass"
    }

    private static func seen(_ format: StoreFormat) -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: prefKey(format)) ?? [])
    }

    private static func markSeen(_ keys: [String], format: StoreFormat, replace: Bool = false) {
        let next = replace ? Set(keys) : seen(format).union(keys)
        UserDefaults.standard.set(Array(next).sorted(), forKey: prefKey(format))
    }

    /// This device's own public keys of both kinds, from its identities file.
    static func ownKeys() -> [String] {
        AgeIdentityStore.recipients(postQuantum: false) + AgeIdentityStore.recipients(postQuantum: true)
    }

    /// The keys the root `.age-recipients` lists; none when it can't be read.
    private static func listed(_ store: PassStore) -> [String] {
        ((try? store.rootRecipients()) ?? nil).map { recipientsIn(text: $0) } ?? []
    }

    /// What the root `.age-recipients` says about the store's keys; `.empty`
    /// when there is no file or it lists nothing.
    static func listedType(_ store: PassStore) -> StoreKeyType {
        recipientsKeyType(text: ((try? store.rootRecipients()) ?? nil) ?? "")
    }

    /// True when this passage store uses post-quantum keys. Decided, in
    /// order, by the recipients file (any post-quantum key in it makes it a
    /// post-quantum store, see `outdated`); with no file, by what the
    /// store's entries were encrypted with; and for an empty store by the
    /// keys this device has, which is what the engine would encrypt to. A
    /// store from before 3.0 always comes out classic.
    static func postQuantum(store: PassStore) -> Bool {
        switch listedType(store) {
        case .postQuantum, .mixed:
            return true
        case .classic:
            return false
        case .empty:
            return AgeHeader.sniffStore(root: StorePaths.storeRoot(for: .passage))
                ?? AgeIdentityStore.recipients(postQuantum: false).isEmpty
        }
    }

    /// True for a classic key listed in a post-quantum store: a device on a
    /// PassPony older than 3.0 added it. Saving fails while it is there.
    static func outdated(store: PassStore, key: String) -> Bool {
        !recipientIsPostQuantum(recipient: key)
            && listed(store).contains { recipientIsPostQuantum(recipient: $0) }
    }

    /// A post-quantum store always gets a recipients file. Without one the
    /// engine encrypts to this device's classic identities as soon as it
    /// has any (after an import or a restore, say), and the store would
    /// quietly end up with entries of both kinds. Writes this device's
    /// post-quantum keys when the store is post-quantum, lists no
    /// recipients, and the device has such a key. Never generates one, and
    /// never touches a classic store. Returns true when it wrote the file.
    @discardableResult
    static func pinPostQuantum(store: PassStore, git: GitSync?) -> Bool {
        guard listedType(store) == .empty, postQuantum(store: store) else { return false }
        let own = AgeIdentityStore.recipients(postQuantum: true)
        guard !own.isEmpty else { return false }
        let text = recipientsAdd(existing: "", keys: own).text
        guard (try? store.setRootRecipients(text: text)) != nil else { return false }
        markSeen(own, format: .passage)
        try? git?.commitPaths(paths: [recipientsFile], message: commitMessageRecipientsAdd())
        return true
    }

    /// True when the store's kind can still be picked: it lists no key that
    /// is not this device's own. The caller also checks it has no entries.
    static func canChooseKind(store: PassStore) -> Bool {
        let own = ownKeys()
        return listed(store).allSatisfy { own.contains($0) }
    }

    /// Make an empty store post-quantum or classic by writing this device's
    /// key of that kind as the only line of `.age-recipients`. Only for a
    /// store with no entries, where nothing needs re-encrypting.
    static func chooseKind(store: PassStore, git: GitSync?, postQuantum: Bool) {
        AgeIdentityStore.ensureIdentity(postQuantum: postQuantum)
        let own = AgeIdentityStore.recipients(postQuantum: postQuantum)
        guard !own.isEmpty else { return }
        let text = recipientsAdd(existing: "", keys: own).text
        guard (try? store.setRootRecipients(text: text)) != nil else { return }
        markSeen(own, format: .passage)
        try? git?.commitPaths(paths: [recipientsFile], message: commitMessageRecipientsAdd())
    }

    /// List this device's keys of the store's kind in the root
    /// `.age-recipients` and commit. A device with no identity of that kind
    /// yet gets one first. Returns true when the file changed, so the
    /// caller pushes.
    @discardableResult
    static func join(format: StoreFormat, store: PassStore, git: GitSync?) -> Bool {
        guard format == .passage else { return false }
        let pq = postQuantum(store: store)
        AgeIdentityStore.ensureIdentity(postQuantum: pq)
        let own = AgeIdentityStore.recipients(postQuantum: pq)
        guard !own.isEmpty else { return false }
        markSeen(own, format: format)
        let existing = (try? store.rootRecipients()) ?? nil
        let edit = recipientsAdd(existing: existing ?? "", keys: own)
        guard edit.changed > 0 else { return false }
        guard (try? store.setRootRecipients(text: edit.text)) != nil else { return false }
        try? git?.commitPaths(paths: [recipientsFile], message: commitMessageRecipientsAdd())
        return true
    }

    /// A store this device just cloned: whoever set it up already chose its
    /// recipients, and this device cannot read anything to re-encrypt yet,
    /// so the keys there now are not asked about.
    static func baseline(format: StoreFormat, store: PassStore) {
        guard format == .passage else { return }
        markSeen(listed(store) + ownKeys(), format: format, replace: true)
    }

    /// Keys in the file this device has not been asked about yet. Outdated
    /// keys come first and are asked about every time, seen or not, even
    /// this device's own: the store cannot be saved to until they are gone.
    static func pending(format: StoreFormat, store: PassStore?) -> [String] {
        guard format == .passage, let store else { return [] }
        let all = listed(store)
        let pq = all.contains { recipientIsPostQuantum(recipient: $0) }
        let stale = pq ? all.filter { !recipientIsPostQuantum(recipient: $0) } : []
        let known = seen(format).union(ownKeys())
        return stale + all.filter { !known.contains($0) && !stale.contains($0) }
    }

    /// The person recognized `key`: re-encrypt every entry this device can
    /// read to the current recipients, which include it, and commit.
    /// Entries this device cannot read are left for a device that can.
    static func approve(
        format: StoreFormat,
        store: PassStore,
        backend: CryptoBackend,
        git: GitSync?,
        key: String
    ) throws -> ReencryptReport {
        let report = try store.reencryptReadable(subpath: "", backend: backend)
        if !report.rewritten.isEmpty {
            let ext = format == .passage ? "age" : "gpg"
            try? git?.commitPaths(
                paths: report.rewritten.map { "\($0).\(ext)" },
                message: commitMessageReencrypt(path: "")
            )
        }
        markSeen([key], format: format)
        return report
    }

    /// The person did not recognize `key`: take it out of the file and
    /// commit, so nothing saved from now on is encrypted to it. Not marked
    /// as seen, so if it comes back it is asked about again.
    static func remove(format: StoreFormat, store: PassStore, git: GitSync?, key: String) throws {
        guard format == .passage, let existing = try store.rootRecipients() else { return }
        let edit = recipientsRemove(existing: existing, key: key)
        guard edit.changed > 0 else { return }
        try store.setRootRecipients(text: edit.text)
        try? git?.commitPaths(paths: [recipientsFile], message: commitMessageRecipientsRemove())
    }
}
