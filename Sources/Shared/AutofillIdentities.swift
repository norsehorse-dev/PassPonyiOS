// QuickType registration: mirror the entry-name index into iOS's credential
// identity store so suggestions appear above the keyboard. Nothing here
// decrypts anything (plan §7: autofill from the name index). 3.0: an
// entry is also offered on every site in its `url:` lines, read from the
// websites index (SiteIndex.swift), which is filled when entries are
// saved or the store is read after an unlock.

import AuthenticationServices

enum AutofillIdentities {
    /// Replace the registered identities with the current entry index.
    /// Call after any change to the store (open, save, delete, sync).
    static func sync(entries: [EntryRef]) {
        let store = ASCredentialIdentityStore.shared
        store.getState { state in
            guard state.isEnabled else { return } // user hasn't enabled us yet
            // The indexes are unreadable while the device is locked, and
            // read as empty then. Replacing the list from that would drop
            // every site and passkey iOS knows for PassPony (#10).
            let format = StorePaths.currentFormat
            guard PasskeyIndex.isReadable(format), SiteIndex.isReadable(format), DevicePasskeys.isReadable else { return }
            let sites = SiteIndex.all(StorePaths.currentFormat)
            let identities: [ASCredentialIdentity] = entries
                .filter { !$0.hidden }
                .flatMap { entry -> [ASCredentialIdentity] in
                    // The name's own guess first, then each website the
                    // entry lists that the guess did not already cover.
                    let hint = serviceHint(for: entry.name)
                    var domains = [hint]
                    for host in sites[entry.name] ?? [] where !domains.contains(host) {
                        domains.append(host)
                    }
                    return domains.map { domain in
                        ASPasswordCredentialIdentity(
                            serviceIdentifier: ASCredentialServiceIdentifier(
                                identifier: domain,
                                type: .domain
                            ),
                            user: entry.name,
                            recordIdentifier: entry.name
                        )
                    }
                }
            // 2.0 rc3: passkeys come from the passkey index, which holds
            // only site, entry name and the credential's public ids.
            let passkeys: [ASCredentialIdentity] = PasskeyIndex.identities(format: StorePaths.currentFormat)
            // 3.0: device-bound passkeys are not in any store. Without
            // them here, replacing the list would drop them.
            let devicePasskeys: [ASCredentialIdentity] = DevicePasskeys.identities()
            store.replaceCredentialIdentities(identities + passkeys + devicePasskeys)
        }
    }

    /// Best domain guess from the entry name: the deepest path component
    /// containing a dot wins (`web/github.com` → `github.com`); otherwise
    /// the leaf name. The long tail of site-matching heuristics lives here
    /// eventually; the copy-fallback picker always works regardless.
    static func serviceHint(for name: String) -> String {
        let parts = name.split(separator: "/").map(String.init)
        return parts.reversed().first(where: { $0.contains(".") }) ?? parts.last ?? name
    }
}
