// Copyright 2026, GenieTerm. Apache-2.0.
import AppKit
import SwiftUI

@MainActor
struct NativeReleaseNotes {
    let version: String
    let summary: String
    let highlights: [String]

    static func bundled() -> NativeReleaseNotes? {
        guard let version = Bundle.main.object(forInfoDictionaryKey: "GenieTermVersion") as? String,
              let url = Bundle.main.url(forResource: "ReleaseNotes", withExtension: "md"),
              let markdown = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return NativeReleaseNotes(version: version, markdown: markdown)
    }

    init?(version: String, markdown: String) {
        let sections = markdown.components(separatedBy: "\n## ")
        guard let intro = sections.first?.components(separatedBy: "\n\n").dropFirst().first, !intro.isEmpty else { return nil }
        self.version = version
        summary = intro.trimmingCharacters(in: .whitespacesAndNewlines)
        highlights = sections.first { $0.hasPrefix("Native on Mac\n") }?
            .components(separatedBy: "\n").filter { $0.hasPrefix("- ") }.map { String($0.dropFirst(2)) } ?? []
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
        ToolPanels.shared.show("What's New", size: NSSize(width: 500, height: 360), in: window.host) { close in
            VStack(alignment: .leading, spacing: 14) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("GenieTerm \(version)").font(.title2.bold())
                        Text(summary).foregroundStyle(.secondary)
                        ForEach(highlights.indices, id: \.self) { index in
                            Label(highlights[index], systemImage: "checkmark.circle")
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    if let url = URL(string: "https://github.com/Ry3nG/GenieTerm/releases/tag/v" + version) {
                        Link("Release notes", destination: url)
                    }
                    Spacer()
                    Button("Done", action: close).keyboardShortcut(.defaultAction)
                }
            }
        }
    }
}
