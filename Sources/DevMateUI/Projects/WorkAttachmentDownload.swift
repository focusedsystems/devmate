import AppKit
import CoreServices
import DevMateCore
import Foundation

// Downloads an item's attachments through the provider's sign-in, so a file a
// host keeps behind its login still saves to disk.

/// The pieces of an attachment download that do not touch the network.
enum WorkAttachmentDownload {
    /// A signed request for the attachment, or an error when its address is
    /// not a web address.
    static func request(for attachment: WorkAttachment, provider: any ProjectsProvider) async throws -> URLRequest {
        guard let url = URL(string: attachment.url), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            throw ProjectsProviderError("\(attachment.name) has no web address to download from.")
        }
        return try await provider.authorize(URLRequest(url: url))
    }

    /// A file name safe to write: no folder separators, no leading dot, never empty.
    static func fileName(_ name: String) -> String {
        var cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        return cleaned.isEmpty ? "Attachment" : cleaned
    }

    /// Where a download of `name` goes in `folder`: the name itself, or with
    /// " 2", " 3" and so on before the extension when a file has it, as
    /// Safari does.
    static func destination(for name: String, in folder: URL, exists: (URL) -> Bool = {
        FileManager.default.fileExists(atPath: $0.path)
    }) -> URL {
        let safe = fileName(name)
        let first = folder.appendingPathComponent(safe, isDirectory: false)
        guard exists(first) else { return first }
        let ext = (safe as NSString).pathExtension
        let stem = (safe as NSString).deletingPathExtension
        var number = 2
        while true {
            let candidate = folder.appendingPathComponent(ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)",
                                                          isDirectory: false)
            if !exists(candidate) { return candidate }
            number += 1
        }
    }

    /// The request to follow for a redirect: unchanged within the original
    /// https origin, and without its Authorization header anywhere else.
    static func follow(_ request: URLRequest, from original: URL?) -> URLRequest {
        guard !sameHTTPSOrigin(original, request.url) else { return request }
        var stripped = request
        stripped.setValue(nil, forHTTPHeaderField: "Authorization")
        return stripped
    }

    static func sameHTTPSOrigin(_ lhs: URL?, _ rhs: URL?) -> Bool {
        guard let lhs, let rhs, rhs.scheme?.lowercased() == "https", lhs.scheme?.lowercased() == "https",
              let left = lhs.host?.lowercased(), let right = rhs.host?.lowercased() else { return false }
        return left == right && (lhs.port ?? 443) == (rhs.port ?? 443)
    }

    /// Keeps a sign-in from following a redirect to another origin.
    final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(WorkAttachmentDownload.follow(request, from: task.originalRequest?.url))
        }
    }

    static let session = URLSession(configuration: .ephemeral, delegate: RedirectGuard(), delegateQueue: nil)

    /// Marks a downloaded file as coming from the web, as a browser does, so
    /// Gatekeeper checks it before it opens. Throws when the mark cannot be set.
    static func quarantine(_ file: URL, source: URL?, agent: String = WorkAttachmentDownload.agentName) throws {
        var properties: [String: Any] = [
            kLSQuarantineAgentNameKey as String: agent,
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
        ]
        if let source { properties[kLSQuarantineDataURLKey as String] = source }
        var values = URLResourceValues()
        values.quarantineProperties = properties
        var target = file
        try target.setResourceValues(values)
    }

    /// The app's own name, for the quarantine record.
    static var agentName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? ProcessInfo.processInfo.processName
    }

    /// Reads the attachment, moves it to `destination` and quarantines it.
    /// When the quarantine mark cannot be set the file is removed, so it is
    /// never left looking safe.
    static func fetch(_ request: URLRequest, to destination: URL) async throws {
        let (temporary, response) = try await session.download(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: temporary)
            throw ProjectsProviderError("The download failed: the server answered \(http.statusCode).")
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
        try place(destination, source: request.url)
    }

    /// The step after a download lands: quarantine it, or remove it.
    static func place(_ file: URL, source: URL?, agent: String = WorkAttachmentDownload.agentName) throws {
        do {
            try quarantine(file, source: source, agent: agent)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw ProjectsProviderError("It could not be marked as downloaded from the web, so it was removed: \(error.localizedDescription)")
        }
    }
}

extension ProjectsModel {
    /// Downloads the attachment into the Downloads folder, signed in through
    /// the provider, and shows it in the Finder.
    public func download(_ attachment: WorkAttachment) {
        let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        save(attachment, to: WorkAttachmentDownload.destination(for: attachment.name, in: folder))
    }

    /// Asks where to save the attachment, then downloads it there.
    public func saveAttachmentAs(_ attachment: WorkAttachment) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = WorkAttachmentDownload.fileName(attachment.name)
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        save(attachment, to: url)
    }

    func save(_ attachment: WorkAttachment, to destination: URL) {
        guard !downloadingAttachments.contains(attachment.id) else { return }
        downloadingAttachments.insert(attachment.id)
        let provider = provider
        Task {
            do {
                let request = try await WorkAttachmentDownload.request(for: attachment, provider: provider)
                try await WorkAttachmentDownload.fetch(request, to: destination)
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } catch {
                actionError = "\(attachment.name) was not downloaded: \(error.localizedDescription)"
            }
            downloadingAttachments.remove(attachment.id)
        }
    }
}
