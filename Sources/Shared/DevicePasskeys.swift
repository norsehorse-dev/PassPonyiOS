// 3.0: device-bound passkeys (PassPonyiOS #5).
//
// A passkey whose private key is made inside this device's Secure Enclave
// and cannot be copied off it. Nothing about it goes in the password store:
// it works with no store at all, and it does not sync, back up or export.
// Lose or erase the device and it is gone.
//
// What is kept, in the app group container so the app and the AutoFill
// extension share it: one small file per passkey holding the site, the
// account, the public ids, and the Enclave's opaque handle for the key.
// The handle is useless on any other device, so the files are left out of
// backups; a restored backup would only list passkeys that cannot work.
//
// Every use needs the owner (`.userPresence`: Face ID, Touch ID or the
// passcode), enforced by the Enclave. The unlock's `LAContext` is passed
// in, so the unlock that just happened covers the signature.
//
// The core builds the WebAuthn bytes, with the device-bound AAGUID. The
// backup flags are both set although no copy of the key exists, because
// iOS drops a provider's registration otherwise (found on a device, Nov
// 2026). A site that reads only the flags sees a backed-up passkey; the
// AAGUID is what says otherwise. The Enclave makes the ES256 signature.
//
// Making one is off until the owner turns it on in Settings
// (PassPonyiOS #5). The switch decides nothing else: the ones that exist
// keep signing in and stay listed until they are deleted.

import AuthenticationServices
import CryptoKit
import Foundation
import LocalAuthentication

enum DevicePasskeys {
    struct Record: Codable, Equatable, Identifiable {
        var credentialId: Data
        var rpId: String
        var userName: String
        var userHandle: Data
        var created: Date
        /// The Secure Enclave's handle for the private key. Not the key.
        var key: Data

        var id: String { credentialId.base64URL }
    }

    enum Failure: Error {
        /// No Secure Enclave here (a simulator, or very old hardware).
        case unavailable
        /// The file is there but the Enclave will not load the key: the
        /// device was erased, or the file came from another device.
        case keyUnusable
    }

    static let recordPrefix = "device:"

    #if DEBUG
    // Debug builds only: a short trail of how far the last attempts got,
    // written by the extension and shown at the bottom of the Settings
    // screen. Step names and error text; never key material.
    private static var traceFile: URL {
        StorePaths.container.appendingPathComponent("device-passkeys-trace.txt")
    }

    static func trace(_ step: String) {
        let line = "\(Date().formatted(date: .omitted, time: .standard)) \(step)\n"
        let old = (try? String(contentsOf: traceFile, encoding: .utf8)) ?? ""
        let kept = old.split(separator: "\n").suffix(200).joined(separator: "\n")
        try? Data(((kept.isEmpty ? "" : kept + "\n") + line).utf8).write(to: traceFile, options: .atomic)
    }

    static var traceText: String {
        (try? String(contentsOf: traceFile, encoding: .utf8)) ?? ""
    }

    static func clearTrace() {
        try? FileManager.default.removeItem(at: traceFile)
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
    #else
    static func trace(_ step: String) {}
    #endif

    static var isAvailable: Bool { SecureEnclave.isAvailable }

    private static let allowNewKey = "passpony.devicePasskeys.allowNew"

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: StorePaths.appGroupID) ?? .standard
    }

    /// The owner's switch in Settings, off until they turn it on. Kept in
    /// the app group so the AutoFill extension reads the same answer.
    static var allowsNew: Bool {
        get { defaults.bool(forKey: allowNewKey) }
        set { defaults.set(newValue, forKey: allowNewKey) }
    }

    private static let alwaysAskKey = "passpony.devicePasskeys.alwaysAsk"

    /// The owner's switch in Settings, off by default: Face ID, Touch ID
    /// or the passcode for every use of a device-bound passkey, even
    /// right after PassPony was unlocked.
    static var alwaysAsks: Bool {
        get { defaults.bool(forKey: alwaysAskKey) }
        set { defaults.set(newValue, forKey: alwaysAskKey) }
    }

    /// Whether the Save passkey sheet offers to make one. Only that: the
    /// ones that exist work whatever this says.
    static var isOffered: Bool { isAvailable && allowsNew }

    private static var directory: URL {
        StorePaths.container.appendingPathComponent("device-passkeys", isDirectory: true)
    }

    private static func file(_ credentialId: Data) -> URL {
        let hex = credentialId.map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(hex).json")
    }

    /// False when there are records but they can't be read, which is a
    /// locked device now that they are fully protected. `all` is empty
    /// then, and that must not be taken for "none" (#10).
    static var isReadable: Bool {
        let files = ((try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        )) ?? []).filter { $0.pathExtension == "json" }
        guard let first = files.first else { return true }
        return (try? Data(contentsOf: first)) != nil
    }

    /// Every device-bound passkey, by site, then oldest first.
    static func all() -> [Record] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        )) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
            }
            .sorted { ($0.rpId, $0.created) < ($1.rpId, $1.created) }
    }

    static func forRpId(_ rpId: String) -> [Record] {
        all().filter { $0.rpId == rpId }
    }

    static func find(credentialId: Data) -> Record? {
        guard let data = try? Data(contentsOf: file(credentialId)) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    /// The identities iOS offers in the passkey sheet and QuickType bar.
    static func identities() -> [ASPasskeyCredentialIdentity] {
        all().map(identity(for:))
    }

    private static func identity(for record: Record) -> ASPasskeyCredentialIdentity {
        ASPasskeyCredentialIdentity(
            relyingPartyIdentifier: record.rpId,
            userName: record.userName.isEmpty ? record.rpId : record.userName,
            credentialID: record.credentialId,
            userHandle: record.userHandle,
            recordIdentifier: recordPrefix + record.id
        )
    }

    /// Make the key in the Enclave, keep its handle, and answer the site.
    static func register(
        rpId: String,
        userHandle: Data,
        userName: String,
        clientDataHash: Data,
        context: LAContext
    ) throws -> ASPasskeyRegistrationCredential {
        trace("register: start, enclave available \(isAvailable)")
        guard isAvailable else { throw Failure.unavailable }
        var cfError: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            [.privateKeyUsage, .userPresence],
            &cfError
        ) else {
            trace("register: no access control")
            throw Failure.unavailable
        }
        trace("register: access control made")
        let key = try SecureEnclave.P256.Signing.PrivateKey(
            accessControl: access,
            authenticationContext: context
        )
        trace("register: key made")
        let point = key.publicKey.rawRepresentation

        let registration = try passkeyRegisterDeviceBound(
            rpId: rpId,
            x: Data(point.prefix(32)),
            y: Data(point.suffix(32)),
            userVerified: true
        )
        let attestationObject = registration.attestationObject
        #if DEBUG
        // The flags byte sits 32 bytes into the authenticator data, which
        // in a `none` attestation object starts at byte 30.
        if attestationObject.count >= 83 {
            let base = attestationObject.startIndex
            let flags = String(format: "%02x", attestationObject[base + 62])
            let aaguid = hex(attestationObject.subdata(in: (base + 67)..<(base + 83)))
            trace("register: sending flags \(flags), aaguid \(aaguid)")
        }
        #endif
        let record = Record(
            credentialId: registration.credentialId,
            rpId: rpId,
            userName: userName,
            userHandle: userHandle,
            created: Date(),
            key: key.dataRepresentation
        )
        trace("register: core bytes built, attestation \(registration.attestationObject.count) bytes")
        // WebAuthn: one passkey per site and account on an authenticator.
        // A new one for the same account takes the old one's place (#10).
        let replaced = forRpId(rpId).filter { $0.userHandle == userHandle }
        try save(record)
        trace("register: file saved")
        for old in replaced where old.credentialId != record.credentialId {
            delete(old)
            trace("register: replaced an older passkey for the same account")
        }
        ASCredentialIdentityStore.shared.saveCredentialIdentities([identity(for: record)])
        trace("register: identity handed to iOS")
        return ASPasskeyRegistrationCredential(
            relyingParty: rpId,
            clientDataHash: clientDataHash,
            credentialID: registration.credentialId,
            attestationObject: attestationObject
        )
    }

    /// Sign in. The signature is made inside the Enclave.
    static func assertion(
        record: Record,
        clientDataHash: Data,
        context: LAContext
    ) throws -> ASPasskeyAssertionCredential {
        trace("sign in: start for \(record.rpId), handle \(record.key.count) bytes")
        let key: SecureEnclave.P256.Signing.PrivateKey
        do {
            key = try SecureEnclave.P256.Signing.PrivateKey(
                dataRepresentation: record.key,
                authenticationContext: context
            )
        } catch {
            trace("sign in: key would not load: \(String(reflecting: error))")
            throw Failure.keyUnusable
        }
        trace("sign in: key loaded")
        let authenticatorData = passkeyDeviceAuthenticatorData(rpId: record.rpId, userVerified: true)
        let message = passkeySignedMessage(
            authenticatorData: authenticatorData,
            clientDataHash: clientDataHash
        )
        let signature: Data
        do {
            signature = try key.signature(for: message).derRepresentation
        } catch {
            trace("sign in: signing failed: \(String(reflecting: error))")
            throw error
        }
        trace("sign in: signed, \(signature.count) bytes, flags \(String(format: "%02x", authenticatorData[authenticatorData.startIndex + 32]))")
        return ASPasskeyAssertionCredential(
            userHandle: record.userHandle,
            relyingParty: record.rpId,
            signature: signature,
            clientDataHash: clientDataHash,
            authenticatorData: authenticatorData,
            credentialID: record.credentialId
        )
    }

    /// Forget a passkey. The Enclave key has no other copy of its handle,
    /// so this is final.
    static func delete(_ record: Record) {
        try? FileManager.default.removeItem(at: file(record.credentialId))
        ASCredentialIdentityStore.shared.removeCredentialIdentities([identity(for: record)])
    }

    private static func save(_ record: Record) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        let url = file(record.credentialId)
        try JSONEncoder().encode(record).write(
            to: url,
            options: [.atomic, .completeFileProtection]
        )
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
