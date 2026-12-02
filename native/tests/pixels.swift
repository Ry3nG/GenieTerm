// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit
import CoreMedia
import ScreenCaptureKit

private struct ProbeError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

private enum Color { case red, green }

private struct Paint {
    let color: Color?
    let centerRGB: [UInt8]
    let redPercent: Int
    let greenPercent: Int
}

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
    private var latestPaint: Paint?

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
        let paint = dominantColor(in: image)
        condition.lock()
        completed += 1
        latestPaint = paint
        if let color = paint?.color { last = Frame(color: color, displayTime: time.uint64Value) }
        condition.broadcast()
        condition.unlock()
    }

    private func dominantColor(in image: CVPixelBuffer) -> Paint? {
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
                if red >= 90 && red >= max(green, blue) + 45 { reds += 1 }
                if green >= 90 && green >= max(red, blue) + 45 { greens += 1 }
                count += 1
            }
        }
        let color: Color?
        if reds > count / 10 && reds > 4 * greens { color = .red }
        else if greens > count / 10 && greens > 4 * reds { color = .green }
        else { color = nil }
        let i = height / 2 * rowBytes + width / 2 * 4
        return Paint(color: color, centerRGB: [base[i + 2], base[i + 1], base[i]],
                     redPercent: 100 * reds / count, greenPercent: 100 * greens / count)
    }

    func wait(for color: Color?, after start: UInt64 = 0, stage: String) throws -> Frame {
        condition.lock()
        defer { condition.unlock() }
        let until = Date().addingTimeInterval(start == 0 ? 10 : 3)
        while true {
            if let failure { throw failure }
            if let last, last.displayTime > start, color == nil || last.color == color { return last }
            if !condition.wait(until: until) {
                let pixels = latestPaint.map { "center RGB \($0.centerRGB), red \($0.redPercent)%, green \($0.greenPercent)%" } ?? "no pixel sample"
                throw ProbeError("\(stage): expected \(String(describing: color)), last \(String(describing: last?.color)), \(completed) complete frames, \(pixels)")
            }
        }
    }
}

private struct ListedWindow {
    let id: CGWindowID
    let frame: CGRect
}

private func frontWindow(pid: pid_t) -> ListedWindow? {
    let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    for row in rows {
        guard row[kCGWindowOwnerPID as String] as? Int32 == pid,
              row[kCGWindowLayer as String] as? Int == 0,
              let id = row[kCGWindowNumber as String] as? UInt32,
              let dictionary = row[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: dictionary),
              frame.width > 100, frame.height > 100 else { continue }
        return ListedWindow(id: id, frame: frame)
    }
    return nil
}

@MainActor
private func place(pid: pid_t, expectedID: CGWindowID?, verifyOnly: Bool) throws -> [String: Any] {
    guard AXIsProcessTrusted() else { throw ProbeError("Target-window positioning requires existing Accessibility access") }
    let app = AXUIElementCreateApplication(pid)
    let main = CGMainDisplayID(), display = CGDisplayBounds(main)
    guard let mode = CGDisplayCopyDisplayMode(main) else { throw ProbeError("Cannot read main display mode") }
    let width = min(1050, display.width - 40), height = min(708, display.height - 60)
    var size = CGSize(width: width, height: height)
    var position = CGPoint(x: floor(display.midX - width / 2), y: floor(display.midY - height / 2))
    let target = CGRect(origin: position, size: size)
    func geometry(_ front: ListedWindow) -> [String: Any]? {
        let bounds = front.frame
        guard (expectedID == nil || front.id == expectedID) && display.contains(bounds)
                && abs(bounds.minX - target.minX) <= 2 && abs(bounds.minY - target.minY) <= 2
                && abs(bounds.width - width) <= 2 && abs(bounds.height - height) <= 2 else { return nil }
        return ["windowID": front.id, "displayID": main, "x": bounds.minX, "y": bounds.minY,
                "width": bounds.width, "height": bounds.height, "displayWidth": display.width,
                "displayHeight": display.height, "displayScale": Double(mode.pixelWidth) / Double(mode.width),
                "refreshHz": mode.refreshRate]
    }
    // AX position/size writes can allocate transient IOSurfaces even when
    // reapplying the same frame. Never mutate the window before idle sampling.
    if verifyOnly {
        let front = frontWindow(pid: pid)
        guard let front, let result = geometry(front) else {
            throw ProbeError("Benchmark window moved during idle. Expected \(target), observed \(String(describing: front))")
        }
        return result
    }
    _ = NSRunningApplication(processIdentifier: pid)?.activate(options: [])
    let until = Date().addingTimeInterval(5)
    var observed: CGRect?
    var raised = false
    repeat {
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success, let value {
            if let expectedID, let front = frontWindow(pid: pid), front.id != expectedID {
                throw ProbeError("Focused benchmark window changed from \(expectedID) to \(front.id) at CG \(front.frame)")
            }
            let window = value as! AXUIElement
            // Stage Manager can keep the just-launched window in its thumbnail strip.
            if !raised && until.timeIntervalSinceNow < 3 {
                _ = NSRunningApplication(processIdentifier: pid)?.activate(options: [])
                _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                raised = true
            }
            let move = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &position)!)
            let resize = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
            guard move == .success, resize == .success else {
                throw ProbeError("Cannot position target PID \(pid), AX move \(move.rawValue) resize \(resize.rawValue)")
            }
            if let front = frontWindow(pid: pid) {
                observed = front.frame
                if let result = geometry(front) { return result }
            }
        }
        Thread.sleep(forTimeInterval: 0.05)
    } while Date() < until
    throw ProbeError("Target window did not reach main display \(main) at \(target), observed \(String(describing: observed))")
}

private struct Bounds: Encodable {
    let x, y, width, height: CGFloat

    init(_ rect: CGRect) {
        (x, y, width, height) = (rect.minX, rect.minY, rect.width, rect.height)
    }
}

private func captureBounds(pid: pid_t, id: CGWindowID, scFrame: CGRect, main: CGDirectDisplayID?) throws -> Bounds {
    let observed = frontWindow(pid: pid)
    guard let window = observed, window.id == id,
          main.map({ $0 == CGMainDisplayID() && CGDisplayBounds($0).contains(window.frame) }) ?? true else {
        throw ProbeError("Target window \(id) moved or changed; main display \(CGMainDisplayID()) \(CGDisplayBounds(CGMainDisplayID())), CG \(String(describing: observed)), SC \(scFrame)")
    }
    return Bounds(window.frame)
}

private struct Report: Encodable {
    let windowID: CGWindowID
    let displayID: CGDirectDisplayID
    let cgStart, cgEnd, scStart: Bounds
    let samplesMs: [Double]
    let p50Ms: Double
    let p95Ms: Double
}

@available(macOS 14.0, *)
private func independentCenterRGB(pid: pid_t, windowID: CGWindowID) async -> String {
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == windowID && $0.owningApplication?.processID == pid }) else {
            return "owned window is no longer visible"
        }
        let config = SCStreamConfiguration()
        config.width = 320
        config.height = max(1, Int(320 * window.frame.height / max(1, window.frame.width)))
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = false
        config.colorSpaceName = CGColorSpace.sRGB
        let shot = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: config)
        let center = CGRect(x: shot.width / 2, y: shot.height / 2, width: 1, height: 1)
        guard let pixel = shot.cropping(to: center), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return "unavailable" }
        var rgba = [UInt8](repeating: 0, count: 4)
        let read = rgba.withUnsafeMutableBytes { storage in
            guard let context = CGContext(data: storage.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        return read ? "\(Array(rgba.prefix(3))) at SC \(window.frame)" : "pixel conversion failed"
    } catch {
        return String(describing: error)
    }
}

@available(macOS 14.0, *)
private func measure(_ pid: pid_t, windowID expectedID: CGWindowID?) async throws -> Report {
    guard CGPreflightScreenCaptureAccess(), CGPreflightPostEventAccess() else {
        throw ProbeError("This harness needs existing screen-capture and event-posting access")
    }
    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    let owned = content.windows.filter { $0.owningApplication?.processID == pid && $0.windowLayer == 0 }
    let candidates = owned.filter { expectedID == nil || $0.windowID == expectedID }
    guard let window = candidates.max(by: {
        $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height
    }) else {
        let enumerated = owned.map { "\($0.windowID) \($0.frame)" }
        throw ProbeError("Target window \(String(describing: expectedID)) not found for PID \(pid), CG \(String(describing: frontWindow(pid: pid))), SC \(enumerated)")
    }
    let mainDisplay = CGMainDisplayID(), scFrame = window.frame, windowID = window.windowID
    // SCWindow is an enumerated snapshot. WindowServer's current CG bounds also identify
    // which physical display contains the target at both ends of the measurement.
    let cgStart = try captureBounds(pid: pid, id: windowID, scFrame: scFrame, main: expectedID == nil ? nil : mainDisplay)
    let configuration = SCStreamConfiguration()
    configuration.colorSpaceName = CGColorSpace.sRGB
    configuration.width = 320
    configuration.height = max(1, Int(320 * cgStart.height / max(1, cgStart.width)))
    configuration.pixelFormat = kCVPixelFormatType_32BGRA
    configuration.showsCursor = false
    configuration.ignoreShadowsSingleWindow = true
    configuration.scalesToFit = true
    configuration.minimumFrameInterval = CMTime(value: 1, timescale: 120)
    configuration.queueDepth = 3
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
            // Focus this PID's already painted terminal. A restored first responder
            // can otherwise be a tab strip or a browser control.
            let location = CGPoint(x: scFrame.midX, y: scFrame.midY)
            for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                let click = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: location, mouseButton: .left)
                click?.flags = []
                click?.postToPid(pid)
            }
            try await Task.sleep(nanoseconds: 250_000_000)
            var samples: [Double] = []
            var info = mach_timebase_info_data_t()
            mach_timebase_info(&info)
            for i in 0..<25 {
                // Vary the phase of each key press relative to the display's refresh.
                try await Task.sleep(nanoseconds: UInt64(55 + i * 17 % 43) * 1_000_000)
                let source = CGEventSource(stateID: .privateState)
                // A digit avoids starting a Pinyin composition on multilingual desktops.
                guard let down = CGEvent(keyboardEventSource: source, virtualKey: 18, keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: 18, keyDown: false) else {
                    throw ProbeError("Cannot create a key event")
                }
                var character: UniChar = 49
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
            let cgEnd = try captureBounds(pid: pid, id: windowID, scFrame: scFrame, main: expectedID == nil ? nil : mainDisplay)
            return Report(windowID: windowID, displayID: mainDisplay, cgStart: cgStart, cgEnd: cgEnd,
                          scStart: Bounds(scFrame), samplesMs: samples,
                          p50Ms: sorted[12], p95Ms: sorted[23])
        }.value
    } catch {
        try? await stream.stopCapture()
        let screenshot = await independentCenterRGB(pid: pid, windowID: windowID)
        throw ProbeError("\(error); independent screenshot center RGB \(screenshot); window \(windowID), CG now \(String(describing: frontWindow(pid: pid))), SC at enumeration \(scFrame)")
    }
    try await stream.stopCapture()
    return report
}

@main
private enum PixelProbe {
    static func main() async {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            guard let argument = args.first, let pid = Int32(argument), pid > 1 else {
                throw ProbeError("Usage: pixels <window-owner-pid> [--position [id] | --verify id | window-id]")
            }
            // A command-line process must establish its own WindowServer connection before
            // constructing a desktop-independent window filter.
            NSApplication.shared.setActivationPolicy(.prohibited)
            _ = NSScreen.screens
            let output: Data
            if args.count >= 2 && ["--position", "--verify"].contains(args[1]) {
                let id = args.count == 3 ? UInt32(args[2]) : nil
                let verify = args[1] == "--verify"
                guard (!verify && args.count == 2) || id != nil else { throw ProbeError("Invalid target window ID") }
                output = try JSONSerialization.data(withJSONObject: place(pid: pid, expectedID: id, verifyOnly: verify))
            } else {
                guard #available(macOS 14.0, *), args.count <= 2 else {
                    throw ProbeError("Window frame capture requires macOS 14 or later")
                }
                let windowID = args.count == 2 ? UInt32(args[1]) : nil
                guard args.count == 1 || windowID != nil else { throw ProbeError("Invalid target window ID") }
                let report = try await measure(pid, windowID: windowID)
                output = try JSONEncoder().encode(report)
            }
            FileHandle.standardOutput.write(output)
            print()
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }
}
