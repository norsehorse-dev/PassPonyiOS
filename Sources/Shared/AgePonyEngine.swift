// Real passage-store crypto behind the generated CryptoBackend protocol.
//
// Since 3.0 entries are encrypted and decrypted by the Rust core's age
// engine (the `age-pq` feature of pass-ffi), the same engine PassPony
// Android runs, so both phones read classic (`age1...`) and post-quantum
// (`age1pq1...`) stores with identical code. AgePonyCore (pure-Swift age
// v1) is still what opens passphrase-protected identities files and
// backups; it never sees a store entry.
//
// Identities live in an age identities file in the app-group container,
// mirroring ~/.passage/identities: one AGE-SECRET-KEY-1... (classic) or
// AGE-SECRET-KEY-PQ-1... (post-quantum) per line, blank lines and #
// comments ignored. Plugin identities (age-plugin-yubikey) are later work.

import AgePonyCore
import Foundation
import LocalAuthentication

final class AgePonyEngine: CryptoBackend {
    private let engine: AgeEngine
    /// 3.0: this device's Secure Enclave keys, tried before the software
    /// identities. Only the engine built by `loadOrCreateEngine` has them.
    private var enclave: [TagIdentity] = []

    fileprivate func withEnclave(_ identities: [TagIdentity]) -> AgePonyEngine {
        enclave = identities
        return self
    }

    convenience init(identitiesFile url: URL) throws {
        let text = try String(contentsOf: url, encoding: .utf8)
        self.init(identitiesText: text)
    }

    /// Lines that are not identities are skipped by the core, as age does.
    init(identitiesText text: String) {
        engine = AgeEngine.fromIdentitiesText(text: text)
    }

    /// True when these identities can decrypt what they encrypt to
    /// themselves: the import check that a file holds a usable identity.
    var canRoundTrip: Bool {
        let probe = Data("PassPony import probe".utf8)
        guard let ct = try? encrypt(plaintext: probe, recipients: []),
              let pt = try? decrypt(ciphertext: ct) else { return false }
        return pt == probe
    }

    /// pass-core's resolution hands us recipient strings, or an empty list
    /// for the identities-fallback branch (no .age-recipients anywhere up
    /// the tree). In that case the core encrypts to our own public keys,
    /// exactly as `age -e -i identities` does: the classic ones when the
    /// file has any, otherwise the post-quantum ones. A set mixing the two
    /// kinds throws `CryptoError.MixedRecipients`.
    func encrypt(plaintext: Data, recipients: [String]) throws -> Data {
        try engine.encrypt(plaintext: plaintext, recipients: recipients)
    }

    /// A device key is tried first. The software identities are used only
    /// when the entry is not addressed to a device key at all. A denied
    /// prompt or any other hardware failure ends the decrypt (fail closed,
    /// from PassPonyiOS #3): it is reported as cancelled or unavailable,
    /// never as "can't decrypt", so a re-encrypt stops instead of counting
    /// the entry as one this device cannot read.
    func decrypt(ciphertext: Data) throws -> Data {
        if !enclave.isEmpty {
            do {
                return try Age.decrypt(ciphertext: ciphertext, identities: enclave)
            } catch AgeError.noMatchingIdentity {
                // Not addressed to a device key: fall through.
            } catch is AgeError {
                // The entry itself is unreadable (truncated, bad header).
                throw CryptoError.DecryptionFailed
            } catch let error as LAError
                where error.code == .userCancel || error.code == .appCancel || error.code == .systemCancel {
                throw CryptoError.Cancelled
            } catch {
                // AgePonyCore wraps the Enclave's own error in a string.
                if String(describing: error).lowercased().contains("cancel") {
                    throw CryptoError.Cancelled
                }
                throw CryptoError.Unavailable(reason: L("This device's key couldn't be used. Unlock PassPony and try again."))
            }
        }
        return try engine.decrypt(ciphertext: ciphertext)
    }
}

enum AgeIdentityStore {
    static var identitiesFile: URL {
        StorePaths.container.appendingPathComponent("identities")
    }

    /// Highest scrypt work factor accepted when unlocking a
    /// passphrase-protected identities file or a backup: 2^20 (1 GiB of
    /// scrypt memory), the same ceiling as the core's Android engine. age
    /// and gopass write 18; a file asking for more is refused rather than
    /// allowed to exhaust the phone.
    static let maxScryptWorkFactor = 20

    /// Load the engine from the identities file; on first run, generate one
    /// identity and persist it (file protection on, 0600) so the store works
    /// out of the box. Since 3.0 that first identity is post-quantum, which
    /// makes a fresh install's store post-quantum; an install that already
    /// has an identities file is left exactly as it was.
    static func loadOrCreateEngine() throws -> AgePonyEngine {
        let url = identitiesFile
        if !FileManager.default.fileExists(atPath: url.path) {
            try writeAtomically(newIdentityBlock(postQuantum: true))
            KeyBackupState.markChanged()
        }
        let engine = try AgePonyEngine(identitiesFile: url)
        guard EnclaveAgeIdentity.anyExists else { return engine }
        return engine.withEnclave(EnclaveAgeIdentity.identities(context: UnlockGate.sessionContext))
    }

    private static func newIdentityBlock(postQuantum: Bool) -> String {
        let generated = postQuantum ? ageGeneratePqIdentity() : ageGenerateIdentity()
        return "# created by PassPony\n# public key: \(generated.recipientString)\n\(generated.identityString)\n"
    }

    /// This device's public keys of one kind, worked out from the
    /// identities themselves (not the `# public key:` comments, which an
    /// imported file may lack). Never secret key material.
    static func recipients(postQuantum: Bool) -> [String] {
        softwareRecipients(postQuantum: postQuantum)
            + (EnclaveAgeIdentity.recipient(postQuantum: postQuantum).map { [$0] } ?? [])
    }

    /// The same, without the device key: only the keys that a backup
    /// carries and that would survive losing this phone.
    static func softwareRecipients(postQuantum: Bool) -> [String] {
        guard let text = exportText() else { return [] }
        return postQuantum ? ageIdentitiesPqRecipients(text: text) : ageIdentitiesRecipients(text: text)
    }

    /// One of this device's public keys, for display.
    struct PublicKey: Hashable {
        let key: String
        let postQuantum: Bool
        /// True for this device's Secure Enclave key.
        var deviceKey = false
    }

    /// This device's public keys, classic first, device keys after the
    /// software key of the same kind.
    static func publicKeys() -> [PublicKey] {
        [false, true].flatMap { pq in
            softwareRecipients(postQuantum: pq).map { PublicKey(key: $0, postQuantum: pq) }
                + (EnclaveAgeIdentity.recipient(postQuantum: pq).map {
                    [PublicKey(key: $0, postQuantum: pq, deviceKey: true)]
                } ?? [])
        }
    }

    /// True when the identities file holds a post-quantum identity, by the
    /// same prefix rule the core uses to pick the backup format version: a
    /// backup of such a file is version 2 and needs PassPony 3.0 or later.
    static var hasPostQuantum: Bool {
        guard let text = exportText() else { return false }
        return identitiesDescribe(text: text).contains { $0.postQuantum }
    }

    /// Make sure the identities file holds an identity of the given kind,
    /// generating and appending one when it does not. Existing identities
    /// are never touched. Returns true when one was generated; the backup
    /// banner then comes back, because the last backup no longer covers
    /// every key.
    @discardableResult
    static func ensureIdentity(postQuantum: Bool) -> Bool {
        guard softwareRecipients(postQuantum: postQuantum).isEmpty else { return false }
        let merged = identitiesMerge(
            existing: exportText() ?? "",
            imported: newIdentityBlock(postQuantum: postQuantum)
        )
        guard merged.added > 0, (try? writeAtomically(merged.text)) != nil else { return false }
        KeyBackupState.markChanged()
        return true
    }

    static var hasIdentities: Bool {
        FileManager.default.fileExists(atPath: identitiesFile.path)
    }

    /// The identities file's text, for a backup or a plain export.
    static func exportText() -> String? {
        try? String(contentsOf: identitiesFile, encoding: .utf8)
    }

    /// `# public key:` hints from the identities file, for display only.
    static func publicKeyHints() -> [String] {
        guard let text = exportText() else { return [] }
        return identitiesDescribe(text: text).compactMap(\.publicKeyHint)
    }

    static func identityCount() -> Int {
        guard let text = exportText() else { return 0 }
        return identitiesDescribe(text: text).count
    }

    struct ImportResult {
        let added: Int
        let alreadyPresent: Int
    }

    enum ImportError: Error {
        /// The text holds no identity that can decrypt what it encrypts.
        case noUsableIdentity
        /// A passphrase-protected file was picked without a passphrase.
        case passphraseRequired
        /// Wrong passphrase, or not a passphrase-protected file.
        case wrongPassphrase
        /// The file asks for more scrypt work than this device allows.
        case tooCostly
    }

    /// Same detection rule as Android, from the core: an age header,
    /// binary or armored, after any leading whitespace.
    static func isPassphraseProtected(_ data: Data) -> Bool {
        ageIsEncryptedIdentitiesFile(data: data)
    }

    /// Add the identities in `text` after checking at least one of them can
    /// decrypt what it encrypts (a self-encrypt probe). Appends through the
    /// core's `identitiesMerge`: identities already here stay, in place, so
    /// nothing encrypted to them becomes unreadable; duplicates are skipped.
    @discardableResult
    static func importIdentities(_ text: String) throws -> ImportResult {
        let probe = AgePonyEngine(identitiesText: text)
        guard probe.canRoundTrip else { throw ImportError.noUsableIdentity }
        let existing = exportText() ?? ""
        let merged = identitiesMerge(existing: existing, imported: text)
        if merged.added > 0 {
            try writeAtomically(merged.text)
            KeyBackupState.markChanged()
        }
        return ImportResult(added: Int(merged.added), alreadyPresent: Int(merged.alreadyPresent))
    }

    /// Import an identities file as picked: plaintext as is, or decrypted
    /// in memory with `passphrase` first when it is `age -p` encrypted
    /// (binary or armored, what gopass's age backend writes).
    @discardableResult
    static func importIdentitiesFile(_ data: Data, passphrase: String?) throws -> ImportResult {
        guard isPassphraseProtected(data) else {
            guard let text = String(data: data, encoding: .utf8) else { throw ImportError.noUsableIdentity }
            return try importIdentities(text)
        }
        guard let passphrase else { throw ImportError.passphraseRequired }
        var plain = try decryptWithPassphrase(data, passphrase: passphrase)
        defer { plain.resetBytes(in: 0..<plain.count) }
        guard let text = String(data: plain, encoding: .utf8) else { throw ImportError.noUsableIdentity }
        return try importIdentities(text)
    }

    /// Decrypt a passphrase-protected age file, binary or armored, with the
    /// work-factor ceiling above. Shared by identities import and backups.
    static func decryptWithPassphrase(_ data: Data, passphrase: String) throws -> Data {
        var binary = data
        if let text = String(data: data, encoding: .utf8), AgeArmor.looksArmored(text) {
            guard let decoded = try? AgeArmor.decode(text) else { throw ImportError.wrongPassphrase }
            binary = decoded
        } else if let start = data.firstIndex(where: { !(" \t\r\n".utf8.contains($0)) }), start > data.startIndex {
            binary = data.subdata(in: start..<data.endIndex)
        }
        do {
            return try Age.decrypt(
                ciphertext: binary,
                identities: [ScryptIdentity(passphrase: passphrase, maxWorkFactor: maxScryptWorkFactor)]
            )
        } catch ScryptStanzaError.invalidWorkFactor {
            throw ImportError.tooCostly
        } catch {
            throw ImportError.wrongPassphrase
        }
    }

    /// Write through a temp file and replace, so a crash leaves the old
    /// file or the new one, never half of one.
    private static func writeAtomically(_ text: String) throws {
        let body = text.hasSuffix("\n") ? text : text + "\n"
        try Data(body.utf8).write(to: identitiesFile, options: [.atomic, .completeFileProtection])
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: identitiesFile.path
        )
    }
}
