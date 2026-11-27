import SwiftUI

/// 3.0: the new-device-key question for a folder store. A store in
/// PassPony's storage is asked on the Sync screen, after a sync; a folder
/// store has no sync step, so it is asked on the list whenever the folder
/// turns out to list a key this device has not been asked about. Same
/// wording and the same three answers as Sync.
struct FolderDeviceKeyPrompt: ViewModifier {
    @EnvironmentObject var model: AppModel
    /// False while another screen that asks the same question is up.
    let active: Bool

    @State private var busy = false
    @State private var result: String?

    func body(content: Content) -> some View {
        content
            .alert(
                model.pendingDeviceKeys.first.map(model.isOutdatedDeviceKey) == true
                    ? L("A device needs an update")
                    : L("New device key"),
                isPresented: Binding(
                    get: { active && !busy && result == nil && model.pendingDeviceKeys.first != nil },
                    set: { if !$0 && !busy { model.deferDeviceKeys() } }
                ),
                presenting: model.pendingDeviceKeys.first
            ) { key in
                if !model.isOutdatedDeviceKey(key) {
                    Button("Re-encrypt") {
                        run {
                            let report = try await model.approveDeviceKey(key)
                            var text = L("Entries re-encrypted for the new key: \(report.rewritten.count).")
                            if report.skipped > 0 {
                                text += " " + L("Entries this device can't read, left for the device that saved them: \(Int(report.skipped)).")
                            }
                            return text
                        }
                    }
                }
                Button("Remove key", role: .destructive) {
                    run {
                        try await model.removeDeviceKey(key)
                        return L("Key removed. Nothing saved from now on will be encrypted to it.")
                    }
                }
                Button("Later", role: .cancel) { model.deferDeviceKeys() }
            } message: { key in
                let outdated = model.isOutdatedDeviceKey(key)
                let shown = KeyDisplay.isLong(key)
                    ? KeyDisplay.short(key) + "\n" + L("Fingerprint: \(KeyDisplay.fingerprint(key))")
                    : key
                Text(verbatim: [
                    outdated
                        ? L("This key was added by a device running a PassPony older than 3.0:")
                        : L("Another device added this key to your store, so it can read what you save from now on:"),
                    shown,
                    outdated
                        ? L("This store uses post-quantum keys, which older versions can't use, and nothing can be saved here while this key is listed. Remove it, then update PassPony on that device and sync it again.")
                        : L("Check it against the key in PassPony's Settings on your other device. If it's yours, re-encrypt so that device can read your existing entries too. If you don't recognize it, remove it."),
                ].joined(separator: "\n\n"))
            }
            .alert(
                Text(verbatim: result ?? ""),
                isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } })
            ) {
                Button("OK", role: .cancel) {}
            }
    }

    @MainActor
    private func run(_ work: @escaping @MainActor () async throws -> String) {
        busy = true
        Task { @MainActor in
            let text: String
            do {
                text = try await work()
            } catch {
                text = error.ponyMessage
            }
            busy = false
            result = text
        }
    }
}
