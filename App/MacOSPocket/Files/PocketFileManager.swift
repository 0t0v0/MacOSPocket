import Foundation
import UIKit
import SwiftUI
import UniformTypeIdentifiers

/// Manages local staging files (exposed in the iOS Files app via UIFileSharingEnabled)
/// and integrates with iOS's native SMB client in Files for direct file transfer with the Mac.
@MainActor
final class PocketFileManager: ObservableObject {
    struct LocalFile: Identifiable, Hashable {
        let url: URL
        let name: String
        let size: Int64
        let modified: Date
        var id: URL { url }
    }

    @Published private(set) var files: [LocalFile] = []
    @Published var lastError: String?

    let rootURL: URL

    init(rootURL: URL = StorageManager.shared.transferFolder) {
        self.rootURL = rootURL
        refresh()
    }

    func refresh() {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]
        guard let urls = try? fm.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            files = []
            return
        }
        files = urls.compactMap { url in
            let vals = try? url.resourceValues(forKeys: Set(keys))
            let size = Int64(vals?.fileSize ?? 0)
            let mod = vals?.contentModificationDate ?? .distantPast
            return LocalFile(url: url, name: url.lastPathComponent, size: size, modified: mod)
        }.sorted { $0.modified > $1.modified }
    }

    /// Copies user-selected files (from Files / iCloud Drive / mounted SMB share) into the app's transfer folder.
    func importFiles(from urls: [URL]) {
        let fm = FileManager.default
        lastError = nil
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let dest = uniqueDestination(for: url.lastPathComponent)
            do {
                try fm.copyItem(at: url, to: dest)
            } catch {
                lastError = "Failed to import \(url.lastPathComponent): \(error.localizedDescription)"
            }
        }
        refresh()
    }

    func delete(_ file: LocalFile) {
        do {
            try FileManager.default.removeItem(at: file.url)
        } catch {
            lastError = "Failed to delete \(file.name): \(error.localizedDescription)"
        }
        refresh()
    }

    /// Builds a Files-app URL pointing at the Mac's SMB share (requires File Sharing enabled on macOS).
    static func smbURL(host: String, username: String = "") -> URL? {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "smb"
        components.host = trimmed
        if !username.isEmpty { components.user = username }
        return components.url
    }

    private func uniqueDestination(for filename: String) -> URL {
        let fm = FileManager.default
        let base = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        var candidate = rootURL.appendingPathComponent(filename)
        var n = 2
        while fm.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            candidate = rootURL.appendingPathComponent(name)
            n += 1
        }
        return candidate
    }
}

/// UIKit document picker wrapper for importing files into MacOSPocket.
struct DocumentImportPicker: UIViewControllerRepresentable {
    let onPick: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        vc.allowsMultipleSelection = true
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }
    }
}

/// UIKit document picker wrapper for exporting local files to Files / iCloud / mounted Mac SMB share.
struct DocumentExportPicker: UIViewControllerRepresentable {
    let urls: [URL]

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: urls, asCopy: true)
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
}
