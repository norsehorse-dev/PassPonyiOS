import AuthenticationServices
import Foundation
import SwiftUI

/// Which parts of a login an import brings in. The user's choice, and
/// remembered between imports.
struct ExchangeKinds: Equatable {
    var passwords = true
    var codes = true
    var notes = true
}

/// What to do with a login whose entry name is already taken.
enum ImportConflict: String, CaseIterable, Identifiable {
    case skip, replace, merge
    var id: String { rawValue }
}

/// One login out of another password manager's export, reduced to what a
/// pass entry holds: the password, the user name, the first address, a
/// time-based one-time code and notes.
struct ExchangeLogin: Identifiable {
    let id = UUID()
    var title: String
    var username: String
    var password: String
    var url: String
    var otpauth: String?
    var notes: String

    /// The bytes of a new entry holding the chosen kinds, laid out the way
    /// the add screen writes them. With no password and a code, the code's
    /// line comes first, which is the entry `pass otp insert` makes. Nil
    /// when the choice leaves neither a password nor a code: an entry
    /// needs one of the two.
    func content(_ kinds: ExchangeKinds) -> Data? {
        let password = kinds.passwords ? self.password : ""
        let code = kinds.codes ? otpauth : nil
        if password.isEmpty && code == nil { return nil }
        let otpOnly = password.isEmpty
        var text = (otpOnly ? code ?? "" : password) + "\n"
        if kinds.passwords {
            if !username.isEmpty { text += "username: \(username)\n" }
            if !url.isEmpty { text += "url: \(url)\n" }
        }
        if !otpOnly, let code { text += code + "\n" }
        var data = Data(text.utf8)
        if kinds.notes, !notes.isEmpty { data = entrySetNotes(content: data, notes: notes) }
        return data
    }

    /// An existing entry with the chosen kinds brought up to date from
    /// this login. Everything else in the entry stays: other fields,
    /// passkeys, and any part this login has nothing for.
    func merged(into old: Data, kinds: ExchangeKinds) -> Data {
        var content = old
        if kinds.passwords {
            // An entry that is only a code has that code as its first
            // line, which is no password to set.
            if !password.isEmpty, !entryIsOtpOnly(content: content) {
                content = entrySetPassword(content: content, password: Data(password.utf8))
            }
            let keys = entryFields(content: content).map(\.key)
            if !username.isEmpty {
                // Keep whichever name the entry already uses for it.
                let names = ["username", "login", "user"]
                let key = keys.first { names.contains($0.lowercased()) } ?? "username"
                content = entrySetField(content: content, key: key, value: username)
            }
            if !url.isEmpty {
                let key = keys.first { $0.lowercased() == "url" } ?? "url"
                content = entrySetField(content: content, key: key, value: url)
            }
        }
        if kinds.codes, let otpauth {
            content = entrySetOtpauth(content: content, uri: otpauth)
        }
        if kinds.notes, !notes.isEmpty {
            content = entrySetNotes(content: content, notes: notes)
        }
        return content
    }
}

/// Everything one export handed over.
struct ExchangeBatch: Identifiable {
    let id = UUID()
    /// The exporting app's own name for itself.
    var source: String
    var logins: [ExchangeLogin]
    /// Items with neither a password nor a one-time code.
    var leftOut: Int
}

enum ExchangeText {
    /// A value goes on one line of the entry. Anything after a line break
    /// is dropped, so a stray line can never read back as another field.
    static func oneLine(_ value: String?) -> String {
        let first = (value ?? "").split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return first.trimmingCharacters(in: .whitespaces)
    }

    /// RFC 4648 base32 without padding, the form an otpauth link carries.
    static func base32(_ data: Data) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var out = ""
        var buffer: UInt32 = 0
        var bits: UInt32 = 0
        for byte in data {
            buffer = (buffer << 8) | UInt32(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                out.append(alphabet[Int((buffer >> bits) & 31)])
            }
            buffer &= (1 << bits) - 1
        }
        if bits > 0 { out.append(alphabet[Int((buffer << (5 - bits)) & 31)]) }
        return out
    }

    /// The otpauth link pass-otp reads. Period, digits and algorithm are
    /// written only when they differ from the usual 30, 6 and SHA1.
    static func otpauth(
        secret: Data, issuer: String?, account: String, period: Int, digits: Int, algorithm: String
    ) -> String? {
        guard !secret.isEmpty else { return nil }
        let issuer = oneLine(issuer)
        let account = oneLine(account)
        let label = issuer.isEmpty ? account : (account.isEmpty ? issuer : "\(issuer):\(account)")
        var parts = URLComponents()
        parts.scheme = "otpauth"
        parts.host = "totp"
        parts.path = "/" + label
        var query = [URLQueryItem(name: "secret", value: base32(secret))]
        if !issuer.isEmpty { query.append(URLQueryItem(name: "issuer", value: issuer)) }
        if algorithm != "SHA1" { query.append(URLQueryItem(name: "algorithm", value: algorithm)) }
        if digits != 6 { query.append(URLQueryItem(name: "digits", value: String(digits))) }
        if period != 30 { query.append(URLQueryItem(name: "period", value: String(period))) }
        parts.queryItems = query
        return parts.string
    }

    /// The name an entry gets unless the user types another: the site,
    /// falling back to the item's title.
    static func suggestedName(title: String, url: String) -> String {
        let host = URL(string: url)?.host ?? ""
        let base = host.isEmpty ? oneLine(title) : host
        let cleaned = base.replacingOccurrences(of: "\\", with: "-")
        return cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "/ ."))
    }
}

@available(iOS 26.0, *)
enum CredentialExchangeImport {
    /// Reduce an export to logins. An item's first password, first
    /// one-time code and its notes are taken; an item with neither a
    /// password nor a code is counted as left out.
    static func batch(from data: ASExportedCredentialData) -> ExchangeBatch {
        var logins: [ExchangeLogin] = []
        var leftOut = 0
        for account in data.accounts {
            for item in account.items {
                var username = ""
                var password = ""
                var hasPassword = false
                var otpauth: String?
                var notes: [String] = []
                for credential in item.credentials {
                    switch credential {
                    case .basicAuthentication(let basic):
                        guard !hasPassword else { continue }
                        hasPassword = true
                        username = ExchangeText.oneLine(basic.userName?.value)
                        password = ExchangeText.oneLine(basic.password?.value)
                    case .totp(let totp):
                        guard otpauth == nil else { continue }
                        let algorithm: String
                        switch totp.algorithm {
                        case .sha256: algorithm = "SHA256"
                        case .sha512: algorithm = "SHA512"
                        default: algorithm = "SHA1"
                        }
                        otpauth = ExchangeText.otpauth(
                            secret: totp.secret,
                            issuer: totp.issuer ?? item.title,
                            account: totp.userName ?? username,
                            period: Int(totp.period),
                            digits: Int(totp.digits),
                            algorithm: algorithm
                        )
                    case .note(let note):
                        let text = note.content.value
                            .replacingOccurrences(of: "\r\n", with: "\n")
                            .replacingOccurrences(of: "\r", with: "\n")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if !text.isEmpty { notes.append(text) }
                    default:
                        continue
                    }
                }
                if password.isEmpty && otpauth == nil {
                    leftOut += 1
                    continue
                }
                logins.append(ExchangeLogin(
                    title: ExchangeText.oneLine(item.title),
                    username: username,
                    password: password,
                    url: item.scope?.urls.first?.absoluteString ?? "",
                    otpauth: otpauth,
                    notes: notes.joined(separator: "\n")
                ))
            }
        }
        return ExchangeBatch(source: data.exporterDisplayName, logins: logins, leftOut: leftOut)
    }
}

/// Receives the launch another password manager's export causes and hands
/// over what it carried. Does nothing before iOS 26, which has no
/// credential exchange.
struct CredentialExchangeReceiver: ViewModifier {
    var onBatch: (ExchangeBatch) -> Void
    var onError: (String) -> Void

    /// Apple's page uses constants for these two that the SDK does not
    /// have, so they are spelled out: the activity's type and the key its
    /// token is under.
    private static let activityType = "ASCredentialExchangeActivity"
    private static let tokenKey = "ASCredentialImportToken"

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.onContinueUserActivity(Self.activityType) { activity in
                guard let token = activity.userInfo?[Self.tokenKey] as? UUID else {
                    onError(L("The export arrived without its token, so there is nothing to import."))
                    return
                }
                Task { @MainActor in
                    do {
                        let data = try await ASCredentialImportManager().importCredentials(token: token)
                        onBatch(CredentialExchangeImport.batch(from: data))
                    } catch {
                        onError(error.localizedDescription)
                    }
                }
            }
        } else {
            content
        }
    }
}
