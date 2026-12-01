# PassPony (iOS)

A password manager that speaks pass and passage: plain encrypted files, your
keys, git sync. SwiftUI app over the shared Rust core (PassPonyCore).

- Browse, search, and edit entries in pass (OpenPGP) and passage (age)
  stores. Each format keeps its own store; switching never touches the
  other store's data.
- Live TOTP with a countdown ring. Set up a one-time code by scanning
  the QR code, pasting the otpauth:// link, or typing the key; entries
  written by pass otp insert show their code too. Counter-based (HOTP)
  codes advance and commit the counter the way `pass otp code` does.
  Ephemeral, local-only clipboard that clears after 45 seconds.
- Import from Google Authenticator: scan its export QR codes and each
  account becomes its own one-time code entry.
- Import an existing age identity for passage stores, plaintext or
  passphrase-protected (the `age -p` format gopass's age backend writes).
  Imported identities are added to the ones already here.
- Post-quantum passage stores (3.0): a new store uses age's hybrid
  ML-KEM-768 + X25519 keys (`age1pq1...`) by default, with classic keys
  as a choice while the store is empty. A store is one kind or the other,
  and both kinds work with PassPony for Android and with age 1.3 or later
  on a desktop.
- Move an existing classic passage store to post-quantum keys from
  Settings (3.0). Every entry is saved again in one commit. Git history
  is not rewritten, so older copies stay protected by the classic key
  only.
- Device keys (3.0): an optional key made inside the iPhone's Secure
  Enclave, classic or post-quantum to match the store. It cannot be
  copied or backed up, and each use needs Face ID, Touch ID or the
  passcode. PassPony will not create one until another key can open the
  store.
- Folder stores (3.0): keep a store in a folder you pick, so an app
  like Syncthing can sync the encrypted files without a git remote. See
  "Syncing with a folder" below.
- Fields are hidden like the password, with an eye to show each one,
  except `username`, `login`, `user`, `email` and `url`. Lines that are
  not a field are shown and edited as notes (3.0).
- An entry can list several websites, one `url:` line each, and
  AutoFill suggests it on every one. An entry can also be a secret note
  with no password (3.0).
- Passkeys: save and use them in Safari and apps. They live in your
  entries and sync like everything else. A passkey can instead stay on
  this device only, behind a Settings switch that is off by default
  (3.0).
- Import from and export to another password manager on iOS 26 and
  later, through the system's credential exchange (3.0): passwords,
  one-time codes, notes and passkeys, each a choice the app remembers.
- Share one entry with another person (3.0): their phone shows a
  one-use receive key as a QR code, yours makes a `.passpony-entry` file
  encrypted to it, and you send the file any way you like. The key is
  deleted after one import or 15 minutes. Passkeys stay behind unless
  you include them. Works between iPhone and Android and in both store
  formats. The file does not say who made it, so the receiving phone
  shows what it holds and asks before saving.
- iPad (3.0): two columns on a wide window, all orientations.
- Keys backup: an encrypted `.passpony` backup of every key on the
  device, locked with a generated recovery code (a plain age file; see
  PassPonyCore's `docs/BACKUP.md`), a plain identities export, and
  restore. The same file restores on PassPony for Android.
- Password generator with length, character class, and symbol set
  options, remembered per device. The defaults match pass generate.
- Diagnostics screen (Settings, then Diagnostics) with a copyable report
  for support messages: versions, store, and sync state, no secrets.
- Git sync: clone, publish, push, and per-entry conflict resolution.
  Commit messages match the pass CLI format, so a store stays
  interoperable with desktop pass and passage users.
- QuickType autofill through a credential provider extension. Only entry
  names are indexed; nothing decrypts until you fill.
- Face ID / Touch ID unlock with a 5-minute grace window shared with
  autofill.
- Localized in English, Spanish, French, German, Simplified Chinese,
  Brazilian Portuguese, and Russian, with live in-app language switching.
- First-run tour: pick a language, choose a format, clone an existing
  store or import keys, add a first pass, and turn on autofill without
  leaving the app.

## First build

Prereqs: Xcode 16+, rustup, `brew install xcodegen`, PassPonyCore checked
out (default assumed at `~/Apps/PassPonyCore`; override with
`PASSPONY_CORE`).

```
bash scripts/build-core.sh
xcodegen generate
open PassPony.xcodeproj
```

`DEVELOPMENT_TEAM` in `project.yml` is pinned to the NorseHorse team;
change it to yours, and adjust the app group if your team prefix requires
it (also in `Sources/Shared/StorePaths.swift` and both `.entitlements`
files). The project is generated: version, team, and build settings live
in `project.yml`, and anything set in the Xcode target editor is reverted
on the next xcodegen run.

`scripts/build-core.sh` rebuilds the Rust core into
`Vendor/PassFFI.xcframework` and regenerates
`Sources/Generated/PassFFI.swift`. Rerun it whenever PassPonyCore changes.
Both outputs are gitignored; `project.yml` is the source of truth for the
Xcode project.

## Layout

- `Sources/App`: SwiftUI app (list/search, entry detail, editing, sync UI
  with the per-file conflict sheet, settings, onboarding).
- `Sources/Autofill`: ASCredentialProviderExtension serving QuickType
  fills from the app-group store.
- `Sources/Shared`: engine seam, store paths, unlock gate, language
  override, and the string catalog. Compiled into both targets.
- `Sources/Generated`, `Vendor/`: build products of
  `scripts/build-core.sh`.

## Crypto

passage stores run on the Rust core's age engine (3.0, its `age-pq`
feature), the same engine PassPony for Android uses, for both classic
`age1...` and post-quantum `age1pq1...` keys. AgePonyCore (pure-Swift age
v1) opens passphrase-protected identities files and backups, and does the
Secure Enclave work for device keys. pass stores run on
NorseHorsePGPCore (Cv25519 v4 and X25519/Ed25519 v6 keys in software).
Since 2.1, anything NorseHorsePGPCore can't read (RSA and NIST-curve keys,
GnuPG's AEAD/OCB packets, secret-subkeys-only exports) falls back to
rpgp, compiled into the core with its `pgp-engine` feature, the same
backend PassPony Desktop uses. With no usable key, the engine seam returns
one that throws "no usable key", in every build; DEBUG builds use a
byte-flip stand-in only for passage on a simulator without an identity.

The SSH key for git remotes (2.0) lives in the Keychain, this device
only, and is read per sync; the core hands it to libssh2 from memory.
SSH hosts are trusted on first use and pinned in a known_hosts file in
the app container; a changed host key is refused.

Passkeys (2.0) are stored as one `passkey:` line each inside the
encrypted entry, so they sync and back up with the rest of the store and
work on Android too. The autofill extension makes and uses them
(`Sources/Autofill/PasskeyProvider.swift`): CryptoKit generates the P-256
key, the core builds the WebAuthn bytes, and the unlock gate is the user
verification. A small index in the app group (`passkeys-*.idx`) holds
only the site, the entry name and the credential's public ids, so iOS can
offer passkeys before anything is decrypted.

A passkey can instead be kept on this device only (3.0,
`Sources/Shared/DevicePasskeys.swift`). Its key is made in the Secure
Enclave and never leaves it, every use needs Face ID, Touch ID or the
passcode, and nothing about it is written to the store, so it works with
no store at all. It does not sync, back up or export; Settings lists
these passkeys and can delete them. Making one is off until it is turned
on there, and turning it off again leaves the existing ones working.
Sites see a different AAGUID for this kind. Its backup flags are set like
a synced passkey's, because iOS accepts nothing else from a passkey
provider, so a site that reads only the flags cannot tell the two apart.

Phones share a passage store through its root `.age-recipients` (2.0):
after a sync, clone or publish, PassPony adds this device's public key
there and commits, so everything saved from then on is readable by every
listed device. When another device's key shows up, PassPony asks before
re-encrypting the existing entries to it, or removing it
(`Sources/App/DeviceKeys.swift`). Secret keys never leave a device. pass stores'
`.gpg-id` is left alone.

A store's keys are post-quantum or classic, never both, because age will
not encrypt one file to both kinds (3.0). PassPony reads the kind from
`.age-recipients`, or from the entries when there is no such file. A
classic key that shows up in a post-quantum store came from a device on
an older version: nothing can be saved while it is listed, so PassPony
asks about it on every sync and offers only to remove it. Where two keys
have to be compared by eye, a post-quantum key (1,959 characters) is shown
with a fingerprint, the first 16 bytes of SHA-256 over the key as written,
which is the same on Android and from `shasum -a 256`.

Moving a classic store (3.0, `Sources/App/MovePostQuantumView.swift`)
waits for two things on the device: a post-quantum key in the identities
file, and a keys backup made after that key existed. A device key does
not count, because it is in no backup. The move then writes
`.age-recipients` with this device's post-quantum keys alone, saves every
entry it can read again, and commits both together. Other devices list
their own post-quantum key at their next sync and are approved like any
new device. A classic recovery key is dropped with the other classic
keys; add a post-quantum one afterwards. A folder with its own
`.age-recipients` that lists a classic key stops the move. If a move is
interrupted, or another device saves an entry before it updates, Settings
offers to finish, which saves the entries again. What post-quantum keys
do not cover: the git history from before the move, entry names, and a
pass (OpenPGP) store.

Device keys (3.0, `Sources/Shared/EnclaveAgeIdentity.swift`, starting
point #3) are age's tagged recipients: `age1tag1...` (P-256) for a
classic store and `age1tagpq1...` (ML-KEM-768 with P-256) for a
post-quantum one. The private half is a Secure Enclave key with
`.userPresence`. On iOS 26 and later both halves of the post-quantum key
are Enclave keys; below that the Enclave has no ML-KEM, so that half's
seed is kept in the key file and only the P-256 half is hardware-bound.
The unlock's authentication is handed to the Enclave, so one unlock
covers the session; a launch inside the grace window still asks once,
and QuickType autofill goes through its unlock sheet. A device key is
tried before the software identities, and a cancelled or failed hardware
operation ends the decrypt instead of falling back. The key files are
excluded from device backups, and a key that will not load is reported
as unavailable while the software identities keep working. Because a
device key cannot be backed up, PassPony creates one only when a
backed-up software identity, another device's key, or a pasted recovery
key can already open the store.

## Syncing with a folder

Settings, Storage, "Use a folder…" points the store at a folder you pick
in the system's file picker: one a sync app such as Möbius Sync or
Synctrain keeps in step with your other devices, a folder in iCloud
Drive, or one on the iPhone. PassPony keeps a bookmark to that one folder
and reads and writes the files in place; it keeps no copy. The AutoFill
extension uses the same bookmark, so it fills from the folder too. An
existing store in PassPony's own storage can be moved in (every file is
copied and read back before the original is removed) and a folder store
can be moved back out.

With Syncthing: share one folder between your devices, and point PassPony
at it on each phone. A desktop uses the same folder as its
`PASSWORD_STORE_DIR` or `PASSAGE_DIR`. Each phone lists its own key in
`.age-recipients` when it opens the store, and you approve a new device's
key on a device that can already read the entries, the same way as with
git sync.

- **No git.** A folder store never commits, pulls or pushes, and the Sync
  screen says so. A sync tool carrying a `.git` directory between devices
  is how repositories get corrupted. A folder that already contains `.git`
  still opens; PassPony ignores it. Moving a store into a folder leaves
  its git history behind.
- **Changes show up when you come back to the app,** or from "Reload from
  folder" in the list's menu. Nothing watches the folder.
- **The sync app has to run to sync.** iOS lets PassPony and AutoFill read
  the folder whether or not the sync app is running, but the files are
  only as new as that app's last sync. Open it now and then.
- **iCloud Drive.** An entry iCloud has not downloaded yet is fetched when
  it is first read, which takes a moment and needs a connection.
- **Conflict copies.** When two devices change an entry before they have
  synced, Syncthing keeps both. PassPony labels the copy
  (`name.sync-conflict-<date>-<time>-<device>`) and offers to keep it as
  the entry or delete it.
- **Temp files.** A save writes `.passpony-tmp-…` next to the entry and
  renames it over the entry when complete. It exists for a moment; add
  `.passpony-tmp-*` to `.stignore` if you would rather it never syncs.
- **A folder that goes away** (deleted, moved, access taken away) gets its
  own screen with "Pick the folder again". PassPony never shows another
  store in its place.

Anything that can write to the folder can add, change or delete entries,
and can add a key to `.age-recipients`. PassPony asks before re-encrypting
anything to a key it has not been asked about, which is what stops a key
slipped into the file from being handed your entries.

Adding an entry under a name that is already taken asks before replacing
it, in every kind of store.

## Not yet

- Smartcard decrypt (NFC and USB-C YubiKey). Scaffolding exists behind
  the spike memo in PassPonyCore docs.

## License

Apache-2.0. See LICENSE.
