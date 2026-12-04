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
        .task {
            model.openStore()
            model.importInbox()
            if onboardingCompleted { await unlock() }
        }
        .onChange(of: scenePhase) { _, phase in
            guard onboardingCompleted else { return }
            switch phase {
            case .background:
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
                model.importInbox()
                // 3.0: whatever syncs a folder store may have changed it.
                Task { await model.reloadFolderStore() }
                // 3.0: the AutoFill extension may have saved a passkey
                // into the store while the app was away (#10).
                model.refreshAfterReturn()
                    if locked, !UnlockGate.isOpen {
                    Task { await unlock() }
                } else if UnlockGate.isOpen {
                    locked = false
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

    private func unlock() async {
        if UnlockGate.isOpen {
            locked = false
            return
        }
        locked = !(await UnlockGate.authenticate())
        // 3.0: with a device key the passkey index is only rebuilt once
        // the owner has authenticated, so do it now.
        if !locked, EnclaveAgeIdentity.anyExists { model.rebuildPasskeyIndex() }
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
