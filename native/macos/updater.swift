// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit
import CryptoKit
import SwiftUI

struct NativeRelease: Equatable {
    static let latest = URL(string: "https://api.github.com/repos/Ry3nG/GenieTerm/releases/latest")!
    static let releases = URL(string: "https://github.com/Ry3nG/GenieTerm/releases")!
    let version: String
    let url: URL
    let size: Int64
    let digest: String

    var notes: URL { Self.releases.appendingPathComponent("tag/v" + version) }

    private struct Release: Decodable {
        struct Asset: Decodable {
            let name, state, browser_download_url: String
            let size: Int64
            let digest: String?
        }
        let draft, prerelease: Bool
        let tag_name: String
        let assets: [Asset]
    }

    private static func components(_ version: String) throws -> [UInt32] {
        let numbers = version.split(separator: ".").compactMap { UInt32($0) }
        guard numbers.count == 3, numbers.map(String.init).joined(separator: ".") == version else {
            throw WaveError("Expected a stable GenieTerm version.")
        }
        return numbers
    }

    static func parse(_ data: Data, installed: String) throws -> NativeRelease? {
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard !release.draft, !release.prerelease, release.tag_name.hasPrefix("v") else {
            throw WaveError("GitHub did not return a stable release.")
        }
        let version = String(release.tag_name.dropFirst())
        guard try components(installed).lexicographicallyPrecedes(components(version)) else { return nil }
        let name = "GenieTerm-darwin-arm64-\(version).zip"
        let url = releases.appendingPathComponent("download/\(release.tag_name)/" + name)
        let candidates = release.assets.filter { $0.name == name }
        guard candidates.count == 1, let asset = candidates.first, asset.state == "uploaded",
              asset.browser_download_url == url.absoluteString, (1...1_073_741_824).contains(asset.size),
              let checksum = asset.digest, checksum.hasPrefix("sha256:"), checksum.utf8.count == 71,
              checksum.dropFirst(7).allSatisfy({ "0123456789abcdef".contains($0) }) else {
            throw WaveError("Release \(version) has no verifiable macOS download for Apple silicon.")
        }
        return NativeRelease(version: version, url: url, size: asset.size, digest: String(checksum.dropFirst(7)))
    }

    static func fetch(installed: String) async throws -> NativeRelease? {
        let file = try await NativeDownload.get(latest, limit: 2_097_152)
        defer { try? FileManager.default.removeItem(at: file) }
        return try parse(Data(contentsOf: file), installed: installed)
    }

    func download(to directory: URL? = nil) async throws -> URL {
        var file = try await NativeDownload.get(url, limit: size)
        defer { try? FileManager.default.removeItem(at: file) }
        try verify(file)
        var attributes = URLResourceValues()
        attributes.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload,
                                           kLSQuarantineDataURLKey as String: url]
        try file.setResourceValues(attributes)
        let fm = FileManager.default
        let folder = try directory ?? fm.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var destination = folder.appendingPathComponent(url.lastPathComponent)
        if fm.fileExists(atPath: destination.path) {
            let base = url.deletingPathExtension().lastPathComponent
            destination = folder.appendingPathComponent(base + "-" + UUID().uuidString.prefix(8) + ".zip")
        }
        try Task.checkCancellation()
        try fm.moveItem(at: file, to: destination)
        return destination
    }

    func verify(_ file: URL) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let mismatch = WaveError("The download does not match the published release. Check again and retry.")
        var hash = SHA256()
        var count: Int64 = 0
        while let data = try handle.read(upToCount: 512 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            count += Int64(data.count)
            guard count <= size else { throw mismatch }
            hash.update(data: data)
        }
        let actual = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard count == size, actual == digest else { throw mismatch }
    }
}

private final class NativeDownload: NSObject, URLSessionDownloadDelegate {
    let limit: Int64
    init(limit: Int64) { self.limit = limit }

    static func get(_ url: URL, limit: Int64) async throws -> URL {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = url == NativeRelease.latest ? 30 : 1800
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (file, response) = try await session.download(from: url, delegate: NativeDownload(limit: limit))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes <= limit else {
            try? FileManager.default.removeItem(at: file)
            throw WaveError("GitHub could not provide the expected release. Try again later.")
        }
        return file
    }

    // Metadata must come from this exact repository. Only the ZIP redirects to GitHub's asset service.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard task.originalRequest?.url?.host == "github.com", let url = request.url, url.scheme == "https",
              url.user == nil, url.password == nil, url.port == nil,
              ["release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(url.host ?? "") else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > limit { downloadTask.cancel() }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

@MainActor
final class NativeUpdater: ObservableObject {
    static let shared = NativeUpdater()
    let installed = Bundle.main.object(forInfoDictionaryKey: "GenieTermVersion") as? String
        ?? Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    @Published private(set) var available: NativeRelease?
    @Published private(set) var archive: URL?
    @Published private(set) var status = ""
    @Published private(set) var failed = false
    @Published private(set) var busy = false
    private var work: Task<Void, Never>?
    private weak var manager: WorkspaceManager?
    private var periodic: Timer?

    static func interval(_ settings: ToolData) -> TimeInterval? {
        // Full config omits false booleans. Missing here includes an explicit opt-out.
        guard settings["autoupdate:enabled"] as? Bool == true else { return nil }
        let ms = settings["autoupdate:intervalms"] as? Double ?? 3_600_000
        return ms.isFinite && ms > 0 ? max(900, ms / 1000) : 3600
    }

    func start(_ workspace: WorkspaceManager) {
        guard ProcessInfo.processInfo.environment["GENIETERM_NATIVE_HOME"] == nil else { return }
        manager = workspace
        configure()
    }

    func configure() {
        #if arch(arm64)
        guard manager != nil else { return }
        let interval = Self.interval(WorkspaceManager.settings)
        if interval == periodic?.timeInterval { return }
        periodic?.invalidate()
        periodic = nil
        guard let interval else { return }
        let timer = Timer(fire: Date().addingTimeInterval(30), interval: interval, repeats: true) { _ in
            Task { @MainActor in
                if self.periodic != nil { self.check() }
            }
        }
        RunLoop.main.add(timer, forMode: .default)
        periodic = timer
        #endif
    }

    func show(in host: WorkspaceHost) {
        guard let window = host.window else { return }
        let panels = ToolPanels.shared
        if panels.surface(in: window)?.current?.title != "Software Update" {
            panels.show("Software Update", size: NSSize(width: 460, height: 290), in: host) { _ in
                NativeUpdatePage(updater: self)
            }
        }
        if let archive, !FileManager.default.fileExists(atPath: archive.path) { self.archive = nil }
        if available == nil && !busy { check() }
    }

    func check() {
        #if arch(arm64)
        run("Checking GitHub for stable releases…") {
            let release = try await NativeRelease.fetch(installed: self.installed)
            try Task.checkCancellation()
            if self.available != release {
                self.archive = nil
                self.available = release
                for case let window as WorkspaceWindow in NSApp.windows { window.host.needsLayout = true }
            }
            return release == nil ? "No newer stable version is available." : ""
        }
        #else
        status = "Automatic update checks are available on Apple silicon Macs."
        #endif
    }

    func download() {
        guard let release = available else { return }
        run("Downloading and verifying \(ByteCountFormatter.string(fromByteCount: release.size, countStyle: .file))…") {
            self.archive = try await release.download()
            return ""
        }
    }

    func cancel() { work?.cancel() }

    private func run(_ message: String, operation: @escaping () async throws -> String) {
        guard !busy else { return }
        busy = true
        failed = false
        status = message
        work = Task {
            defer { busy = false; work = nil }
            do { status = try await operation() }
            catch {
                failed = !Task.isCancelled
                status = Task.isCancelled ? "Cancelled." : error.localizedDescription
            }
        }
    }
}

@MainActor
private struct NativeUpdatePage: View {
    @ObservedObject var updater: NativeUpdater

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "terminal")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(Color(nsColor: Chrome.accent))
                        Text("GenieTerm \(updater.installed)")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    if let release = updater.available {
                        if updater.archive != nil {
                            Text("Download verified. Quit GenieTerm, unzip the archive in Downloads, and replace GenieTerm.app in Applications.")
                                .font(.system(size: 12.5))
                                .foregroundColor(Color(nsColor: Chrome.text))
                        } else {
                            Text("GenieTerm \(release.version) is available. The downloaded ZIP is verified against the published SHA-256 digest.")
                                .font(.system(size: 12.5))
                                .foregroundColor(Color(nsColor: Chrome.text))
                        }
                        Link("Release notes for \(release.version)", destination: release.notes)
                            .font(.system(size: 12))
                        Text("Signed ad-hoc without Apple notarization.")
                            .font(.system(size: 11.5))
                            .foregroundColor(Color(nsColor: Chrome.secondary))
                    }
                    if !updater.status.isEmpty {
                        Text(updater.status)
                            .font(.system(size: 12.5))
                            .foregroundColor(updater.failed ? .orange : Color(nsColor: Chrome.secondary))
                            .textSelection(.enabled)
                    }
                    if updater.busy {
                        GTProgressBar()
                            .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 8) {
                if updater.busy {
                    GTSpinner(size: 13)
                    Spacer()
                    Button("Cancel", action: updater.cancel).buttonStyle(.gtSecondary)
                } else {
                    Button("Check Again", action: updater.check).buttonStyle(.gtSecondary)
                    Spacer()
                    if let archive = updater.archive {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([archive]) }
                            .buttonStyle(.gtPrimary)
                    } else if updater.available != nil {
                        Button("Download ZIP", action: updater.download).buttonStyle(.gtPrimary)
                    }
                }
            }
        }
    }
}
