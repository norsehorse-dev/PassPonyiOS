import Foundation

/// 3.0 (#10): what someone typed as an entry's name, made into a name.
enum EntryName {
    /// A pasted address such as `https://example.com` used to become a
    /// folder called `https:` holding an entry called `example.com`,
    /// because every slash starts a folder. The scheme is dropped, and so
    /// are empty parts, so `a//b/` is `a/b`.
    static func clean(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let scheme = text.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) {
            text.removeSubrange(scheme)
        }
        return text.split(separator: "/", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "/")
    }

    /// True while the name still ends in a folder, with no entry named.
    static func endsInFolder(_ raw: String) -> Bool {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("/")
    }
}

/// 3.0 (#10): the one edit the core has no call for.
enum EntryText {
    /// Give the first field called `from` the name `to`, where it stands.
    /// Only the bytes of the name change: the value, the spacing after
    /// the colon and every other line stay as they were. The rules for
    /// what counts as a field are the core's: not line 1, not an
    /// `otpauth://` line, the name is what precedes the first colon.
    static func renameField(content: Data, from: String, to: String) -> Data {
        var lines = content.split(separator: 0x0A, omittingEmptySubsequences: false).map { Data($0) }
        for index in lines.indices.dropFirst() {
            guard let text = String(data: lines[index], encoding: .utf8),
                  !text.hasPrefix("otpauth://"),
                  let colon = text.firstIndex(of: ":") else { continue }
            let name = text[..<colon]
            var trimmed = Substring(name)
            while trimmed.last == " " || trimmed.last == "\t" { trimmed.removeLast() }
            guard trimmed == from else { continue }
            let padding = name[trimmed.endIndex...]
            lines[index] = Data((to + padding + text[colon...]).utf8)
            break
        }
        var out = Data()
        for (index, line) in lines.enumerated() {
            if index > 0 { out.append(0x0A) }
            out.append(line)
        }
        return out
    }
}
