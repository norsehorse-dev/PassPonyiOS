import SwiftUI
import UniformTypeIdentifiers

/// 3.0: pick a folder for the store. Settings and onboarding both use it.
///
/// After a pick the folder is looked at (`FolderProbe`). A folder holding
/// a pass or passage store is opened as that; an empty one takes the
/// current format. If the store in PassPony's storage has entries, the
/// person chooses between moving them into the folder and opening the
/// folder as it is. `onChanged` is called whenever the open store may
/// have changed, with a message to show or nil.
struct StoreFolderPicker: ViewModifier {
    @EnvironmentObject var model: AppModel
    @Binding var isPresented: Bool
    let onChanged: (String?) -> Void

    private struct MoveQuestion {
        let url: URL
        let format: StoreFormat
        let entries: Int
    }

    @State private var whichFormat: URL?
    @State private var moveOrOpen: MoveQuestion?
    @State private var busy = false
    /// The picked folder, while its security scope is held for the
    /// questions and the copy.
    @State private var scoped: URL?

    private var refused: String { L("PassPony couldn't get access to that folder.") }

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $isPresented, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { picked(url) }
            }
            .confirmationDialog(
                "What kind of store is this?",
                isPresented: Binding(get: { whichFormat != nil }, set: { if !$0 { whichFormat = nil } }),
                titleVisibility: .visible,
                presenting: whichFormat
            ) { url in
                Button("passage (age)") { proceed(url, .passage) }
                Button("pass (OpenPGP)") { proceed(url, .pass) }
                Button("Cancel", role: .cancel) { release() }
            } message: { _ in
                Text("PassPony can't tell from the files in this folder. Open it as:")
            }
            .confirmationDialog(
                "Move your store into this folder?",
                isPresented: Binding(get: { moveOrOpen != nil }, set: { if !$0 { moveOrOpen = nil } }),
                titleVisibility: .visible,
                presenting: moveOrOpen
            ) { question in
                Button("Move my store into the folder") { move(question.url, question.format) }
                Button("Open the folder as it is") { open(question.url, question.format) }
                Button("Cancel", role: .cancel) { release() }
            } message: { question in
                Text("Your store in PassPony's storage has \(question.entries) entries. Moving copies every file into the folder, checks each one, and then removes the copy in PassPony's storage. Git history and the remote setting don't come along; a folder store has no git.")
            }
            .overlay {
                if busy {
                    ZStack {
                        Color.black.opacity(0.25).ignoresSafeArea()
                        VStack(spacing: 12) {
                            ProgressView()
                            Text("Moving the store…")
                        }
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    }
                }
            }
    }

    private func picked(_ url: URL) {
        release()
        if url.startAccessingSecurityScopedResource() { scoped = url }
        let kind: FolderProbe.Kind
        do {
            kind = try FolderProbe.inspect(url)
        } catch {
            release()
            onChanged(refused)
            return
        }
        switch kind {
        case .pass: proceed(url, .pass)
        case .passage: proceed(url, .passage)
        case .empty: proceed(url, model.format)
        case .both, .unknown: whichFormat = url
        }
    }

    private func proceed(_ url: URL, _ format: StoreFormat) {
        let entries = model.movableEntryCount(for: format)
        if entries == 0 {
            open(url, format)
        } else {
            moveOrOpen = MoveQuestion(url: url, format: format, entries: entries)
        }
    }

    private func open(_ url: URL, _ format: StoreFormat) {
        let opened = model.useFolder(url, asFormat: format)
        release()
        onChanged(opened ? nil : refused)
    }

    private func move(_ url: URL, _ format: StoreFormat) {
        busy = true
        Task {
            let outcome = await model.moveIntoFolder(url, asFormat: format)
            busy = false
            release()
            switch outcome {
            case .done:
                onChanged(L("Your store is now in the folder."))
            case .clash(let names):
                let list = names.prefix(5).joined(separator: ", ")
                onChanged(L("Nothing was moved. The folder already has files with these names: \(list)"))
            case .failed(let reason):
                onChanged(L("Nothing was moved: \(reason)"))
            }
        }
    }

    private func release() {
        scoped?.stopAccessingSecurityScopedResource()
        scoped = nil
    }
}

extension View {
    /// See `StoreFolderPicker`.
    func storeFolderPicker(isPresented: Binding<Bool>, onChanged: @escaping (String?) -> Void) -> some View {
        modifier(StoreFolderPicker(isPresented: isPresented, onChanged: onChanged))
    }
}
