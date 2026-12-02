// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit
import CoreMedia
import ScreenCaptureKit

private struct ProbeError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

private enum Color { case red, green }

private struct Frame {
    let color: Color
    let displayTime: UInt64
}

@available(macOS 14.0, *)
private final class Frames: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let condition = NSCondition()
    private var last: Frame?
    private var failure: Error?
    private var completed = 0

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        condition.lock()
        failure = error
        condition.broadcast()
        condition.unlock()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let attachment = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                                as? [[SCStreamFrameInfo: Any]])?.first,
              let status = attachment[.status] as? Int, status == SCFrameStatus.complete.rawValue,
              let time = attachment[.displayTime] as? NSNumber,
              let image = sample.imageBuffer else { return }
        let color = dominantColor(in: image)
        condition.lock()
        completed += 1
        if let color { last = Frame(color: color, displayTime: time.uint64Value) }
        condition.broadcast()
        condition.unlock()
    }

    private func dominantColor(in image: CVPixelBuffer) -> Color? {
        guard CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(image)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image)
        let rowBytes = CVPixelBufferGetBytesPerRow(image)
        var count = 0, reds = 0, greens = 0
        for y in stride(from: 0, to: height, by: 4) {
            for x in stride(from: 0, to: width, by: 4) {
                let i = y * rowBytes + 4 * x
                let blue = Int(base[i]), green = Int(base[i + 1]), red = Int(base[i + 2])
                if red > 90 && red > 2 * green && red > 2 * blue { reds += 1 }
                if green > 90 && green > 2 * red && green > 2 * blue { greens += 1 }
                count += 1
            }
        }
        if reds > count / 10 && reds > 4 * greens { return .red }
        if greens > count / 10 && greens > 4 * reds { return .green }
        return nil
    }

    func wait(for color: Color?, after start: UInt64 = 0, stage: String) throws -> Frame {
        condition.lock()
        defer { condition.unlock() }
        let until = Date().addingTimeInterval(start == 0 ? 10 : 3)
        while true {
            if let failure { throw failure }
            if let last, last.displayTime > start, color == nil || last.color == color { return last }
            if !condition.wait(until: until) {
                throw ProbeError("\(stage): expected \(String(describing: color)), last \(String(describing: last?.color)), \(completed) complete frames")
            }
        }
    }
}

private struct Report: Encodable {
    let windowID: CGWindowID
    let samplesMs: [Double]
    let p50Ms: Double
    let p95Ms: Double
}

@available(macOS 14.0, *)
private func measure(_ pid: pid_t) async throws -> Report {
    guard CGPreflightScreenCaptureAccess(), CGPreflightPostEventAccess() else {
        throw ProbeError("This harness needs existing screen-capture and event-posting access")
    }
    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    let candidates = content.windows.filter { $0.owningApplication?.processID == pid && $0.windowLayer == 0 }
    guard let window = candidates.max(by: {
        $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height
    }) else { throw ProbeError("Target PID has no visible application window") }
    let configuration = SCStreamConfiguration()
    configuration.width = 320
    configuration.height = max(1, Int(320 * window.frame.height / max(1, window.frame.width)))
    configuration.pixelFormat = kCVPixelFormatType_32BGRA
    configuration.showsCursor = false
    configuration.ignoreShadowsSingleWindow = true
    configuration.scalesToFit = true
    configuration.minimumFrameInterval = CMTime(value: 1, timescale: 120)
    configuration.queueDepth = 3
    let windowID = window.windowID
    let frames = Frames()
    let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: window),
                          configuration: configuration, delegate: frames)
    try stream.addStreamOutput(frames, type: .screen, sampleHandlerQueue: DispatchQueue(label: "native-test.frames"))
    try await stream.startCapture()
    let report: Report
    do {
        report = try await Task.detached {
            _ = NSRunningApplication(processIdentifier: pid)?.activate(options: [])
            var shown = try frames.wait(for: .red, stage: "Initial terminal paint").color
            var samples: [Double] = []
            var info = mach_timebase_info_data_t()
            mach_timebase_info(&info)
            for i in 0..<25 {
                // Vary the phase of each key press relative to the display's refresh.
                try await Task.sleep(nanoseconds: UInt64(55 + i * 17 % 43) * 1_000_000)
                let source = CGEventSource(stateID: .privateState)
                guard let down = CGEvent(keyboardEventSource: source, virtualKey: 7, keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: 7, keyDown: false) else {
                    throw ProbeError("Cannot create a key event")
                }
                var character: UniChar = 120
                down.keyboardSetUnicodeString(stringLength: 1, unicodeString: &character)
                up.keyboardSetUnicodeString(stringLength: 1, unicodeString: &character)
                down.flags = []
                up.flags = []
                let start = mach_absolute_time()
                down.postToPid(pid)
                up.postToPid(pid)
                shown = shown == .red ? .green : .red
                let frame = try frames.wait(for: shown, after: start, stage: "Key \(i + 1)")
                samples.append(Double(frame.displayTime - start) * Double(info.numer) / Double(info.denom) / 1e6)
            }
            let sorted = samples.sorted()
            return Report(windowID: windowID, samplesMs: samples,
                          p50Ms: sorted[12], p95Ms: sorted[23])
        }.value
    } catch {
        try? await stream.stopCapture()
        throw error
    }
    try await stream.stopCapture()
    return report
}

@main
private enum PixelProbe {
    static func main() async {
        do {
            guard #available(macOS 14.0, *), CommandLine.arguments.count == 2,
                  let pid = Int32(CommandLine.arguments[1]), pid > 1 else {
                throw ProbeError("Usage on macOS 14 or later: pixels <window-owner-pid>")
            }
            // A command-line process must establish its own WindowServer connection before
            // constructing a desktop-independent window filter.
            NSApplication.shared.setActivationPolicy(.prohibited)
            _ = NSScreen.screens
            let report = try await measure(pid)
            FileHandle.standardOutput.write(try JSONEncoder().encode(report))
            print()
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }
}
