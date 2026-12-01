import AVFoundation
import SwiftUI

/// 3.0: the sending side of sharing an entry. Takes the receiver's key,
/// by scanning their code or pasting it, and makes a file only that key
/// can open. Passkeys stay behind unless asked for.
struct ShareEntryView: View {
    @Environment(\.dismiss) private var dismiss
    let name: String
    let content: Data

    @State private var keyText = ""
    @State private var includePasskeys = false
    @State private var showScanner = false
    @State private var cameraDenied = false
    @State private var file: URL?
    @State private var error: String?

    private var passkeyCount: Int { entryPasskeys(content: content).count }
    private var recipient: String? { EntryShare.recipient(from: keyText) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        startScan()
                    } label: {
                        Label("Scan their code", systemImage: "qrcode.viewfinder")
                    }
                    if cameraDenied {
                        Text("Camera access was denied. Paste the key instead.")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    TextField("or paste their key", text: $keyText, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.footnote, design: .monospaced))
                        .lineLimit(1...4)
                    if recipient != nil {
                        Label("Key ready", systemImage: "checkmark.circle.fill")
                            .font(.footnote)
                    }
                } header: {
                    Text("Who it is for")
                } footer: {
                    Text("On the other phone: PassPony, the menu on the entry list, Receive an entry. Scan the code it shows.")
                }

                if passkeyCount > 0 {
                    Section {
                        Toggle("Include passkeys", isOn: $includePasskeys)
                    } footer: {
                        if includePasskeys {
                            Text("The passkey goes with the entry. Both of you will then hold the same passkey and can both sign in as this account.")
                        } else {
                            Text("The entry's passkeys stay with you. The other person gets the rest.")
                        }
                    }
                }

                Section {
                    if let file {
                        ShareLink(item: file) {
                            Label("Send the file…", systemImage: "square.and.arrow.up")
                        }
                    } else {
                        Button("Make the file") { makeFile() }
                            .disabled(recipient == nil)
                    }
                } footer: {
                    Text("The file holds this entry, encrypted to their key. Only their phone can open it, once, within 15 minutes of the code being shown.")
                }

                if let error {
                    Section { Text(error).font(.footnote).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Share \(name.components(separatedBy: "/").last ?? name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onChange(of: keyText) { _, _ in file = nil }
            .onChange(of: includePasskeys) { _, _ in file = nil }
            .fullScreenCover(isPresented: $showScanner) {
                QRScannerScreen(
                    onDecoded: { text in
                        guard let key = EntryShare.recipient(from: text) else {
                            return ScanFeedback(message: L("That code is not a PassPony receive key."))
                        }
                        keyText = key
                        showScanner = false
                        return nil
                    },
                    onClose: { showScanner = false },
                    helpText: L("Point the camera at the code on the other phone's Receive an entry screen.")
                )
            }
        }
    }

    private func makeFile() {
        guard let recipient else { return }
        do {
            file = try EntryShare.makeFile(
                name: name, content: content, recipient: recipient, includePasskeys: includePasskeys
            )
            error = nil
        } catch {
            file = nil
            self.error = EntryShare.message(for: error)
        }
    }

    private func startScan() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            showScanner = true
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    if granted { showScanner = true } else { cameraDenied = true }
                }
            }
        default:
            cameraDenied = true
        }
    }
}
