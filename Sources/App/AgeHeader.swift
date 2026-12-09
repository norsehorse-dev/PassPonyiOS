// Reads the recipient stanza types from the header of a binary age file
// without decrypting it (3.0). Used to tell what kind of keys a store with
// no `.age-recipients` file was saved with: its entries say so in the
// clear. Same rules as PassPony Android's AgeHeader.

import Foundation

enum AgeHeader {
    private static let magic = "age-encryption.org/v1"
    private static let maxHeader = 64 * 1024
    // `mlkem768p256tagv2` is what age 1.4 writes for age1tagpq1 recipients;
    // `mlkem768p256tag` is the same recipient from age 1.3.
    private static let pqStanzas: Set<String> = ["mlkem768x25519", "mlkem768p256tag", "mlkem768p256tagv2"]

    /// The stanza types in file order; empty when this is not a binary age file.
    static func stanzaTypes(_ data: Data) -> [String] {
        guard let text = String(data: data.prefix(maxHeader), encoding: .isoLatin1),
              text.hasPrefix(magic) else { return [] }
        var types: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("---") { break }
            guard line.hasPrefix("-> ") else { continue }
            if let type = line.dropFirst(3).split(separator: " ").first {
                types.append(String(type))
            }
        }
        return types
    }

    /// True when any stanza is a post-quantum one.
    static func isPostQuantum(_ data: Data) -> Bool {
        stanzaTypes(data).contains { pqStanzas.contains($0) }
    }

    /// What the first readable `.age` entry under `root` was encrypted
    /// with: true for post-quantum, false for classic, nil when the store
    /// has no entry to look at.
    static func sniffStore(root: URL) -> Bool? {
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey]
        ) else { return nil }
        for case let url as URL in walker {
            if url.lastPathComponent == ".git" {
                walker.skipDescendants()
                continue
            }
            guard let head = head(of: url) else { continue }
            guard !stanzaTypes(head).isEmpty else { return nil }
            return isPostQuantum(head)
        }
        return nil
    }

    /// How many `.age` entries under `root` have no post-quantum stanza. In
    /// a post-quantum store these are entries a move to post-quantum keys
    /// has not reached: it was interrupted, this device could not read
    /// them, or another device saved them before it updated. A file that
    /// is not a binary age file is not counted.
    static func classicEntries(root: URL) -> Int {
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey]
        ) else { return 0 }
        var count = 0
        for case let url as URL in walker {
            if url.lastPathComponent == ".git" {
                walker.skipDescendants()
                continue
            }
            guard let head = head(of: url) else { continue }
            if !stanzaTypes(head).isEmpty, !isPostQuantum(head) { count += 1 }
        }
        return count
    }

    /// The start of a regular `.age` file; nil for anything else.
    private static func head(of url: URL) -> Data? {
        guard url.pathExtension == "age",
              (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: maxHeader)) ?? Data()
    }
}
