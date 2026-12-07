// Websites (3.0): which sites each entry is for, from its `url:` lines, so
// AutoFill can suggest an entry on every one of them. Before this, a
// suggestion came from the entry's name alone.
//
// Kept in the app group container beside the passkey index, one file per
// store format, one line per site: `host<TAB>entryName`. Hosts only: no
// path, no query, no user name. It is never written to the store and
// never syncs. It is the one place a site name from inside an entry sits
// outside the encrypted file, which the passkey index already does for
// passkeys, and it is protected by the device like that index is.
//
// PasskeyIndex keeps it current: every place that tells the passkey index
// about an entry has the entry's content in hand, so the same call feeds
// this one.

import Foundation

enum SiteIndex {
    private static let lock = NSLock()

    private static func url(_ format: StoreFormat) -> URL {
        StorePaths.container.appendingPathComponent(
            format == .passage ? "sites-passage.idx" : "sites-pass.idx"
        )
    }

    /// The host of a `url:` value. People write `example.com` as often as
    /// a full address, so a value with no scheme is read as https.
    static func host(of value: String) -> String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let full = text.contains("://") ? text : "https://" + text
        guard let host = URL(string: full)?.host?.lowercased(), host.contains(".") else { return nil }
        return host
    }

    /// The sites an entry's content names, in line order, no repeats.
    static func hosts(in content: Data) -> [String] {
        var seen = Set<String>()
        return entryFields(content: content)
            .filter { $0.key.lowercased() == "url" }
            .compactMap { host(of: $0.value) }
            .filter { seen.insert($0).inserted }
    }

    /// False when the file is there but can't be read (a locked device).
    /// See `PasskeyIndex.isReadable`.
    static func isReadable(_ format: StoreFormat) -> Bool {
        !FileManager.default.fileExists(atPath: url(format).path)
            || (try? Data(contentsOf: url(format))) != nil
    }

    /// Every entry's sites, by entry name.
    static func all(_ format: StoreFormat) -> [String: [String]] {
        lock.lock()
        defer { lock.unlock() }
        var out: [String: [String]] = [:]
        for pair in read(format) { out[pair.entryName, default: []].append(pair.host) }
        return out
    }

    /// Replace the lines for `entryName` with what its content names now;
    /// nil content removes them.
    static func updateEntry(_ entryName: String, content: Data?, format: StoreFormat) {
        lock.lock()
        defer { lock.unlock() }
        var pairs = read(format).filter { $0.entryName != entryName }
        if let content { pairs += hosts(in: content).map { (host: $0, entryName: entryName) } }
        write(pairs, format: format)
    }

    static func renameEntry(from: String, to: String, format: StoreFormat) {
        lock.lock()
        defer { lock.unlock() }
        write(read(format).map { (host: $0.host, entryName: $0.entryName == from ? to : $0.entryName) }, format: format)
    }

    /// Replace the whole index, from a pass over the store.
    static func replace(_ sites: [(host: String, entryName: String)], format: StoreFormat) {
        lock.lock()
        defer { lock.unlock() }
        write(sites, format: format)
    }

    private static func read(_ format: StoreFormat) -> [(host: String, entryName: String)] {
        guard let text = try? String(contentsOf: url(format), encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            return parts.count == 2 ? (host: parts[0], entryName: parts[1]) : nil
        }
    }

    private static func write(_ pairs: [(host: String, entryName: String)], format: StoreFormat) {
        let clean = { (s: String) in
            s.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
        }
        var seen = Set<String>()
        let text = pairs
            .map { "\(clean($0.host))\t\(clean($0.entryName))\n" }
            .filter { seen.insert($0).inserted }
            .joined()
        try? Data(text.utf8).write(to: url(format), options: [.atomic, .completeFileProtection])
        // A replaced file starts out in device backups again.
        StorePaths.applyBackupChoice(to: url(format))
    }
}
