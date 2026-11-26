// 3.0: device keys. An age identity whose private half lives in this
// iPhone's Secure Enclave and cannot be copied off it. Starting point:
// PassPonyiOS #3, ported by hand. The crypto is AgePonyCore's, the same
// code AgePony ships.
//
// Two kinds, one per kind of store:
// - classic, `age1tag1...` (P-256), for classic stores;
// - post-quantum, `age1tagpq1...` (ML-KEM-768 with P-256), for
//   post-quantum stores. On iOS 26 and later both halves are Enclave keys.
//   Below iOS 26 the Enclave has no ML-KEM, so the ML-KEM seed is kept in
//   the key file and only the P-256 half is hardware-bound; opening an
//   entry still needs both halves, so it still needs this phone.
//
// Every use needs the owner (`.userPresence`: Face ID, Touch ID or the
// passcode). The unlock's `LAContext` is passed in, so one unlock covers
// the session instead of one prompt per entry.
//
// The key files are opaque handles, useless on any other device. They are
// excluded from backups, and a key that will not load (a backup restored
// onto another iPhone, an erased Enclave) is reported as unavailable; it
// never takes the engine down, and the software identities keep working.

import AgePonyCore
import Foundation
import LocalAuthentication

enum EnclaveAgeIdentity {
    enum SetupError: Error {
        /// This device has no Secure Enclave (or it is a simulator without one).
        case unavailable
        /// A key of this kind already exists. Never replaced: old entries
        /// may depend on it.
        case alreadyExists
    }

    static var isAvailable: Bool {
        #if DEBUG
        if softwareStandIn { return true }
        #endif
        return SecureEnclaveKeyAgreement.isAvailable
    }

    #if DEBUG
    /// DEBUG builds only, for the simulator, which has no Secure Enclave:
    /// launched with `-softwareDeviceKey`, "Create device key" makes a
    /// software key that behaves like a device key everywhere in the app
    /// (same recipients, same stanzas, same screens) but never prompts and
    /// protects nothing. It exists so the setup flow can be exercised
    /// without hardware. The marker below is compiled out of release
    /// builds, where such a file simply fails to load.
    static var softwareStandIn: Bool {
        ProcessInfo.processInfo.arguments.contains("-softwareDeviceKey")
    }

    private static let standInMagic = Data("PPDEBUGSOFTKEY\0\0".utf8)

    private static func standInIdentity(_ blob: Data, postQuantum: Bool) -> TagIdentity? {
        guard blob.count == standInMagic.count + 32, blob.prefix(standInMagic.count) == standInMagic else {
            return nil
        }
        let secret = Data(blob.suffix(32))
        if postQuantum {
            return try? TagIdentity.softwareHybrid(seed: secret)
        }
        return try? TagIdentity.softwareClassic(scalar: secret)
    }

    private static func makeStandIn(postQuantum: Bool) throws -> Data {
        // A random 32 bytes is a valid P-256 scalar except with negligible
        // probability; retry rather than assume.
        for _ in 0..<8 {
            let blob = standInMagic + Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
            if standInIdentity(blob, postQuantum: postQuantum) != nil { return blob }
        }
        throw SetupError.unavailable
    }
    #endif

    private static func keyFile(postQuantum: Bool) -> URL {
        StorePaths.container.appendingPathComponent(postQuantum ? "age-enclave-key-pq" : "age-enclave-key")
    }

    /// The 1249-byte public key of the post-quantum identity, which
    /// rebuilding it needs. Public, but kept beside the key.
    private static var pqPublicFile: URL {
        StorePaths.container.appendingPathComponent("age-enclave-key-pq.pub")
    }

    static func exists(postQuantum: Bool) -> Bool {
        FileManager.default.fileExists(atPath: keyFile(postQuantum: postQuantum).path)
    }

    /// True when this device has a device key of either kind.
    static var anyExists: Bool { exists(postQuantum: false) || exists(postQuantum: true) }

    /// Make this device's key of one kind. An explicit user action only.
    /// Returns its recipient string.
    static func create(postQuantum: Bool) throws -> String {
        guard isAvailable else { throw SetupError.unavailable }
        guard !exists(postQuantum: postQuantum) else { throw SetupError.alreadyExists }
        let file = keyFile(postQuantum: postQuantum)
        #if DEBUG
        if softwareStandIn {
            try write(try makeStandIn(postQuantum: postQuantum), to: file, overwrite: false)
            guard let recipient = recipient(postQuantum: postQuantum) else { throw SetupError.unavailable }
            return recipient
        }
        #endif
        if postQuantum {
            let made = try SecureEnclaveTagPQ.generate(protection: .userPresence)
            try write(made.publicKey, to: pqPublicFile, overwrite: true)
            try write(made.privateKeyMaterial, to: file, overwrite: false)
        } else {
            let made = try SecureEnclaveKeyAgreement.generate(protection: .userPresence)
            try write(made.dataRepresentation, to: file, overwrite: false)
        }
        guard let recipient = recipient(postQuantum: postQuantum) else {
            // The key was written but does not load back: do not leave a
            // file behind that claims a key exists.
            try? FileManager.default.removeItem(at: file)
            throw SetupError.unavailable
        }
        return recipient
    }

    private static func write(_ data: Data, to url: URL, overwrite: Bool) throws {
        // `.withoutOverwriting` cannot be combined with `.atomic`.
        let options: Data.WritingOptions = overwrite
            ? [.atomic, .completeFileProtection]
            : [.withoutOverwriting, .completeFileProtection]
        try data.write(to: url, options: options)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        try? target.setResourceValues(values)
    }

    /// The identity of one kind, or nil when this device has none or it
    /// will not load. Building it never prompts; using it to decrypt does,
    /// unless `context` has already been evaluated.
    static func identity(postQuantum: Bool, context: LAContext?) -> TagIdentity? {
        guard exists(postQuantum: postQuantum),
              let blob = try? Data(contentsOf: keyFile(postQuantum: postQuantum)) else { return nil }
        #if DEBUG
        if let standIn = standInIdentity(blob, postQuantum: postQuantum) { return standIn }
        #endif
        if postQuantum {
            guard let publicKey = try? Data(contentsOf: pqPublicFile) else { return nil }
            return try? SecureEnclaveTagPQ.identity(
                privateKeyMaterial: blob, publicKey: publicKey, authenticationContext: context
            )
        }
        let agreement = SecureEnclaveKeyAgreement(dataRepresentation: blob, authenticationContext: context)
        guard let point = try? agreement.publicUncompressed() else { return nil }
        return try? TagIdentity.classic(publicKey: point, p256: agreement)
    }

    /// The recipient string of this device's key of one kind. No prompt.
    static func recipient(postQuantum: Bool) -> String? {
        identity(postQuantum: postQuantum, context: nil)?.recipient.toBech32()
    }

    /// True when a key file exists but the key will not load on this
    /// device, so the app can say the device key is gone.
    static func isBroken(postQuantum: Bool) -> Bool {
        exists(postQuantum: postQuantum) && recipient(postQuantum: postQuantum) == nil
    }

    /// Both kinds this device holds, post-quantum first, for a decrypt.
    static func identities(context: LAContext?) -> [TagIdentity] {
        [true, false].compactMap { identity(postQuantum: $0, context: context) }
    }
}
