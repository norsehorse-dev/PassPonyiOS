// 3.0: move a classic passage store to post-quantum keys, or finish a move
// that did not reach every entry.
//
// Nothing is rewritten until this device has a post-quantum key and a keys
// backup made after that key existed, so the backup can open the store as
// it will be. The key and the backup are separate steps the person takes
// here; the move itself is one button.
//
// Once the store's recipients file is post-quantum the same screen only
// counts the entries still on classic keys and offers to save them again.
// Running that twice is harmless. Same flow as PassPony Android's
// MovePostQuantumScreen.

import SwiftUI

struct MovePostQuantumView: View {
    @EnvironmentObject var model: AppModel

    @State private var hasKey = false
    @State private var backedUp = false
    @State private var blockers: [String] = []
    @State private var classicLeft: Int?
    @State private var busy = false
    @State private var report: ReencryptReport?
    @State private var error: String?

    private var moved: Bool { model.storeKeys?.postQuantum == true }

    var body: some View {
        Form {
            if let report {
                result(report)
            } else if moved {
                finish
            } else {
                start
            }

            if busy {
                Section {
                    ProgressView()
                    Text("Saving entries again. Keep PassPony open.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if let error {
                Section { Text(verbatim: error).font(.footnote).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Post-quantum keys")
        .navigationBarTitleDisplayMode(.inline)
        // Leaving mid-run would not stop the rewrite, only hide its result.
        .navigationBarBackButtonHidden(busy)
        .onAppear { reload() }
    }

    @ViewBuilder private var start: some View {
        Section {
            Text("This saves every entry again with a post-quantum key, which also protects against future quantum computers. It can't be undone from the app.")
        }
        Section("Before you start") {
            Text("Every other device that opens this store needs PassPony 3.0 or later.")
            Text("Your other devices can't read the store afterwards. Each one has to sync, and then you approve its new key on this device.")
            Text("On a computer, passage needs age 1.3 or later.")
            Text("Older copies of your entries stay in the git history, protected only by the classic key.")
        }
        Section("On this device") {
            if !hasKey {
                Text("This device needs a post-quantum key first. Making one doesn't change the store.")
                Button("Create key") {
                    model.createPostQuantumKey()
                    reload()
                }
                .disabled(busy)
            } else if !backedUp {
                backupStep
            } else {
                Text("This device has a post-quantum key and your keys are backed up.")
            }
            if !blockers.isEmpty {
                Text("These folders have their own recipients file with classic keys. Change or remove those files first.")
                    .foregroundStyle(.red)
                ForEach(blockers, id: \.self) { folder in
                    Text(verbatim: folder).font(.caption.monospaced())
                }
            }
            Button("Move this store", role: .destructive) { move() }
                .disabled(busy || !hasKey || !backedUp || !blockers.isEmpty)
        }
    }

    @ViewBuilder private var finish: some View {
        Section {
            if let left = classicLeft {
                if left == 0 {
                    Text("Every entry uses post-quantum keys.")
                } else {
                    Text("Entries still on classic keys: \(left)")
                    Button("Finish moving") { move() }
                        .disabled(busy || !blockers.isEmpty)
                }
            } else {
                ProgressView()
            }
        } footer: {
            if let left = classicLeft, left > 0 {
                Text("This happens when the move was interrupted or another device saved an entry before it updated. Finishing saves every entry this device can read again.")
            }
        }
    }

    @ViewBuilder private func result(_ report: ReencryptReport) -> some View {
        Section("Moved") {
            Text("Entries now on post-quantum keys: \(report.rewritten.count)")
            if report.skipped > 0 {
                Text("Entries this device couldn't read, left as they are: \(Int(report.skipped))")
                    .foregroundStyle(.red)
            }
        }
        Section {
            Text("The old copies are still in the git history. Change your most important passwords so those copies stop mattering.")
            Text("Sync your other devices next. Each one asks to be approved here before it can read the store.")
        }
        if !backedUp {
            Section { backupStep }
        }
    }

    @ViewBuilder private var backupStep: some View {
        Text("Back up your keys now. The new key isn't in any backup you made before, and without it nothing can open the store once it has moved.")
        NavigationLink("Back up keys…") { BackupView() }
    }

    private func reload() {
        hasKey = model.hasPostQuantumKey
        backedUp = KeyBackupState.backedUp
        Task {
            blockers = await model.postQuantumBlockers()
            classicLeft = await model.classicEntryCount()
        }
    }

    private func move() {
        busy = true
        error = nil
        Task {
            do {
                report = try await model.moveToPostQuantum()
            } catch {
                self.error = error.ponyMessage
            }
            busy = false
            reload()
        }
    }
}
