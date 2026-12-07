import Foundation

/// One place for every path decision, shared by app and extension.
enum StorePaths {
    /// App-group container so the autofill extension sees the same store.
    /// Update the group id together with the entitlements files.
    static let appGroupID = "group.dev.norsehorse.passpony"

    static var container: URL {
        if let url = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupID
        ) {
            return url
        }
        // Simulator without provisioned app group: fall back to Documents so
        // development still works. Real devices always have the group.
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var storeRoot: URL {
        storeRoot(for: currentFormat)
    }

    /// Where a format's store is right now: the folder the person picked
    /// for it, or app storage. Every caller that opens or reads the store
    /// goes through here (the app, AutoFill, the passkey provider), so a
    /// folder store is a folder store to all of them. The core opens a
    /// folder by its path like any other directory.
    static func storeRoot(for format: StoreFormat) -> URL {
        switch location(for: format) {
        case .appStorage:
            return appStorageRoot(for: format)
        case .folder(let url):
            return url
        case .lostFolder:
            // Never fall back to app storage here: that would quietly show
            // and write a different store. This path is never created.
            return container.appendingPathComponent("folder-unavailable", isDirectory: true)
        }
    }

    /// Each format keeps its own store directory so switching is
    /// non-destructive. Passage keeps the original "store" name for
    /// continuity with existing installs. The only place git sync works.
    static func appStorageRoot(for format: StoreFormat) -> URL {
        switch format {
        case .passage:
            return container.appendingPathComponent("store", isDirectory: true)
        case .pass:
            return container.appendingPathComponent("pass-store", isDirectory: true)
        }
    }

    // MARK: - 3.0: device backups

    private static let skipBackupKey = "passpony.store.skipDeviceBackup"

    /// The owner's switch in Settings, off by default: leave the stores
    /// in app storage and the keys (the age identities file, imported PGP
    /// keys) out of iCloud and computer backups of this device. Until it
    /// is on, a device backup holds both.
    static var skipsDeviceBackup: Bool {
        get { (UserDefaults(suiteName: appGroupID) ?? .standard).bool(forKey: skipBackupKey) }
        set {
            (UserDefaults(suiteName: appGroupID) ?? .standard).set(newValue, forKey: skipBackupKey)
            applyBackupChoice()
        }
    }

    /// Mark both app-storage stores and the keys the way the switch says.
    /// Called when the switch changes, whenever a store is opened and
    /// whenever the app comes back to the foreground: a clone or a
    /// restore makes a new directory, and saving the identities file
    /// replaces it, and a new file starts out included.
    static func applyBackupChoice() {
        let skip = skipsDeviceBackup
        let items = [
            appStorageRoot(for: .passage),
            appStorageRoot(for: .pass),
            container.appendingPathComponent("identities"),
            container.appendingPathComponent("pgp-keys", isDirectory: true),
        ] + metadataFiles
        for item in items {
            var url = item
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            guard (try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup != skip else { continue }
            var values = URLResourceValues()
            values.isExcludedFromBackup = skip
            try? url.setResourceValues(values)
        }
        protectMetadata()
    }

    /// The passkey and website indexes (#10): they name sites and hold
    /// passkey ids, so the backup switch covers them too.
    private static var metadataFiles: [URL] {
        ["passkeys-passage.idx", "passkeys-pass.idx", "sites-passage.idx", "sites-pass.idx"]
            .map { container.appendingPathComponent($0) }
    }

    /// One file, right after it was written: with the switch on, a file
    /// that replaced another starts out in backups again. With the switch
    /// off there is nothing to do, a new file is included already.
    static func applyBackupChoice(to file: URL) {
        guard skipsDeviceBackup else { return }
        var url = file
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// Files written by a build before 3.0 build 5 were readable from the
    /// first unlock after a restart until the next restart. New writes
    /// ask for full protection (unreadable while the device is locked);
    /// this brings the ones already on disk up to the same.
    private static func protectMetadata() {
        let records = (try? FileManager.default.contentsOfDirectory(
            at: container.appendingPathComponent("device-passkeys", isDirectory: true),
            includingPropertiesForKeys: nil
        ))?.filter { $0.pathExtension == "json" } ?? []
        for url in metadataFiles + records where FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path
            )
        }
    }

    // MARK: - 3.0: folder stores

    private static func folderKey(_ format: StoreFormat) -> String {
        format == .passage ? "passpony.storeFolder.passage" : "passpony.storeFolder.pass"
    }

    private static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    /// The folder each format resolved to in this process, with the
    /// bookmark it came from. The security scope is started once and held
    /// for as long as that folder is the store, in the app and in the
    /// extension alike.
    private static var resolved: [String: (bookmark: Data, url: URL, scoped: Bool)] = [:]
    private static let resolveLock = NSLock()

    /// Where this format's store lives. App storage unless the person
    /// picked a folder for it. The choice is a bookmark in the app group,
    /// which the AutoFill extension resolves the same way.
    static func location(for format: StoreFormat) -> StoreLocation {
        let key = folderKey(format)
        guard let bookmark = sharedDefaults.data(forKey: key) else {
            release(key)
            return .appStorage
        }
        resolveLock.lock()
        defer { resolveLock.unlock() }
        if let known = resolved[key], known.bookmark == bookmark {
            return .folder(known.url)
        }
        if let old = resolved.removeValue(forKey: key), old.scoped {
            old.url.stopAccessingSecurityScopedResource()
        }
        var stale = false
        guard let url = try? URL(
            resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale
        ) else {
            return .lostFolder
        }
        let scoped = url.startAccessingSecurityScopedResource()
        var current = bookmark
        // A stale bookmark still resolved; save a fresh one while we can.
        if stale, let fresh = try? url.bookmarkData() {
            sharedDefaults.set(fresh, forKey: key)
            current = fresh
        }
        resolved[key] = (current, url, scoped)
        return .folder(url)
    }

    /// Make `url` (from the folder picker) this format's store.
    static func setFolder(_ url: URL, for format: StoreFormat) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try url.bookmarkData()
        release(folderKey(format))
        sharedDefaults.set(bookmark, forKey: folderKey(format))
    }

    /// Back to app storage for this format. The folder is left as it is.
    static func clearFolder(for format: StoreFormat) {
        sharedDefaults.removeObject(forKey: folderKey(format))
        release(folderKey(format))
    }

    private static func release(_ key: String) {
        resolveLock.lock()
        defer { resolveLock.unlock() }
        if let old = resolved.removeValue(forKey: key), old.scoped {
            old.url.stopAccessingSecurityScopedResource()
        }
    }

    private static let formatKey = "passpony.storeFormat"

    /// The active store format, shared with the autofill extension via the
    /// app group. Defaults to passage (the wedge format).
    static var currentFormat: StoreFormat {
        get {
            let defaults = UserDefaults(suiteName: appGroupID) ?? .standard
            return defaults.string(forKey: formatKey) == "pass" ? .pass : .passage
        }
        set {
            let defaults = UserDefaults(suiteName: appGroupID) ?? .standard
            defaults.set(newValue == .pass ? "pass" : "passage", forKey: formatKey)
        }
    }
}

/// 3.0: where a format's store lives. Each format has app storage or one
/// folder, never both.
enum StoreLocation: Equatable {
    /// PassPony's own storage in the app group.
    case appStorage
    /// A folder the person picked, opened in place: PassPony reads and
    /// writes the files there and keeps no copy. A folder store has no
    /// git; it syncs through whatever syncs the folder.
    case folder(URL)
    /// A folder was picked, but its bookmark no longer resolves.
    case lostFolder
}
