import PhotosUI
import SwiftUI

struct PromptComposerSheet: View {
    let session: TerminalSession
    @Environment(\.dismiss) private var dismiss

    @State private var draftText: String = ""
    @State private var submitAfterPaste: Bool = true
    @State private var attachedPaths: [String] = []
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var isUploadingAttachment = false
    @FocusState private var isEditorFocused: Bool

    private var finalPayload: String {
        let trimmedText = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        if attachedPaths.isEmpty {
            return draftText
        }
        let formattedPaths = attachedPaths.map { path in
            path.contains(where: { $0.isWhitespace || "\"'\\$&;|<>()[]*?~`!".contains($0) })
                ? LaunchPreset.shQuote(path)
                : path
        }
        let pathsBlock = formattedPaths.joined(separator: "\n")
        if trimmedText.isEmpty {
            return pathsBlock
        }
        return "\(draftText)\n\(pathsBlock)"
    }

    private var canSend: Bool {
        !finalPayload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isUploadingAttachment
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if !attachedPaths.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(attachedPaths, id: \.self) { path in
                                HStack(spacing: 6) {
                                    Image(systemName: "photo")
                                        .font(.caption)
                                        .foregroundStyle(.tint)
                                    Text(URL(fileURLWithPath: path).lastPathComponent)
                                        .font(.caption.monospaced())
                                        .lineLimit(1)
                                    Button {
                                        attachedPaths.removeAll { $0 == path }
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .glassEffect(.regular, in: .capsule)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }

                ZStack(alignment: .topLeading) {
                    TextEditor(text: $draftText)
                        .focused($isEditorFocused)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .padding(12)
                        .background(.secondary.opacity(0.1), in: .rect(cornerRadius: 16))

                    if draftText.isEmpty {
                        Text("Compose or dictate a multi-line prompt for \(session.device.name)…")
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 17)
                            .padding(.vertical, 20)
                            .allowsHitTesting(false)
                    }
                }
                .padding(.horizontal, 16)

                HStack(spacing: 12) {
                    let uploading = isUploadingAttachment
                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        Label(
                            uploading ? "Uploading…" : "Attach Image",
                            systemImage: "photo.badge.plus"
                        )
                        .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .disabled(!session.state.isConnected || isUploadingAttachment)

                    Spacer()

                    Toggle("Press Enter", isOn: $submitAfterPaste)
                        .labelsHidden()
                        .tint(.accentColor)
                    Text("Submit")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
            .padding(.top, 8)
            .navigationTitle("Compose Prompt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") {
                        session.composerDraftText = ""
                        session.sendBracketedText(finalPayload, submit: submitAfterPaste)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSend)
                }
            }
            .onAppear {
                if draftText.isEmpty && !session.composerDraftText.isEmpty {
                    draftText = session.composerDraftText
                }
                isEditorFocused = true
            }
            .onChange(of: draftText) { _, newValue in
                session.composerDraftText = newValue
            }
            .onChange(of: selectedPhoto) { _, newItem in
                guard let newItem else { return }
                Task {
                    await uploadAttachment(newItem)
                    selectedPhoto = nil
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func uploadAttachment(_ item: PhotosPickerItem) async {
        isUploadingAttachment = true
        defer { isUploadingAttachment = false }
        do {
            let prepared = try await ImageUploadHelper.prepareImage(from: item)
            if let remotePath = await session.uploadImageData(
                prepared.data,
                fileExtension: prepared.fileExtension,
                preferredName: prepared.suggestedName,
                insertIntoTerminal: false
            ) {
                attachedPaths.append(remotePath)
            }
        } catch {
            session.notifyToast("Could not load photo", isSuccess: false)
        }
    }
}
