import SwiftUI
import UIKit

/// File import/export UI backed by `PocketFileManager` and iOS Files SMB mounting.
struct FileTransferSheet: View {
    @ObservedObject var fileManager: PocketFileManager
    let host: String
    let username: String

    @State private var showImport = false
    @State private var exportURLs: [URL]?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let smb = PocketFileManager.smbURL(host: host, username: username) {
                        Button {
                            openURL(smb)
                        } label: {
                            Label("Open Mac Share in Files (\(smb.absoluteString))", systemImage: "externaldrive.connected.to.line.below")
                        }
                    }
                    Text("RFB (Screen Sharing) does not include file transfer. Enable File Sharing on your Mac (System Settings → General → Sharing → File Sharing) to mount your Mac's real filesystem directly in the iOS Files app via SMB, then import or export below.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } header: {
                    Text("Direct Mac Filesystem (SMB)")
                }

                Section {
                    Button {
                        showImport = true
                    } label: {
                        Label("Import Files into MacOSPocket", systemImage: "square.and.arrow.down")
                    }

                    if fileManager.files.isEmpty {
                        Text("No files in the local Transfers folder.")
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(fileManager.files) { file in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(file.name).lineLimit(1)
                                    Text(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Button {
                                    exportURLs = [file.url]
                                } label: {
                                    Image(systemName: "square.and.arrow.up")
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Export \(file.name)")
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    fileManager.delete(file)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                    }
                } header: {
                    Text("Local Transfers Folder")
                } footer: {
                    if let err = fileManager.lastError {
                        Text(err).foregroundColor(.red)
                    } else {
                        Text("Also accessible from On My iPhone → MacOSPocket → Transfers in the Files app.")
                    }
                }
            }
            .navigationTitle("File Transfers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear { fileManager.refresh() }
            .sheet(isPresented: $showImport) {
                DocumentImportPicker { urls in
                    fileManager.importFiles(from: urls)
                }
            }
            .sheet(isPresented: Binding(
                get: { exportURLs != nil },
                set: { if !$0 { exportURLs = nil } }
            )) {
                if let urls = exportURLs {
                    DocumentExportPicker(urls: urls)
                }
            }
        }
    }
}
