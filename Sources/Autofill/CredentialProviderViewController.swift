import AuthenticationServices
import SwiftUI
import os

private let log = Logger(
    subsystem: "dev.norsehorse.passpony.autofill",
    category: "provider"
)

/// The autofill extension. P3/P4 flow per the spike memo
/// (PassPonyCore docs/spike-corenfc-credential-extension.md):
/// - without-UI path serves from the app-group store when possible,
///   else throws userInteractionRequired;
/// - with-UI path shows the entry picker (and, in week one, the spike checks).
final class CredentialProviderViewController: ASCredentialProviderViewController {

    // MARK: Without UI — the 95% path.
    //
    // Works today because the identities file carries no passphrase gate yet.
    // When the unlock policy lands (biometric gate / cached passphrase per
    // the spike memo), this path first checks cache validity and escalates
    // with userInteractionRequired on a miss.

    /// The shared fill: resolve the identity, open the store, decrypt.
    /// Both request paths use this and map failures to the error code
    /// appropriate for their context.
    private func credential(
        for credentialRequest: ASCredentialRequest
    ) -> Result<ASPasswordCredential, Error> {
        guard
            let identity = credentialRequest.credentialIdentity as? ASPasswordCredentialIdentity,
            let name = identity.recordIdentifier
        else {
            return .failure(ASExtensionError(.credentialIdentityNotFound))
        }
        do {
            let format = StorePaths.currentFormat
            let store = try PassStore.open(
                root: StorePaths.storeRoot.path,
                format: format
            )
            let content = try store.readEntry(
                name: name,
                backend: EngineProvider.engine(for: format)
            )
            let password = String(
                data: entryPassword(content: content), encoding: .utf8
            ) ?? ""
            let username = entryFields(content: content)
                .first { $0.key == "username" || $0.key == "login" }?
                .value ?? ""
            return .success(ASPasswordCredential(user: username, password: password))
        } catch {
            return .failure(error)
        }
    }

    override func provideCredentialWithoutUserInteraction(
        for credentialRequest: ASCredentialRequest
    ) {
        if let passkeyRequest = credentialRequest as? ASPasskeyCredentialRequest {
            DevicePasskeys.trace("controller: sign in without UI asked, gate open \(UnlockGate.isOpen)")
            // 3.0: with "lock when leaving" on, every use asks.
            guard UnlockGate.isOpen, !UnlockGate.locksOnLeave else { return cancel(.userInteractionRequired) }
            // 3.0: the Secure Enclave wants the owner for a device-bound
            // passkey, and this path may not show anything. Unless this
            // process has already authenticated, go to the path that can.
            // The same when the owner asked to be asked every time (#10).
            if deviceRecord(for: passkeyRequest) != nil,
               !UnlockGate.hasEvaluatedContext || DevicePasskeys.alwaysAsks {
                DevicePasskeys.trace("controller: sign in without UI, handing over to the UI path")
                return cancel(.userInteractionRequired)
            }
            switch passkeyAssertion(for: passkeyRequest) {
            case .success(let credential):
                DevicePasskeys.trace("controller: sign in without UI answered, flags \(Self.flags(credential))")
                extensionContext.completeAssertionRequest(using: credential)
            case .failure(let error):
                DevicePasskeys.trace("controller: sign in without UI failed: \(String(reflecting: error))")
                log.error("no-UI passkey failed: \(String(describing: error), privacy: .public)")
                cancel(.userInteractionRequired)
            }
            return
        }
        guard UnlockGate.isOpen, !UnlockGate.locksOnLeave else {
            log.info("no-UI fill: unlock window lapsed, escalating to UI")
            return cancel(.userInteractionRequired)
        }
        switch credential(for: credentialRequest) {
        case .success(let credential):
            extensionContext.completeRequest(withSelectedCredential: credential)
        case .failure(let error):
            log.error("no-UI fill failed: \(String(describing: error), privacy: .public) store=\(StorePaths.storeRoot.path, privacy: .public)")
            cancel(.userInteractionRequired)
        }
    }

    private func cancel(_ code: ASExtensionError.Code) {
        extensionContext.cancelRequest(withError: NSError(
            domain: ASExtensionErrorDomain,
            code: code.rawValue
        ))
    }

    // MARK: With UI, single credential — the grace window lapsed. iOS
    // re-invokes us here after userInteractionRequired; run the system auth
    // sheet, then serve the same fill. Failures here must NOT cancel with
    // userInteractionRequired (we ARE the interactive path; iOS just
    // dismisses and nothing fills) — they end the request as failed.

    override func prepareInterfaceToProvideCredential(
        for credentialRequest: ASCredentialRequest
    ) {
        AppLanguage.activate()
        if let passkeyRequest = credentialRequest as? ASPasskeyCredentialRequest {
            Task { @MainActor in
                DevicePasskeys.trace("controller: sign in with UI requested")
                guard await UnlockGate.authenticate(reason: L("Unlock PassPony to use your passkey")) else {
                    DevicePasskeys.trace("controller: unlock declined")
                    return self.cancel(.userCanceled)
                }
                DevicePasskeys.trace("controller: sign in with UI, unlocked, device passkey \(self.deviceRecord(for: passkeyRequest) != nil)")
                switch self.passkeyAssertion(for: passkeyRequest) {
                case .success(let credential):
                    DevicePasskeys.trace("controller: sign in with UI answering, flags \(Self.flags(credential))")
                    let expired = await self.extensionContext.completeAssertionRequest(using: credential)
                    DevicePasskeys.trace("controller: sign in answer handed over, expired: \(expired)")
                case .failure(let error):
                    DevicePasskeys.trace("controller: sign in failed: \(String(reflecting: error))")
                    log.error("UI passkey failed: \(String(describing: error), privacy: .public)")
                    self.cancel(.failed)
                }
            }
            return
        }
        Task { @MainActor in
            guard await UnlockGate.authenticate(reason: L("Unlock to fill your password")) else {
                log.info("UI fill: authentication declined")
                return self.cancel(.userCanceled)
            }
            switch self.credential(for: credentialRequest) {
            case .success(let credential):
                self.extensionContext.completeRequest(withSelectedCredential: credential)
            case .failure(let error):
                log.error("UI fill failed: \(String(describing: error), privacy: .public) store=\(StorePaths.storeRoot.path, privacy: .public)")
                self.cancel(.failed)
            }
        }
    }

    // MARK: With UI

    override func prepareCredentialList(
        for serviceIdentifiers: [ASCredentialServiceIdentifier]
    ) {
        // The extension is a separate process; adopt the app's language
        // override before building the picker UI.
        AppLanguage.activate()
        let host = UIHostingController(
            rootView: AutofillPickerView(
                serviceHint: serviceIdentifiers.first?.identifier ?? "",
                onPick: { [weak self] password, username in
                    self?.extensionContext.completeRequest(
                        withSelectedCredential: ASPasswordCredential(
                            user: username,
                            password: password
                        )
                    )
                },
                onCancel: { [weak self] in
                    self?.extensionContext.cancelRequest(withError: NSError(
                        domain: ASExtensionErrorDomain,
                        code: ASExtensionError.userCanceled.rawValue
                    ))
                }
            )
        )
        embed(host)
    }

    private func embed(_ host: UIViewController) {
        addChild(host)
        view.addSubview(host.view)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.didMove(toParent: self)
    }

    // MARK: Passkeys (2.0 rc3)

    /// The flags byte of an answer's authenticator data, for the trail.
    private static func flags(_ credential: ASPasskeyAssertionCredential) -> String {
        let data = credential.authenticatorData
        return data.count > 32 ? String(format: "%02x", data[data.startIndex + 32]) : "none"
    }

    /// 3.0: the device-bound passkey a request is for, when it is one.
    private func deviceRecord(for request: ASPasskeyCredentialRequest) -> DevicePasskeys.Record? {
        guard let identity = request.credentialIdentity as? ASPasskeyCredentialIdentity else { return nil }
        return DevicePasskeys.find(credentialId: identity.credentialID)
    }

    private func passkeyAssertion(
        for request: ASPasskeyCredentialRequest
    ) -> Result<ASPasskeyAssertionCredential, Error> {
        if let record = deviceRecord(for: request) {
            return Result {
                try DevicePasskeys.assertion(
                    record: record,
                    clientDataHash: request.clientDataHash,
                    context: UnlockGate.sessionContext
                )
            }
        }
        guard
            let identity = request.credentialIdentity as? ASPasskeyCredentialIdentity,
            let entryName = PasskeyVault.entryName(for: identity)
        else {
            return .failure(ASExtensionError(.credentialIdentityNotFound))
        }
        return Result {
            try PasskeyVault.assertion(
                entryName: entryName,
                rpId: identity.relyingPartyIdentifier,
                credentialId: identity.credentialID,
                clientDataHash: request.clientDataHash
            )
        }
    }

    /// The site asked to create a passkey and the person chose PassPony.
    override func prepareInterface(forPasskeyRegistration registrationRequest: ASCredentialRequest) {
        AppLanguage.activate()
        guard
            let request = registrationRequest as? ASPasskeyCredentialRequest,
            let identity = request.credentialIdentity as? ASPasskeyCredentialIdentity
        else {
            return cancel(.failed)
        }
        guard request.supportedAlgorithms.contains(.ES256) else {
            log.info("passkey registration: site offers no ES256")
            return cancel(.failed)
        }
        let rpId = identity.relyingPartyIdentifier
        // WebAuthn: a credential the site already lists means "already
        // registered"; the site shows its own message for that.
        let known = PasskeyIndex.forRpId(rpId, format: StorePaths.currentFormat).map(\.credentialId)
            + DevicePasskeys.forRpId(rpId).map(\.credentialId)
        DevicePasskeys.trace("controller: registration asked, site excludes \(request.excludedCredentials?.count ?? 0), \(known.count) known here")
        if let excluded = request.excludedCredentials,
           excluded.contains(where: { ex in known.contains(ex.credentialID) }) {
            DevicePasskeys.trace("controller: one of ours is on the site's exclude list, refusing")
            return cancel(.matchedExcludedCredential)
        }
        let clientDataHash = request.clientDataHash
        let userHandle = identity.userHandle
        let userName = identity.userName
        let suggested = PasskeyVault.suggestedEntry(rpId: rpId, userHandle: userHandle, userName: userName)
        DevicePasskeys.trace("controller: build 3 save sheet, suggests \(suggested), \(known.count) known for the site, handle \(userHandle.count) bytes \(userHandle.base64URL.suffix(10))")
        let showSheet = { [weak self] in
            guard let self else { return }
            self.embed(UIHostingController(rootView: PasskeyRegistrationView(
            rpId: rpId,
            userName: userName,
            suggested: suggested,
            onSave: { [weak self] entryName in
                DevicePasskeys.trace("controller: Save tapped, device only \(entryName == nil), gate open \(UnlockGate.isOpen)")
                // Ask when locked, when every use asks ("lock when
                // leaving"), and for a device-bound passkey whose owner
                // asked to be asked every time (#10).
                if !UnlockGate.isOpen || UnlockGate.locksOnLeave
                    || (entryName == nil && DevicePasskeys.alwaysAsks) {
                    guard await UnlockGate.authenticate(reason: L("Unlock PassPony to use your passkey")) else {
                        return L("PassPony needs to be unlocked to save the passkey.")
                    }
                }
                do {
                    let credential: ASPasskeyRegistrationCredential
                    if let entryName {
                        credential = try PasskeyVault.register(
                            entryName: entryName,
                            rpId: rpId,
                            userHandle: userHandle,
                            userName: userName,
                            clientDataHash: clientDataHash
                        )
                    } else {
                        // 3.0: on this device only. No store is touched.
                        credential = try DevicePasskeys.register(
                            rpId: rpId,
                            userHandle: userHandle,
                            userName: userName,
                            clientDataHash: clientDataHash,
                            context: UnlockGate.sessionContext
                        )
                    }
                    DevicePasskeys.trace("controller: answering iOS, device only \(entryName == nil)")
                    // The Bool is "expired": false means iOS still had the
                    // request open and took the answer.
                    let expired = await self?.extensionContext.completeRegistrationRequest(using: credential)
                    DevicePasskeys.trace("controller: answer handed over, expired: \(String(describing: expired))")
                    return nil
                } catch {
                    DevicePasskeys.trace("controller: failed: \(String(reflecting: error))")
                    log.error("passkey registration failed: \(String(describing: error), privacy: .public)")
                    #if DEBUG
                    // Debug builds show what actually failed, under the
                    // message a release build shows alone.
                    return error.ponyMessage + "\n\n" + String(reflecting: error)
                    #else
                    return error.ponyMessage
                    #endif
                }
            },
            onCancel: { [weak self] in self?.cancel(.userCanceled) }
            )))
        }
        showSheet()
    }

    /// iOS asks for PassPony's passkeys for a site (the person chose
    /// PassPony rather than one of the suggested passkeys).
    override func prepareCredentialList(
        for serviceIdentifiers: [ASCredentialServiceIdentifier],
        requestParameters: ASPasskeyCredentialRequestParameters
    ) {
        AppLanguage.activate()
        let rpId = requestParameters.relyingPartyIdentifier
        let allowed = requestParameters.allowedCredentials
        // 3.0: the store's passkeys, then the ones kept on this device.
        let deviceRefs = DevicePasskeys.forRpId(rpId).map { record in
            PasskeyIndex.Ref(
                rpId: record.rpId,
                entryName: record.userName.isEmpty ? record.rpId : record.userName,
                credentialId: record.credentialId,
                userHandle: record.userHandle,
                deviceBound: true
            )
        }
        let refs = (PasskeyIndex.forRpId(rpId, format: StorePaths.currentFormat) + deviceRefs)
            .filter { allowed.isEmpty || allowed.contains($0.credentialId) }
        let clientDataHash = requestParameters.clientDataHash
        DevicePasskeys.trace("controller: picker for \(rpId), \(refs.count) passkeys, \(allowed.count) allowed")
        embed(UIHostingController(rootView: PasskeyPickerView(
            rpId: rpId,
            refs: refs,
            onPick: { [weak self] ref in
                guard await UnlockGate.authenticate(reason: L("Unlock PassPony to use your passkey")) else {
                    return L("PassPony needs to be unlocked to use the passkey.")
                }
                do {
                    let credential: ASPasskeyAssertionCredential
                    if ref.deviceBound, let record = DevicePasskeys.find(credentialId: ref.credentialId) {
                        credential = try DevicePasskeys.assertion(
                            record: record,
                            clientDataHash: clientDataHash,
                            context: UnlockGate.sessionContext
                        )
                    } else {
                        credential = try PasskeyVault.assertion(
                            entryName: ref.entryName,
                            rpId: rpId,
                            credentialId: ref.credentialId,
                            clientDataHash: clientDataHash
                        )
                    }
                    DevicePasskeys.trace("controller: picker answering, device \(ref.deviceBound), flags \(Self.flags(credential))")
                    let expired = await self?.extensionContext.completeAssertionRequest(using: credential)
                    DevicePasskeys.trace("controller: picker answer handed over, expired: \(String(describing: expired))")
                    return nil
                } catch {
                    DevicePasskeys.trace("controller: picker sign in failed: \(String(reflecting: error))")
                    log.error("passkey sign-in failed: \(String(describing: error), privacy: .public)")
                    return error.ponyMessage
                }
            },
            onCancel: { [weak self] in self?.cancel(.userCanceled) }
        )))
    }
}

struct AutofillPickerView: View {
    let serviceHint: String
    let onPick: (_ password: String, _ username: String) -> Void
    let onCancel: () -> Void

    @State private var entries: [EntryRef] = []
    /// 3.0: each entry's websites, from the websites index.
    @State private var sites: [String: [String]] = [:]
    @State private var search = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List(filtered, id: \.name) { entry in
                Button {
                    pick(entry.name)
                } label: {
                    Text(entry.name)
                }
            }
            .searchable(text: $search)
            .navigationTitle("Choose entry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                #if DEBUG
                // Dev-only capability spike; never ships in release builds.
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink("Spike") { SpikeChecksView() }
                }
                #endif
            }
            .task { load() }
            .overlay {
                if let error {
                    ContentUnavailableView(
                        "Store unavailable",
                        systemImage: "exclamationmark.triangle",
                        description: Text(error)
                    )
                }
            }
        }
        // Follow the app's in-app language override (app-group defaults).
        .environment(\.locale, AppLanguage.locale)
    }

    private var filtered: [EntryRef] {
        let visible = entries.filter { !$0.hidden }
        // Rank service-matching entries first, then the rest.
        let needle = search.isEmpty ? serviceHint : search
        guard !needle.isEmpty else { return visible }
        let lowered = needle.lowercased()
        // 3.0: an entry also matches when one of its websites is the site
        // being filled, whatever the entry is called.
        let hits = visible.filter { entry in
            entry.name.lowercased().contains(lowered)
                || (sites[entry.name] ?? []).contains { lowered.contains($0) || $0.contains(lowered) }
        }
        return search.isEmpty ? hits + visible.filter { !hits.contains($0) } : hits
    }

    private func load() {
        do {
            let store = try PassStore.open(
                root: StorePaths.storeRoot.path,
                format: StorePaths.currentFormat
            )
            entries = try store.entries()
            sites = SiteIndex.all(StorePaths.currentFormat)
        } catch {
            self.error = error.ponyMessage
        }
    }

    private func pick(_ name: String) {
        do {
            let format = StorePaths.currentFormat
            let store = try PassStore.open(
                root: StorePaths.storeRoot.path,
                format: format
            )
            let content = try store.readEntry(
                name: name,
                backend: EngineProvider.engine(for: format)
            )
            let password = String(
                data: entryPassword(content: content), encoding: .utf8
            ) ?? ""
            let username = entryFields(content: content)
                .first { $0.key == "username" || $0.key == "login" }?
                .value ?? ""
            onPick(password, username)
        } catch {
            self.error = error.ponyMessage
        }
    }
}
