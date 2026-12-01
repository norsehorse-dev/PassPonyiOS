// Unlock policy shared by app and extension via the app group — the
// PGPony 5-minute cache pattern applied to store access. Within the grace
// window, QuickType fills instantly and the app opens unlocked; outside it,
// biometric/passcode auth is required (system LAContext sheet).
//
// This gates *access*; it does not yet encrypt the identities file itself.
// Passphrase-protected identities (age -p) layer under this later, at which
// point the grace window guards the cached passphrase instead.

import Foundation
import LocalAuthentication

enum UnlockGate {
    /// Grace period between required auths. Configurable in settings later;
    /// 5 minutes is the PGPony default users already know.
    static let gracePeriod: TimeInterval = 5 * 60

    private static let lastUnlockKey = "passpony.lastUnlock"

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: StorePaths.appGroupID) ?? .standard
    }

    /// True while a prior auth is still within the grace window.
    static var isFresh: Bool {
        let last = defaults.double(forKey: lastUnlockKey)
        return last > 0 && Date().timeIntervalSince1970 - last < gracePeriod
    }

    /// 3.0: a device key cannot be used until this process has
    /// authenticated the owner, whatever the grace window says.
    static var deviceKeyNeedsUnlock: Bool {
        StorePaths.currentFormat == .passage && EnclaveAgeIdentity.anyExists && !hasEvaluatedContext
    }

    /// True when the store can be used right now without asking: inside
    /// the grace window and, with a device key, already authenticated in
    /// this process. With no device key this is exactly `isFresh`.
    static var isOpen: Bool { isFresh && !deviceKeyNeedsUnlock }

    static func markUnlocked() {
        defaults.set(Date().timeIntervalSince1970, forKey: lastUnlockKey)
    }

    /// 2.0: the grace window counts from when the app last left the
    /// foreground unlocked, not from the last unlock, so a long session
    /// followed by a quick trip to the file picker or camera does not come
    /// back to the lock screen. Only refreshes an existing stamp: after a
    /// panic lock there is none, and leaving does not create one. Call it
    /// only while unlocked; backgrounding the lock screen must never turn a
    /// stale stamp into a free unlock.
    static func markLeftForeground() {
        guard defaults.double(forKey: lastUnlockKey) > 0 else { return }
        defaults.set(Date().timeIntervalSince1970, forKey: lastUnlockKey)
    }

    /// The panic-lock action and background-expiry both land here.
    static func lock() {
        defaults.removeObject(forKey: lastUnlockKey)
        dropSessionContext()
    }

    // MARK: - 3.0: the session's authentication context

    private static let contextLock = NSLock()
    private static var storedContext: LAContext?
    private static var contextEvaluated = false

    /// One `LAContext` for the unlocked session, handed to the Secure
    /// Enclave with every device-key operation. When `authenticate` has
    /// evaluated it, those operations go through without another prompt.
    /// When it has not (a launch inside the grace window, the AutoFill
    /// extension), the first operation prompts once and the rest of the
    /// session reuses that. Locking throws it away.
    static var sessionContext: LAContext {
        contextLock.lock()
        defer { contextLock.unlock() }
        if let storedContext { return storedContext }
        let fresh = LAContext()
        storedContext = fresh
        return fresh
    }

    /// True when this process has authenticated the owner since the last
    /// lock, so a device key can be used without a prompt of its own.
    static var hasEvaluatedContext: Bool {
        contextLock.lock()
        defer { contextLock.unlock() }
        return storedContext != nil && contextEvaluated
    }

    private static func adopt(_ context: LAContext) {
        contextLock.lock()
        storedContext?.invalidate()
        storedContext = context
        contextEvaluated = true
        contextLock.unlock()
    }

    private static func dropSessionContext() {
        contextLock.lock()
        storedContext?.invalidate()
        storedContext = nil
        contextEvaluated = false
        contextLock.unlock()
    }

    /// Present the system auth sheet (Face ID / Touch ID / passcode).
    /// On devices without any protection configured (fresh simulator),
    /// auth is treated as passed — development convenience only; real
    /// devices always have at least a passcode path.
    ///
    /// 3.0: the AutoFill extension sometimes gets a refusal in the same
    /// second it asks, before the sheet could have been shown (seen on a
    /// device, Nov 2026: two passkey sign-ins failed that way and the
    /// third went through). Nobody declined anything, so a refusal that
    /// fast which is not the owner's own cancel is asked once more after
    /// half a second.
    static func authenticate(
        reason: String = L("Unlock your password store")
    ) async -> Bool {
        if await evaluate(reason: reason, mayRetry: true) { return true }
        return false
    }

    private static func evaluate(reason: String, mayRetry: Bool) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            markUnlocked()
            return true
        }
        let started = Date()
        do {
            let ok = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: reason
            )
            if ok {
                markUnlocked()
                adopt(context)
            }
            return ok
        } catch {
            let took = Date().timeIntervalSince(started)
            let code = (error as? LAError)?.code
            DevicePasskeys.trace("unlock: refused after \(String(format: "%.2f", took)) s: \(String(reflecting: error))")
            let ownersChoice = code == .userCancel || code == .userFallback || code == .biometryLockout
            if mayRetry, took < 1, !ownersChoice {
                try? await Task.sleep(nanoseconds: 500_000_000)
                DevicePasskeys.trace("unlock: asking once more")
                return await evaluate(reason: reason, mayRetry: false)
            }
            return false
        }
    }
}
