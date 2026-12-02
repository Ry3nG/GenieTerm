// Copyright 2026, GenieTerm. Apache-2.0.

import Foundation

func testPublishedNativeUpdate() async throws {
    let args = CommandLine.arguments
    guard args.count == 5 else { throw WaveError("Expected --published-update installed-version release-version folder") }
    guard let update = try await NativeRelease.fetch(installed: args[2]), update.version == args[3] else {
        throw WaveError("GitHub does not offer the expected native update.")
    }
    let download = try await update.download(to: URL(fileURLWithPath: args[4], isDirectory: true))
    guard try download.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties != nil else {
        throw WaveError("macOS download quarantine is missing.")
    }
    print(download.path)
}

@MainActor
func testNativeUpdates() throws {
    guard NativeUpdater.interval([:]) == nil,
          NativeUpdater.interval(["autoupdate:enabled": false]) == nil,
          NativeUpdater.interval(["autoupdate:enabled": true, "autoupdate:intervalms": 7_200_000.0]) == 7200 else {
        throw WaveError("Native checks ignored the update preference.")
    }

    let name = "GenieTerm-native-darwin-arm64-1.10.0.zip"
    let asset: ToolData = [
        "name": name, "state": "uploaded", "size": 3,
        "digest": "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
        "browser_download_url": "https://github.com/Ry3nG/GenieTerm/releases/download/v1.10.0/" + name
    ]
    let metadata: ToolData = ["tag_name": "v1.10.0", "prerelease": false, "draft": false, "assets": [asset]]
    func parse(_ overrides: ToolData = [:], installed: String = "1.9.3") throws -> NativeRelease? {
        let data = try JSONSerialization.data(withJSONObject: metadata.merging(overrides) { _, new in new })
        return try NativeRelease.parse(data, installed: installed)
    }
    guard let update = try parse(), update.version == "1.10.0", update.url.lastPathComponent == name,
          try parse(installed: "1.10.0") == nil, try parse(installed: "2.0.0") == nil else {
        throw WaveError("Native version comparison or architecture selection failed.")
    }
    let patch = "GenieTerm-native-darwin-arm64-1.8.1.zip"
    var candidate = asset
    candidate["name"] = patch
    candidate["browser_download_url"] = "https://github.com/Ry3nG/GenieTerm/releases/download/v1.8.1/" + patch
    guard try parse(["tag_name": "v1.8.1", "assets": [candidate]], installed: "1.8.0")?.url.lastPathComponent == patch else {
        throw WaveError("An existing 1.8.0 native install missed its update.")
    }
    func reject(_ operation: () throws -> Void) throws {
        do { try operation() }
        catch is WaveError { return }
        throw WaveError("Accepted an invalid native update.")
    }
    for bad: ToolData in [["tag_name": "v01.10.0"], ["tag_name": "v1.10.0-beta.1"], ["draft": true],
                           ["prerelease": true], ["assets": [asset, asset]]] {
        try reject { _ = try parse(bad) }
    }
    for bad: ToolData in [["name": "GenieTerm-darwin-arm64-1.10.0.zip"], ["size": 0], ["state": "new"],
                           ["digest": NSNull()], ["digest": "sha256:123"], ["browser_download_url": "https://example.com/" + name]] {
        let changed = asset.merging(bad) { _, new in new }
        try reject { _ = try parse(["assets": [changed]]) }
    }
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try Data("abc".utf8).write(to: file)
    try update.verify(file)
    for mismatch in ["abd", "ab", "abcd"] {
        try Data(mismatch.utf8).write(to: file)
        try reject { try update.verify(file) }
    }
    print("Native update preferences, release selection and download integrity passed.")
}
