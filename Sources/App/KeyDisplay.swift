// How an age public key is shown (3.0). A classic key is 62 characters and
// is shown whole. A post-quantum key is 1959, so it gets a short form for
// lists and a fingerprint for the one place a person has to compare two
// keys by eye.
//
// The fingerprint is the first 16 bytes of SHA-256 over the key exactly as
// written in `.age-recipients` (trimmed, lower case), as eight groups of
// four hex digits. PassPony Android prints the same digits for the same
// key, and so does `shasum -a 256` on a desktop. The tail of the key is not
// used for comparing: its last six characters are a checksum and the few
// before them could be matched by someone generating keys on purpose.

import CryptoKit
import Foundation

enum KeyDisplay {
    private static let longKey = 100

    /// True when the key is too long to show or compare whole.
    static func isLong(_ key: String) -> Bool {
        key.trimmingCharacters(in: .whitespacesAndNewlines).count > longKey
    }

    /// The key for a list row: whole when short, else prefix and tail.
    static func short(_ key: String) -> String {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isLong(k) else { return k }
        let lower = k.lowercased()
        let prefixLength: Int
        if lower.hasPrefix("age1tagpq1") {
            prefixLength = 10
        } else if lower.hasPrefix("age1pq1") {
            prefixLength = 7
        } else {
            prefixLength = 8
        }
        return String(k.prefix(prefixLength)) + "\u{2026}" + String(k.suffix(8))
    }

    /// Eight groups of four hex digits; see the comment at the top.
    static func fingerprint(_ key: String) -> String {
        let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hex = SHA256.hash(data: Data(normalized.utf8))
            .prefix(16)
            .map { String(format: "%02x", $0) }
            .joined()
        var groups: [String] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let end = hex.index(index, offsetBy: 4, limitedBy: hex.endIndex) ?? hex.endIndex
            groups.append(String(hex[index..<end]))
            index = end
        }
        return groups.joined(separator: " ")
    }
}
