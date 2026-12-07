import SwiftUI

@main
struct PassPonyApp: App {
    @StateObject private var model = AppModel()

    init() {
        // Point Bundle.main at the stored language override before any view
        // resolves a string, so a launch in an overridden language starts
        // correct everywhere.
        AppLanguage.activate()
        #if DEBUG
        // App Store screenshots (fastlane snapshot, -seedDemoStore): skip
        // the tour, the key backup banner and the unlock prompt (the
        // simulator may have a passcode set) so the UI test lands straight
        // on the demo store. DEBUG builds only.
        if ProcessInfo.processInfo.arguments.contains("-seedDemoStore") {
            UserDefaults.standard.set(true, forKey: "passpony.onboardingCompleted")
            KeyBackupState.markBackedUp()
            UnlockGate.markUnlocked()
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("passpony.onboardingCompleted") private var onboardingCompleted = false
    @State private var locked = true
    /// One prompt at a time: the launch task and the first "active" both
    /// ask, and two prompts cancel each other (#10).
    @State private var unlocking = false
    /// Only a return from the background asks by itself. The system's
    /// prompt takes the app out of "active" and puts it back when it
    /// closes, so asking on every "active" brought a cancelled prompt
    /// straight back, with no way to reach the Unlock button (#10).
    @State private var cameFromBackground = false
    /// Regular on an iPad window, and on the inner display of an iPhone
    /// Duo, which is regular in both directions whichever way it is held.
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The window's width, once laid out. A regular width is not always
    /// room for two columns (an open iPhone Duo held upright, a slim iPad
    /// window), so the two-column layout also asks for the space itself.
    /// The device and its orientation are never asked.
    @State private var windowWidth: CGFloat?
    /// 3.0: what another password manager's export handed over, kept
    /// until the import sheet is closed. Shown only while unlocked.
    @State private var exchangeBatch: ExchangeBatch?
    @State private var exchangeError: String?
    /// 3.0: a `.passpony-entry` file opened with the app, kept until its
    /// sheet is closed. Shown only while unlocked.
    @State private var incomingShare: IncomingShare?

    var body: some View {
        Group {
            if onboardingCompleted {
                Group {
                    if sizeClass == .regular, (windowWidth ?? .infinity) >= WideStoreView.minimumWidth {
                        WideStoreView()
                    } else {
                        NavigationStack {
                            StoreListView()
                        }
                    }
                }
                .redacted(reason: locked ? .privacy : [])
                .overlay {
                    if locked {
                        LockedView {
                            Task { await unlock() }
                        }
                    }
                }
            } else {
                // First run (or a replay from Settings): the tour replaces
                // the lock screen and the store list until finished or
                // skipped. The store is already open so the interactive
                // slides act on the real thing.
                OnboardingView {
                    onboardingCompleted = true
                    // Reopen so anything gated on tour completion (the
                    // DEBUG demo seed in particular) runs now instead of
                    // waiting for the next launch.
                    model.openStore()
                    Task { await unlock() }
                }
            }
        }
        // Live language override. No .id() here: remounting the whole tree
        // would tear down and re-present the Settings sheet (a visible
        // jump). The mounted surfaces re-key themselves instead
        // (SettingsView's Form, StoreListView's List, OnboardingView's
        // pager).
        .environment(\.locale, model.language.isEmpty ? .autoupdatingCurrent : Locale(identifier: model.language))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        // 3.0 (#10): the lock is a window above everything, sheets included.
        .onChange(of: locked, initial: true) { _, isLocked in syncCurtain(isLocked) }
        .onChange(of: onboardingCompleted) { _, _ in syncCurtain(locked) }
        .task {
            model.openStore()
            model.importInbox()
            if onboardingCompleted { await unlock() }
        }
        .onChange(of: scenePhase) { _, phase in
            guard onboardingCompleted else { return }
            switch phase {
            case .background:
                cameFromBackground = true
                // Restart the grace window from now while unlocked; a
                // locked app stays locked.
                if UnlockGate.locksOnLeave {
                    // 3.0, the owner's choice: no grace window at all.
                    UnlockGate.lock()
                    locked = true
                } else {
                    if !locked { UnlockGate.markLeftForeground() }
                    if !UnlockGate.isOpen { locked = true }
                }
            case .active:
                // Back from the background after the grace window ran out:
                // lock. Leaving stamped the window's start, so "not open"
                // here means away for longer than that. Checked only on a
                // return, because during a long session the stamp ages
                // while the app is legitimately unlocked.
                if cameFromBackground, !locked, !UnlockGate.isOpen { locked = true }
                if locked, !UnlockGate.isOpen {
                    // A window that appeared since gets its curtain too.
                    syncCurtain(true)
                    if cameFromBackground {
                        cameFromBackground = false
                        Task { await unlock() }
                    }
                } else {
                    cameFromBackground = false
                    if UnlockGate.isOpen { locked = false }
                    // Only when unlocked: reading the store again can ask
                    // to add a key or show what was imported, and none of
                    // that belongs behind a lock nobody has opened (#10).
                    afterReturn()
                }
            default:
                break
            }
        }
        .onOpenURL { url in
            guard url.pathExtension.lowercased() == EntryShare.fileExtension else { return }
            // A file from another app may need its access opened first.
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { return }
            incomingShare = IncomingShare(sealed: data)
            // The system's copy in the app's inbox has done its job.
            if url.path.contains("/Inbox/") { try? FileManager.default.removeItem(at: url) }
        }
        .sheet(item: Binding(
            get: { locked ? nil : incomingShare },
            set: { if !locked { incomingShare = $0 } }
        )) { share in
            ImportSharedEntryView(incoming: share) { incomingShare = nil }
                .environmentObject(model)
        }
        .modifier(CredentialExchangeReceiver(
            onBatch: { exchangeBatch = $0 },
            onError: { exchangeError = $0 }
        ))
        .sheet(item: Binding(
            get: { locked ? nil : exchangeBatch },
            set: { if !locked { exchangeBatch = $0 } }
        )) { batch in
            CredentialImportView(batch: batch) { exchangeBatch = nil }
                .environmentObject(model)
        }
        .alert(
            "The import did not arrive",
            isPresented: Binding(get: { exchangeError != nil }, set: { if !$0 { exchangeError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: exchangeError ?? "")
        }
    }

    fileprivate func unlock() async {
        if UnlockGate.isOpen {
            locked = false
            return
        }
        guard !unlocking else { return }
        unlocking = true
        defer { unlocking = false }
        locked = !(await UnlockGate.authenticate())
        if !locked { afterReturn() }
        // 3.0: with a device key the passkey index is only rebuilt once
        // the owner has authenticated, so do it now.
        if !locked, EnclaveAgeIdentity.anyExists { model.rebuildPasskeyIndex() }
    }
}

extension RootView {
    /// What coming back to the app catches up on, once it is unlocked.
    fileprivate func afterReturn() {
        model.importInbox()
        // 3.0: whatever syncs a folder store may have changed it.
        Task { await model.reloadFolderStore() }
        // 3.0: the AutoFill extension may have saved a passkey into the
        // store while the app was away (#10).
        model.refreshAfterReturn()
    }

    /// The lock window follows `locked`. During the first-run tour there
    /// is nothing to lock yet.
    fileprivate func syncCurtain(_ isLocked: Bool) {
        if isLocked, onboardingCompleted {
            LockCurtain.raise(
                LockedView { Task { await unlock() } }
                    .environment(
                        \.locale,
                        model.language.isEmpty ? .autoupdatingCurrent : Locale(identifier: model.language)
                    )
            )
        } else {
            LockCurtain.lower()
        }
    }
}

struct LockedView: View {
    var onUnlock: () -> Void

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(.secondary)
                Text("PassPony is locked")
                    .font(.headline)
                Button("Unlock", action: onUnlock)
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}
