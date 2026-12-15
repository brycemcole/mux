import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct KeysView: View {
    @Bindable var store: DeviceStore

    @State private var showImportSheet = false
    @State private var showGenerateAlert = false
    @State private var newKeyLabel = UIDevice.current.name
    @State private var selectedKeyForDetail: SSHKeyRecord?
    @State private var errorMessage: String?

    var body: some View {
        List {
            if store.keys.isEmpty {
                ContentUnavailableView {
                    Label("No SSH Keys", systemImage: "key.fill")
                } description: {
                    Text("Generate an Ed25519 key on this device or import an existing private key into Keychain.")
                } actions: {
                    Button("Generate Ed25519 Key") {
                        showGenerateAlert = true
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Import Private Key") {
                        showImportSheet = true
                    }
                    .buttonStyle(.bordered)
                }
                .listRowBackground(Color.clear)
            } else {
                Section("Stored in Keychain") {
                    ForEach(store.keys) { key in
                        Button {
                            selectedKeyForDetail = key
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "key.fill")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.tint)
                                    .frame(width: 34, height: 34)
                                    .background(.tint.opacity(0.14), in: .rect(cornerRadius: 9))

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(key.label)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Text("\(key.algorithm) · \(key.fingerprint)")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                store.deleteKey(key)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("SSH Keys")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button {
                        showGenerateAlert = true
                    } label: {
                        Label("Generate Ed25519 Key", systemImage: "key.radiowaves.forward")
                    }
                    Button {
                        showImportSheet = true
                    } label: {
                        Label("Import or Paste Key", systemImage: "square.and.arrow.down")
                    }
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .alert("Generate Ed25519 Key", isPresented: $showGenerateAlert) {
            TextField("Key Label", text: $newKeyLabel)
            Button("Generate") {
                generateKey()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Creates a new Ed25519 keypair stored securely in your iPhone Keychain.")
        }
        .alert("Error", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .sheet(isPresented: $showImportSheet) {
            ImportKeySheet(store: store)
        }
        .sheet(item: $selectedKeyForDetail) { key in
            KeyDetailSheet(key: key)
        }
    }

    private func generateKey() {
        let (record, pem) = SSHKeyService.generateEd25519(label: newKeyLabel)
        do {
            try store.addKey(record, privateKeyPEM: pem, passphrase: nil)
            selectedKeyForDetail = record
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct ImportKeySheet: View {
    @Bindable var store: DeviceStore
    @Environment(\.dismiss) private var dismiss

    @State private var label: String = "Imported Key"
    @State private var privateKeyPEM: String = ""
    @State private var passphrase: String = ""
    @State private var showFileImporter = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Key Details") {
                    TextField("Label (e.g. Pi Key)", text: $label)
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("Import Key File from Files", systemImage: "folder")
                    }
                }

                Section("Private Key (OpenSSH / PEM)") {
                    TextEditor(text: $privateKeyPEM)
                        .font(.caption.monospaced())
                        .frame(minHeight: 150)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section("Passphrase (Optional)") {
                    SecureField("Passphrase if key is encrypted", text: $passphrase)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .font(.subheadline)
                    }
                }
            }
            .navigationTitle("Import SSH Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { importKey() }
                        .disabled(privateKeyPEM.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.data, .plainText, .text]
            ) { result in
                switch result {
                case .success(let url):
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    if let content = try? String(contentsOf: url, encoding: .utf8) {
                        privateKeyPEM = content
                        if label == "Imported Key" {
                            label = url.lastPathComponent
                        }
                    } else {
                        errorMessage = "Could not read key file as UTF-8 text."
                    }
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func importKey() {
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalLabel = trimmedLabel.isEmpty ? "Imported Key" : trimmedLabel
        do {
            let parsed = try SSHKeyService.parsePrivateKey(
                pem: privateKeyPEM,
                passphrase: passphrase.isEmpty ? nil : passphrase,
                comment: finalLabel
            )
            let record = SSHKeyRecord(
                label: finalLabel,
                algorithm: parsed.algorithm,
                publicKey: parsed.publicKey,
                fingerprint: parsed.fingerprint,
                hasPassphrase: !passphrase.isEmpty
            )
            try store.addKey(record, privateKeyPEM: privateKeyPEM, passphrase: passphrase.isEmpty ? nil : passphrase)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct KeyDetailSheet: View {
    let key: SSHKeyRecord
    @Environment(\.dismiss) private var dismiss
    @State private var copiedKind: String?

    var body: some View {
        NavigationStack {
            List {
                Section("Key Info") {
                    LabeledContent("Label", value: key.label)
                    LabeledContent("Algorithm", value: key.algorithm)
                    LabeledContent("Fingerprint", value: key.fingerprint)
                }

                Section("Public Key") {
                    Text(key.publicKey)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)

                    if key.publicKey.hasPrefix("ssh-") || key.publicKey.hasPrefix("ecdsa-") {
                        Button {
                            UIPasteboard.general.string = key.publicKey
                            copiedKind = "public"
                        } label: {
                            Label(
                                copiedKind == "public" ? "Copied Public Key" : "Copy Public Key",
                                systemImage: copiedKind == "public" ? "checkmark" : "doc.on.doc"
                            )
                        }

                        Button {
                            UIPasteboard.general.string = key.installCommand
                            copiedKind = "install"
                        } label: {
                            Label(
                                copiedKind == "install" ? "Copied authorized_keys Command" : "Copy authorized_keys Command",
                                systemImage: copiedKind == "install" ? "checkmark" : "terminal"
                            )
                        }
                    }
                }
            }
            .navigationTitle(key.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
