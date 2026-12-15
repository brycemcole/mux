import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ImageUploadSheet: View {
    let session: TerminalSession
    @Environment(\.dismiss) private var dismiss

    @State private var selectedPhoto: PhotosPickerItem?
    @State private var showFileImporter = false
    @State private var insertPathIntoTerminal = true
    @State private var errorMessage: String?

    private var hasClipboardImage: Bool {
        UIPasteboard.general.hasImages
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        Label("Choose from Photos", systemImage: "photo.on.rectangle")
                            .foregroundStyle(.primary)
                    }
                    .disabled(session.isUploadingImage || !session.state.isConnected)

                    Button {
                        showFileImporter = true
                    } label: {
                        Label("Choose from Files", systemImage: "folder")
                            .foregroundStyle(.primary)
                    }
                    .disabled(session.isUploadingImage || !session.state.isConnected)

                    if hasClipboardImage {
                        Button {
                            Task { await uploadClipboardImage() }
                        } label: {
                            Label("Upload Clipboard Image", systemImage: "doc.on.clipboard")
                                .foregroundStyle(.primary)
                        }
                        .disabled(session.isUploadingImage || !session.state.isConnected)
                    }
                } footer: {
                    Text("Uploads to \(session.device.name) and copies the file path.")
                }

                Section {
                    Toggle("Insert Path into Terminal", isOn: $insertPathIntoTerminal)
                }

                if session.isUploadingImage {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(session.uploadStatusText ?? "Uploading…")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Upload Image")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onChange(of: selectedPhoto) { _, item in
                guard let item else { return }
                Task {
                    await uploadPhotoItem(item)
                    selectedPhoto = nil
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.image],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        Task { await uploadFileURL(url) }
                    }
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            }
            .alert("Upload Error", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    private func uploadPhotoItem(_ item: PhotosPickerItem) async {
        do {
            let prepared = try await ImageUploadHelper.prepareImage(from: item)
            let remote = await session.uploadImageData(
                prepared.data,
                fileExtension: prepared.fileExtension,
                preferredName: prepared.suggestedName,
                insertIntoTerminal: insertPathIntoTerminal
            )
            if remote != nil {
                dismiss()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func uploadFileURL(_ url: URL) async {
        do {
            let prepared = try await ImageUploadHelper.prepareImage(from: url)
            let remote = await session.uploadImageData(
                prepared.data,
                fileExtension: prepared.fileExtension,
                preferredName: prepared.suggestedName,
                insertIntoTerminal: insertPathIntoTerminal
            )
            if remote != nil {
                dismiss()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func uploadClipboardImage() async {
        guard let image = UIPasteboard.general.image else {
            errorMessage = "Copy an image before uploading from the clipboard."
            return
        }
        do {
            let prepared = try await ImageUploadHelper.prepareClipboardImage(image)
            let remote = await session.uploadImageData(
                prepared.data,
                fileExtension: prepared.fileExtension,
                preferredName: prepared.suggestedName,
                insertIntoTerminal: insertPathIntoTerminal
            )
            if remote != nil {
                dismiss()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
