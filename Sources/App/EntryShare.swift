import CoreImage.CIFilterBuiltins
import Foundation
import UIKit

// 3.0: sharing one entry with another person (PassPonyiOS #6).
//
// The receiver shows a public key made for this one share. The sender
// encrypts the entry to it and hands over a `.passpony-entry` file, which
// is an ordinary age file: `age -d` with the receive key reads it. Inside
// is a one-line header naming the entry, then the entry's own bytes
// (the core's `share_pack`).
//
// The receive key is a software post-quantum age key. It lives in this
// app's own storage, never in the store or the app group, and is deleted
// after one import or fifteen minutes, whichever comes first. With the
// key gone the file cannot be opened by anyone, which is the only expiry
// there is: nothing in the file says when it stops working.

/// The key a receiver shows, and the secret half that opens what is sent
/// to it.
struct ReceiveKey: Codable, Equatable {
    var identity: String
    var recipient: String
    var created: Date

    var expires: Date { created.addingTimeInterval(ShareKeys.lifetime) }
}

enum ShareKeys {
    /// How long a receive key lives when nothing is imported with it.
    static let lifetime: TimeInterval = 15 * 60

    private static var file: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("receive-key.json")
    }

    /// The key still in force, if any. An expired one is deleted here, so
    /// nothing can use it a moment later.
    static func current(now: Date = Date()) -> ReceiveKey? {
        guard let data = try? Data(contentsOf: file),
              let key = try? JSONDecoder().decode(ReceiveKey.self, from: data) else { return nil }
        if now >= key.expires {
            discard()
            return nil
        }
        return key
    }

    /// A fresh key, replacing any earlier one: a file made for the old
    /// key stops being openable.
    @discardableResult
    static func make() throws -> ReceiveKey {
        let generated = ageGeneratePqIdentity()
        let key = ReceiveKey(
            identity: generated.identityString,
            recipient: generated.recipientString,
            created: Date()
        )
        let url = file
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try JSONEncoder().encode(key).write(to: url, options: [.atomic, .completeFileProtection])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try? mutable.setResourceValues(values)
        return key
    }

    static func discard() {
        try? FileManager.default.removeItem(at: file)
    }
}

enum EntryShare {
    /// The file name ending the app is registered for.
    static let fileExtension = "passpony-entry"

    enum Failure: Error {
        /// The text is not a key an entry can be encrypted to.
        case badKey
        /// No receive key on this device: none was made, it was used, or
        /// its time ran out.
        case noKey
        /// The file is not for the key this device showed.
        case notForThisKey
        case notAShare
        case newerVersion
    }

    /// A pasted or scanned receive key, tidied: one age public key.
    static func recipient(from text: String) -> String? {
        // The QR code carries the key in capitals (see qrCode); a key is
        // the same key in either case, and lower case is how age writes it.
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = raw.hasPrefix("AGE1") && raw == raw.uppercased() ? raw.lowercased() : raw
        guard trimmed.hasPrefix("age1"), !trimmed.contains(where: \.isWhitespace), trimmed.count > 20 else {
            return nil
        }
        return trimmed
    }

    /// The share file for an entry, written to a temporary folder under
    /// the name the receiver's phone will offer to open with PassPony.
    static func makeFile(
        name: String, content: Data, recipient: String, includePasskeys: Bool
    ) throws -> URL {
        let payload = sharePack(name: name, content: content, includePasskeys: includePasskeys)
        let sealed: Data
        do {
            sealed = try AgeEngine.fromIdentitiesText(text: "")
                .encrypt(plaintext: payload, recipients: [recipient])
        } catch {
            throw Failure.badKey
        }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("share-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(shareFileName(name: name))
        try sealed.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    /// Open a share file with this device's receive key. The key is not
    /// deleted here: that happens when the entry has been saved.
    static func open(_ sealed: Data) throws -> SharedEntry {
        guard let key = ShareKeys.current() else { throw Failure.noKey }
        let payload: Data
        do {
            payload = try AgeEngine.fromIdentitiesText(text: key.identity).decrypt(ciphertext: sealed)
        } catch {
            throw Failure.notForThisKey
        }
        do {
            return try shareUnpack(payload: payload)
        } catch ShareError.NewerVersion {
            throw Failure.newerVersion
        } catch {
            throw Failure.notAShare
        }
    }

    static func message(for error: Error) -> String {
        switch error {
        case Failure.badKey:
            return L("That is not a key an entry can be shared to. Scan the code on the other phone's Receive an entry screen, or paste its key.")
        case Failure.noKey:
            return L("This phone has no receive key any more. It is deleted after one import or 15 minutes. Open Receive an entry, show the new code, and ask for the entry again.")
        case Failure.notForThisKey:
            return L("This file was not made for the key this phone is showing. Ask for it again with the code on screen now.")
        case Failure.newerVersion:
            return L("This entry was shared by a newer PassPony. Update PassPony to open it.")
        case Failure.notAShare:
            return L("This file does not hold a shared PassPony entry.")
        default:
            return error.ponyMessage
        }
    }

    /// A QR code of the key `text`, sharp at any size. A post-quantum key
    /// is nearly two thousand characters, so the code is kept as coarse
    /// as it can be: the key in capitals, which a QR code can pack a
    /// third tighter than mixed text, and the lowest error correction,
    /// since it is read off a screen and not off a creased label.
    static func qrCode(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.uppercased().utf8)
        filter.correctionLevel = "L"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}
