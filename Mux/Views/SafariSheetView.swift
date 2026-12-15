import SafariServices
import SwiftUI

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

struct DetectedLink: Identifiable, Hashable, Sendable {
    let id = UUID()
    let url: URL
    let detectedAt: Date

    var hostLabel: String {
        url.host ?? url.absoluteString
    }
}

struct SafariSheetView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let config = SFSafariViewController.Configuration()
        config.entersReaderIfAvailable = false
        let vc = SFSafariViewController(url: url, configuration: config)
        vc.dismissButtonStyle = .done
        return vc
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

struct LinksSheetView: View {
    let links: [DetectedLink]
    let onOpenInApp: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var copiedURL: URL?

    var body: some View {
        NavigationStack {
            List {
                if links.isEmpty {
                    ContentUnavailableView {
                        Label("No Links Yet", systemImage: "link")
                    } description: {
                        Text("Links from this terminal session appear here.")
                    }
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(links) { item in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Image(systemName: "link")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tint)
                                Text(item.hostLabel)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Spacer()
                                Text(item.detectedAt, style: .time)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            Text(item.url.absoluteString)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .truncationMode(.middle)

                            HStack(spacing: 10) {
                                Button {
                                    dismiss()
                                    onOpenInApp(item.url)
                                } label: {
                                    Label("Open In App", systemImage: "safari")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)

                                Button {
                                    UIPasteboard.general.string = item.url.absoluteString
                                    copiedURL = item.url
                                } label: {
                                    Label(
                                        copiedURL == item.url ? "Copied" : "Copy",
                                        systemImage: copiedURL == item.url ? "checkmark" : "doc.on.doc"
                                    )
                                    .font(.caption.weight(.medium))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button {
                                    UIApplication.shared.open(item.url)
                                } label: {
                                    Image(systemName: "arrow.up.right.square")
                                        .font(.caption.weight(.medium))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .accessibilityLabel("Open in Safari")
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("Links")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
