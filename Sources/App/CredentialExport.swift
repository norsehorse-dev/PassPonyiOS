import AuthenticationServices
import SwiftUI
import UIKit

/// 3.0: an entry as the item another password manager receives through
/// the system's credential exchange. The reverse of the import in
/// CredentialExchange.swift, and it takes the same kinds.
@available(iOS 26.0, *)
enum CredentialExchangeExport {
    /// Nil when the chosen kinds leave nothing of the entry to hand over.
    static func item(name: String, content: Data, kinds: ExchangeKinds) -> ASImportableItem? {
        let fields = entryFields(content: content)
        func field(_ names: [String]) -> String {
            fields.first { names.contains($0.key.lowercased()) }?.value ?? ""
        }
        let username = field(["username", "login", "user"])
        var credentials: [ASImportableCredential] = []

        if kinds.passwords, !entryIsOtpOnly(content: content) {
            let password = String(data: entryPassword(content: content), encoding: .utf8) ?? ""
            if !password.isEmpty {
                credentials.append(.basicAuthentication(.init(
                    userName: username.isEmpty ? nil : text(username),
                    password: ASImportableEditableField(
                        id: nil, fieldType: .concealedString, value: password, label: nil
                    )
                )))
            }
        }

        if kinds.codes, let totp = totp(in: content, fallbackUser: username) {
            credentials.append(.totp(totp))
        }

        if kinds.passkeys {
            for passkey in entryPasskeys(content: content) {
                // The key leaves the entry only here, for the hand-over.
                guard let assertion = try? passkeyAssert(value: passkey.value, userVerified: false) else {
                    continue
                }
                credentials.append(.passkey(.init(
                    credentialID: passkey.credentialId,
                    relyingPartyIdentifier: passkey.rpId,
                    userName: passkey.username,
                    userDisplayName: passkey.userDisplayName,
                    userHandle: passkey.userHandle,
                    key: assertion.keyPkcs8
                )))
            }
        }

        // Notes go along with a login; on their own they are no item.
        if credentials.isEmpty { return nil }
        if kinds.notes {
            let notes = entryNotes(content: content)
            if !notes.isEmpty { credentials.append(.note(.init(content: text(notes)))) }
        }

        var urls: [URL] = []
        if kinds.passwords {
            for value in fields.filter({ $0.key.lowercased() == "url" }).map(\.value) {
                let full = value.contains("://") ? value : "https://" + value
                if let url = URL(string: full), url.host != nil { urls.append(url) }
            }
        }
        // The form without dates needs iOS 26.1. A pass entry records no
        // dates of its own, so the hand-over's moment stands in for both.
        let now = Date()
        return ASImportableItem(
            id: Data(name.utf8),
            created: now,
            lastModified: now,
            title: name,
            subtitle: nil,
            favorite: false,
            scope: urls.isEmpty ? nil : ASImportableCredentialScope(urls: urls, androidApps: []),
            credentials: credentials,
            tags: []
        )
    }

    private static func text(_ value: String) -> ASImportableEditableField {
        ASImportableEditableField(id: nil, fieldType: .string, value: value, label: nil)
    }

    /// The entry's time-based code. A counter-based one has no place in
    /// the exchange format and stays behind.
    private static func totp(in content: Data, fallbackUser: String) -> ASImportableCredential.TOTP? {
        guard entryOtpKind(content: content) == .totp,
              let summary = entryTotpSummary(content: content),
              let text = String(data: content, encoding: .utf8),
              let line = text.split(whereSeparator: \.isNewline)
                  .map({ $0.trimmingCharacters(in: .whitespaces) })
                  .first(where: { $0.lowercased().hasPrefix("otpauth://totp/") }),
              let secretText = URLComponents(string: line)?.queryItems?
                  .first(where: { $0.name.lowercased() == "secret" })?.value,
              let secret = ExchangeText.base32Decode(secretText), !secret.isEmpty
        else { return nil }
        // The label is "issuer:account" or just the account.
        let account = summary.label.split(separator: ":", maxSplits: 1).last
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        let algorithm: ASImportableCredential.TOTP.Algorithm
        switch summary.algorithm {
        case .sha256: algorithm = .sha256
        case .sha512: algorithm = .sha512
        default: algorithm = .sha1
        }
        let user = account.isEmpty ? fallbackUser : account
        return ASImportableCredential.TOTP(
            secret: secret,
            period: UInt16(clamping: summary.period),
            digits: UInt16(clamping: summary.digits),
            userName: user.isEmpty ? nil : user,
            algorithm: algorithm,
            issuer: summary.issuer
        )
    }

    static func data(
        items: [ASImportableItem], options: ASCredentialExportManager.ExportOptions
    ) -> ASExportedCredentialData {
        let account = ASImportableAccount(
            id: Data("passpony".utf8),
            userName: "PassPony",
            email: "",
            fullName: nil,
            collections: [],
            items: items
        )
        return ASExportedCredentialData(
            accounts: [account],
            formatVersion: options.formatVersion,
            exporterRelyingPartyIdentifier: "passpony.app",
            exporterDisplayName: "PassPony",
            timestamp: Date()
        )
    }
}

/// 3.0: hand the store's logins to another password manager. Every entry
/// is decrypted here, in memory, and passed to the system, which shows
/// its own warning and the list of apps. Nothing is written to a file.
@available(iOS 26.0, *)
struct CredentialExportView: View {
    @EnvironmentObject var model: AppModel

    @AppStorage("passpony.export.passwords") private var wantPasswords = true
    @AppStorage("passpony.export.codes") private var wantCodes = true
    @AppStorage("passpony.export.notes") private var wantNotes = true
    @AppStorage("passpony.export.passkeys") private var wantPasskeys = true

    @State private var working = false
    @State private var done = 0
    @State private var message: String?

    private var kinds: ExchangeKinds {
        ExchangeKinds(passwords: wantPasswords, codes: wantCodes, notes: wantNotes, passkeys: wantPasskeys)
    }

    private var names: [String] {
        model.entries.filter { !$0.hidden }.map(\.name)
    }

    var body: some View {
        let names = self.names
        Form {
            Section {
                Toggle("Passwords", isOn: $wantPasswords)
                Toggle("One-time codes", isOn: $wantCodes)
                Toggle("Passkeys", isOn: $wantPasskeys)
                Toggle("Notes", isOn: $wantNotes)
            } header: {
                Text("What to export")
            } footer: {
                Text("Passwords go with their user name and address. Other fields and counter-based codes stay in PassPony: the exchange has no place for them. Nothing is removed from your store.")
            }
            .disabled(working)

            Section {
                Button {
                    export(names)
                } label: {
                    if working {
                        HStack {
                            ProgressView()
                            Text("Reading \(done) of \(names.count)")
                        }
                    } else {
                        Text("Export \(names.count) entries…")
                    }
                }
                .disabled(working || names.isEmpty || kinds == ExchangeKinds(passwords: false, codes: false, notes: wantNotes, passkeys: false))
            } footer: {
                Text("iOS asks which app receives them. That app then holds a copy of every password, code and passkey you export.")
            }

            if let message {
                Section { Text(message).font(.footnote) }
            }
        }
        .navigationTitle("Export to another app")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func export(_ names: [String]) {
        let kinds = self.kinds
        working = true
        done = 0
        message = nil
        Task { @MainActor in
            defer { working = false }
            var items: [ASImportableItem] = []
            var unread = 0
            for (index, name) in names.enumerated() {
                if let content = try? model.readEntry(name) {
                    if let item = CredentialExchangeExport.item(name: name, content: content, kinds: kinds) {
                        items.append(item)
                    }
                } else {
                    unread += 1
                }
                done = index + 1
                // Let the count on screen move.
                if index % 5 == 4 { await Task.yield() }
            }
            guard !items.isEmpty else {
                message = unread > 0
                    ? L("\(unread) entries could not be read, and nothing else was there to export.")
                    : L("Nothing in the store matches what you chose to export.")
                return
            }
            guard let window = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .flatMap(\.windows)
                .first(where: \.isKeyWindow)
            else {
                message = L("PassPony could not find its window to show the export from.")
                return
            }
            do {
                let manager = ASCredentialExportManager(presentationAnchor: window)
                let options = try await manager.requestExport()
                try await manager.exportCredentials(
                    CredentialExchangeExport.data(items: items, options: options)
                )
                var lines = [L("Handed over \(items.count) entries.")]
                if unread > 0 { lines.append(L("\(unread) could not be read and were left out.")) }
                message = lines.joined(separator: " ")
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
