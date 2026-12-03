// Copyright 2026, GenieTerm. Apache-2.0.
import AppKit
import SwiftUI

@MainActor
struct NativeReleaseNotes {
    let version: String
    let summary: String
    let highlights: [String]

    static func bundled(in bundle: Bundle = .main) -> NativeReleaseNotes? {
        guard let version = bundle.object(forInfoDictionaryKey: "GenieTermVersion") as? String,
              let url = bundle.url(forResource: "ReleaseNotes", withExtension: "md"),
              let markdown = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return NativeReleaseNotes(version: version, markdown: markdown)
    }

    init?(version: String, markdown: String) {
        // The release introduction also serves Desktop users and can contain
        // installation advice that doesn't apply to an existing native profile.
        let sections = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n## ")
        guard let section = sections.first(where: { $0.hasPrefix("Highlights\n") })
            ?? sections.first(where: { $0.hasPrefix("Native on Mac\n") }) else { return nil }
        let lines = section.components(separatedBy: "\n").dropFirst().filter { !$0.isEmpty }
        self.version = version
        summary = lines.prefix(while: { !$0.hasPrefix("- ") }).joined(separator: " ")
        highlights = lines.filter { $0.hasPrefix("- ") }.map { String($0.dropFirst(2)) }
        guard !summary.isEmpty || !highlights.isEmpty else { return nil }
    }

    func didLaunch(in window: WorkspaceWindow, directory: URL, existingProfile: Bool) {
        // The native milestone is independent of Desktop's onboarding metadata,
        // which may have been copied from a profile already running this version.
        let marker = directory.appendingPathComponent("native-last-version")
        let previous = try? String(contentsOf: marker, encoding: .utf8)
        guard previous != version else { return }
        if existingProfile { show(in: window) }
        do { try version.write(to: marker, atomically: true, encoding: .utf8) }
        catch { NSLog("Could not record GenieTerm release version: %@", error.localizedDescription) }
    }

    func show(in window: WorkspaceWindow) {
        let count = highlights.count + (summary.isEmpty ? 0 : 1)
        let size = NSSize(width: 480, height: min(440, 165 + 52 * count))
        ToolPanels.shared.show("What's New", size: size, in: window.host) { close in
            VStack(alignment: .leading, spacing: 14) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 11) {
                        Text("GenieTerm \(version)")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(Color(nsColor: Chrome.text))
                        if !summary.isEmpty {
                            Text(summary)
                                .font(.system(size: 12.5))
                                .foregroundColor(Color(nsColor: Chrome.secondary))
                        }
                        ForEach(highlights.indices, id: \.self) { index in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 12.5))
                                    .foregroundColor(Color(nsColor: Chrome.accent))
                                    .padding(.top, 1)
                                Text(highlights[index])
                                    .font(.system(size: 12.5))
                                    .foregroundColor(Color(nsColor: Chrome.text))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Color(nsColor: Chrome.subtleLine).frame(height: 1)
                HStack {
                    if let url = URL(string: "https://github.com/Ry3nG/GenieTerm/releases/tag/v" + version) {
                        Link("Full release notes", destination: url)
                            .font(.system(size: 12))
                    }
                    Spacer()
                    Button("Done", action: close)
                        .buttonStyle(.gtPrimary)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }
}
