import Foundation

/// 3.0: what a folder the person picked holds, decided from the files
/// alone. `.gpg-id` or any `.gpg` file means a pass store;
/// `.age-recipients` or any `.age` file means a passage store. Nothing is
/// decrypted and nothing is written. Same rules as Android's FolderProbe.
enum FolderProbe {
    enum Kind {
        /// Nothing but dot files (a sync tool's own markers, say).
        case empty
        case pass
        case passage
        /// Signs of both formats. The person says which to open.
        case both
        /// Files, but no store of either format. The person says what to make of it.
        case unknown
    }

    static func inspect(_ root: URL) throws -> Kind {
        let top = try FileManager.default.contentsOfDirectory(atPath: root.path)
        let files = try StoreMove.relativeFiles(under: root)
        let pass = top.contains(".gpg-id") || files.contains { $0.hasSuffix(".gpg") }
        let passage = top.contains(".age-recipients") || files.contains { $0.hasSuffix(".age") }
        if pass && passage { return .both }
        if pass { return .pass }
        if passage { return .passage }
        return top.allSatisfy { $0.hasPrefix(".") } ? .empty : .unknown
    }
}

/// 3.0: copy a whole store from one place to another, for moving a store
/// into a folder or back into app storage. Everything except `.git` goes
/// across: entries, every recipients file, anything else a person keeps
/// in the store. git history never does; a folder store has no git.
///
/// All or nothing. A name already taken at the destination stops the copy
/// before a single file is written. After copying, every file is read back
/// and compared byte for byte, and if anything fails the files this run
/// wrote are removed again. The source is never touched here; deleting it
/// is the caller's decision, made only on `.done`.
enum StoreMove {
    enum Outcome {
        case done(files: Int)
        /// These names already exist at the destination. Nothing was written.
        case clash([String])
        /// Something failed. What this run wrote has been removed again.
        case failed(String)
    }

    static func copy(from source: URL, to destination: URL) -> Outcome {
        let fm = FileManager.default
        let files: [String]
        do {
            files = try relativeFiles(under: source)
        } catch {
            return .failed(error.localizedDescription)
        }
        let clashes = files.filter { fm.fileExists(atPath: destination.appendingPathComponent($0).path) }
        if !clashes.isEmpty { return .clash(clashes) }

        var written: [URL] = []
        do {
            for path in files {
                let target = destination.appendingPathComponent(path)
                try fm.createDirectory(
                    at: target.deletingLastPathComponent(), withIntermediateDirectories: true
                )
                try Data(contentsOf: source.appendingPathComponent(path)).write(to: target)
                written.append(target)
            }
            for path in files {
                let original = try Data(contentsOf: source.appendingPathComponent(path))
                let copied = try Data(contentsOf: destination.appendingPathComponent(path))
                if original != copied {
                    throw CocoaError(.fileReadCorruptFile)
                }
            }
            return .done(files: files.count)
        } catch {
            for url in written { try? fm.removeItem(at: url) }
            return .failed(error.localizedDescription)
        }
    }

    /// Every file under `root` as a path relative to it, `.git` left out.
    static func relativeFiles(under root: URL) throws -> [String] {
        let fm = FileManager.default
        // Throws when the folder cannot be listed at all.
        _ = try fm.contentsOfDirectory(atPath: root.path)
        guard let walker = fm.enumerator(atPath: root.path) else {
            throw CocoaError(.fileReadNoPermission)
        }
        var files: [String] = []
        for case let path as String in walker {
            if path.split(separator: "/").contains(".git") { continue }
            var isDirectory: ObjCBool = false
            let full = root.appendingPathComponent(path).path
            if fm.fileExists(atPath: full, isDirectory: &isDirectory), !isDirectory.boolValue {
                files.append(path)
            }
        }
        return files.sorted()
    }
}
