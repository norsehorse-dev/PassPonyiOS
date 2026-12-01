import SwiftUI

/// 3.0: the receiving side of sharing an entry. Shows a key made for this
/// one share as a QR code and as text, and how long it has left. The
/// sender scans it; the file they send back opens in PassPony.
struct ReceiveEntryView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var key: ReceiveKey?
    @State private var now = Date()
    @State private var error: String?

    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationStack {
            Form {
                if let key {
                    Section {
                        if let image = EntryShare.qrCode(key.recipient) {
                            Image(uiImage: image)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                // As large as the screen allows: every
                                // bit of size helps the other camera.
                                .frame(maxWidth: .infinity)
                                .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                                .accessibilityLabel("QR code of the receive key")
                        }
                        Text(remaining(key))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    } footer: {
                        Text("Have the other person open the entry in PassPony, choose Share, and scan this code. They send you a file; open it with PassPony. The key works for one entry and is deleted after 15 minutes.")
                    }
                    Section {
                        Text(verbatim: key.recipient)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                        Button {
                            UIPasteboard.general.string = key.recipient
                        } label: {
                            Label("Copy key", systemImage: "doc.on.doc")
                        }
                    } header: {
                        Text("Or send them the key")
                    } footer: {
                        Text("The key is public. Anyone who has it can send you an entry; only this phone can open it.")
                    }
                    Section {
                        Button("Make a new key") { makeKey() }
                    } footer: {
                        Text("A new key makes the old one useless, along with any file made for it.")
                    }
                }
                if let error {
                    Section { Text(error).font(.footnote).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Receive an entry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onAppear {
            key = ShareKeys.current()
            if key == nil { makeKey() }
        }
        .onReceive(clock) { tick in
            now = tick
            // The key deletes itself when its time is up; show a fresh one
            // so the screen never offers a code that no longer works.
            if let key, tick >= key.expires { makeKey() }
        }
    }

    private func makeKey() {
        do {
            key = try ShareKeys.make()
            error = nil
        } catch {
            key = nil
            self.error = error.ponyMessage
        }
    }

    private func remaining(_ key: ReceiveKey) -> String {
        let seconds = max(0, Int(key.expires.timeIntervalSince(now)))
        return L("Expires in \(seconds / 60):\(String(format: "%02d", seconds % 60))")
    }
}
