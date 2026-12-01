import SwiftUI

/// Settings, "Passkeys on this device" (3.0): the device-bound passkeys,
/// each with its site, account and date, and a way to delete it. There is
/// nothing to show or copy: the keys are in the Secure Enclave.
struct DevicePasskeysView: View {
    @State private var records: [DevicePasskeys.Record] = []
    @State private var deleting: DevicePasskeys.Record?
    @State private var allowsNew = DevicePasskeys.allowsNew

    var body: some View {
        List {
            // Off until the owner turns it on, and only about new ones.
            if DevicePasskeys.isAvailable {
                Section {
                    Toggle("Allow new passkeys on this device only", isOn: $allowsNew)
                        .onChange(of: allowsNew) { _, on in DevicePasskeys.allowsNew = on }
                } footer: {
                    Text("When this is on, saving a passkey asks where to keep it. One kept on this device only is made in the Secure Enclave and can't be copied, synced, backed up or exported. If this device is lost or erased it is gone, so keep another way into the account. iOS requires every passkey to be marked as backed up, so a site may treat this one as an ordinary synced passkey. Turning this off does not remove the ones below.")
                }
            }
            Section {
                ForEach(records) { record in
                    HStack {
                        Image(systemName: "iphone")
                            .foregroundStyle(.secondary)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.rpId)
                            if !record.userName.isEmpty {
                                Text(record.userName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Text(record.created, style: .date)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            deleting = record
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Delete passkey")
                    }
                }
            } header: {
                if !records.isEmpty { Text("On this device") }
            } footer: {
                if records.isEmpty {
                    Text("A passkey saved with “On this device only” shows up here.")
                } else {
                    Text("These passkeys are kept in this device's Secure Enclave. They aren't in your store, so they don't sync or back up.")
                }
            }
        }
        #if DEBUG
        // Debug builds only: how far the last attempts got.
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    DevicePasskeysTrailView()
                } label: {
                    Text(verbatim: "Trail")
                }
            }
        }
        #endif
        .navigationTitle("Passkeys on this device")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { records = DevicePasskeys.all() }
        .confirmationDialog(
            "Delete this passkey?",
            isPresented: Binding(
                get: { deleting != nil },
                set: { if !$0 { deleting = nil } }
            ),
            titleVisibility: .visible,
            presenting: deleting
        ) { record in
            Button("Delete", role: .destructive) {
                DevicePasskeys.delete(record)
                records = DevicePasskeys.all()
            }
            Button("Cancel", role: .cancel) {}
        } message: { record in
            Text("It can't be restored, and no other device has it. Make sure you have another way into \(record.rpId).")
        }
    }
}

#if DEBUG
/// Debug builds only: the whole trail on its own screen, with Copy so it
/// can be pasted as text, and Clear to start a fresh run.
struct DevicePasskeysTrailView: View {
    @State private var text = DevicePasskeys.traceText

    var body: some View {
        ScrollView {
            Text(verbatim: text.isEmpty ? "Nothing yet." : text)
                .font(.caption2.monospaced())
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .textSelection(.enabled)
        }
        .defaultScrollAnchor(.bottom)
        .navigationTitle(Text(verbatim: "Trail"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    UIPasteboard.general.string = text
                } label: {
                    Text(verbatim: "Copy")
                }
                Button(role: .destructive) {
                    DevicePasskeys.clearTrace()
                    text = ""
                } label: {
                    Text(verbatim: "Clear")
                }
            }
        }
        .onAppear { text = DevicePasskeys.traceText }
    }
}
#endif
