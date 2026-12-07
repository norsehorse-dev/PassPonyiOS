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

    private static let lockOnLeaveKey = "passpony.lockOnLeave"

    /// 3.0, the owner's switch in Settings, off by default: lock as soon
    /// as the app leaves the foreground, and ask every time AutoFill is
    /// used, with no grace window. Kept in the app group so the AutoFill
    /// extension reads the same answer.
    static var locksOnLeave: Bool {
        get { defaults.bool(forKey: lockOnLeaveKey) }
        set { defaults.set(newValue, forKey: lockOnLeaveKey) }
    }

    /// Set by an unlock in this process and cleared by a lock. With
    /// `locksOnLeave` an unlock elsewhere (the AutoFill extension, or the
    /// app as seen from the extension) opens nothing here.
    private static var unlockedInThisProcess = false

    /// True while a prior auth is still within the grace window.
    static var isFresh: Bool {
        if locksOnLeave, !unlockedInThisProcess { return false }
        let last = defaults.double(forKey: lastUnlockKey)
        // A stamp in the future means the clock was set back; without the
        // lower bound that kept the window open for as long as the clock
        // stayed behind (#10).
        let elapsed = Date().timeIntervalSince1970 - last
        return last > 0 && elapsed >= 0 && elapsed < gracePeriod
    }

    /// Whether this device can check who is holding it. False on a device
    /// with no passcode: PassPony still opens there, since there is
    /// nothing to ask for, but a passkey is then used without the
    /// user-verified flag, because nobody was verified (#10).
    static var verifiesOwner: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        #endif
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
        unlockedInThisProcess = true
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
        unlockedInThisProcess = false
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
        if await evaluate(reason: reason, retriesLeft: 4) { return true }
        return false
    }

    private static func evaluate(reason: String, retriesLeft: Int) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            #if targetEnvironment(simulator)
            markUnlocked()
            return true
            #else
            // No passcode on this device: there is nothing to ask for, so
            // the store opens (the owner's choice, see `verifiesOwner`).
            // Anything else that stops the check fails closed (#10).
            if error?.code == LAError.Code.passcodeNotSet.rawValue {
                markUnlocked()
                return true
            }
            DevicePasskeys.trace("unlock: cannot evaluate: \(String(reflecting: error))")
            return false
            #endif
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
            // Never asked twice: the owner's own answer, and refusals the
            // system makes on purpose or that cannot change in half a second.
            let noRetry: Set<LAError.Code> = [
                .userCancel, .userFallback, .biometryLockout,
                .systemCancel, .appCancel, .invalidContext,
                .passcodeNotSet, .biometryNotAvailable, .biometryNotEnrolled,
            ]
            let ownersChoice = code.map(noRetry.contains) ?? false
            // "Caller is not running foreground" (seen on a device, Dec
            // 2026): the extension asked before its sheet was on screen.
            // That one is worth a few tries; any other instant refusal
            // gets one.
            let notOnScreenYet = code == .notInteractive
            if retriesLeft > 0, took < 1, !ownersChoice {
                try? await Task.sleep(nanoseconds: 400_000_000)
                DevicePasskeys.trace("unlock: asking once more, \(retriesLeft - 1) tries left after this")
                return await evaluate(reason: reason, retriesLeft: notOnScreenYet ? retriesLeft - 1 : 0)
            }
            DevicePasskeys.trace("unlock: gave up")
            return false
        }
    }
}
