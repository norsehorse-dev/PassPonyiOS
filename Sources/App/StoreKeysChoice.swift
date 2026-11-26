// 3.0: what kind of age keys the passage store uses. While the store is
// empty and lists no other device it is a choice, post-quantum first; after
// that it is a fact about the store and only shown. Used by Settings and by
// the onboarding format slide. Draws nothing for a pass store.

import SwiftUI

struct StoreKeysChoice: View {
    @EnvironmentObject var model: AppModel
    /// Settings offers the move to post-quantum keys; onboarding does not.
    var showMove = false
    @State private var classicLeft = 0

    var body: some View {
        if let keys = model.storeKeys {
            if keys.canChoose {
                Picker("Store keys", selection: Binding(
                    get: { keys.postQuantum },
                    set: { model.chooseStoreKeys(postQuantum: $0) }
                )) {
                    Text("Post-quantum").tag(true)
                    Text("Classic").tag(false)
                }
                .pickerStyle(.menu)
                Text("Post-quantum keys also protect against future quantum computers. Every device and tool that opens this store needs PassPony 3.0 or age 1.3 or later. Pick classic if one of yours is older. This can only be chosen while the store is empty.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                LabeledContent("Store keys", value: keys.postQuantum ? L("Post-quantum") : L("Classic"))
                    .task(id: "\(keys.postQuantum) \(model.entries.count)") {
                        classicLeft = showMove && keys.postQuantum ? await model.classicEntryCount() : 0
                    }
                if keys.blocked {
                    Text(verbatim: mixedRecipientsMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                if showMove {
                    if !keys.postQuantum {
                        NavigationLink("Move to post-quantum keys…") { MovePostQuantumView() }
                    } else if classicLeft > 0 {
                        // A move that did not reach every entry.
                        NavigationLink("Finish moving to post-quantum keys…") { MovePostQuantumView() }
                    }
                }
            }
        }
    }
}

/// This device's public keys, one row each: the kind, the key (whole when
/// classic, short form when post-quantum) and, for a post-quantum key, the
/// fingerprint another device shows when it asks about this key. Tapping a
/// row copies the whole key. Public keys only, so the plain pasteboard is
/// used and nothing expires.
struct AgeKeyRows: View {
    let keys: [AgeIdentityStore.PublicKey]
    let onCopied: () -> Void

    var body: some View {
        ForEach(keys, id: \.self) { item in
            Button {
                UIPasteboard.general.string = item.key
                onCopied()
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        item.deviceKey
                            ? L("Device key") + " \u{00B7} " + (item.postQuantum ? L("Post-quantum") : L("Classic"))
                            : (item.postQuantum ? L("Post-quantum") : L("Classic"))
                    )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(verbatim: KeyDisplay.short(item.key))
                        .font(.caption.monospaced())
                        .foregroundStyle(.primary)
                    if KeyDisplay.isLong(item.key) {
                        Text(verbatim: L("Fingerprint: \(KeyDisplay.fingerprint(item.key))"))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
        }
    }
}
