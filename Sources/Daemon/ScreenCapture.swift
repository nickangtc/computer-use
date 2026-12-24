import Foundation
import AppKit
import CoreGraphics
import ScreenCaptureKit
import Vision
import ImageIO
import UniformTypeIdentifiers

struct OCRRecord {
    let ref: String
    let text: String
    let confidence: Float
    let box: RectBox

    var json: JSONValue {
        .object([
            "ref": .string(ref),
            "text": .string(text),
            "confidence": .double(Double(confidence)),
            "box": box.json
        ])
    }
}

final class ScreenVisionEngine {
    private let lock = NSLock()
    private var ocrCache: [String: OCRRecord] = [:]

    func hasScreenCapturePermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    func requestScreenCapturePermission() {
        _ = CGRequestScreenCaptureAccess()
    }

    func lookupOCR(ref: String) -> OCRRecord? {
        lock.lock()
        defer { lock.unlock() }
        return ocrCache[ref]
    }

    func captureImage(appName: String? = nil, windowID: CGWindowID? = nil, scale: Double = 1.0) throws -> (image: CGImage, origin: CGPoint, logicalSize: CGSize) {
        guard hasScreenCapturePermission() else {
            throw NSError(domain: "CU", code: 403, userInfo: [
                NSLocalizedDescriptionKey: "Screen Recording permission not granted to ComputerUse.app. Run `cu setup --pane screen` and enable ComputerUse in System Settings -> Privacy & Security -> Screen & System Audio Recording."
            ])
        }

        let sema = DispatchSemaphore(value: 0)
        var captured: CGImage?
        var origin = CGPoint.zero
        var logicalSize = CGSize.zero
        var captureError: Error?

        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                let filter: SCContentFilter
                let width: Int
                let height: Int

                if let wid = windowID, let win = content.windows.first(where: { $0.windowID == wid }) {
                    filter = SCContentFilter(desktopIndependentWindow: win)
                    origin = win.frame.origin
                    logicalSize = win.frame.size
                    width = max(1, Int((win.frame.width * scale).rounded()))
                    height = max(1, Int((win.frame.height * scale).rounded()))
                } else if let appName = appName, !appName.isEmpty {
                    let q = appName.lowercased()
                    // Prefer the largest visible normal window (avoids small floating tooltips/help bubbles)
                    let candidates = content.windows.filter {
                        ($0.owningApplication?.applicationName.lowercased().contains(q) ?? false) &&
                        $0.frame.width > 50 && $0.frame.height > 50 && $0.windowLayer == 0
                    }
                    guard let win = candidates.max(by: { ($0.frame.width * $0.frame.height) < ($1.frame.width * $1.frame.height) }) else {
                        throw NSError(domain: "CU", code: 404, userInfo: [NSLocalizedDescriptionKey: "No visible window found for app: \(appName)"])
                    }
                    filter = SCContentFilter(desktopIndependentWindow: win)
                    origin = win.frame.origin
                    logicalSize = win.frame.size
                    width = max(1, Int((win.frame.width * scale).rounded()))
                    height = max(1, Int((win.frame.height * scale).rounded()))
                } else {
                    guard let display = content.displays.first else {
                        throw NSError(domain: "CU", code: 500, userInfo: [NSLocalizedDescriptionKey: "No display found"])
                    }
                    filter = SCContentFilter(display: display, excludingWindows: [])
                    origin = CGPoint(x: display.frame.origin.x, y: display.frame.origin.y)
                    logicalSize = CGSize(width: display.width, height: display.height)
                    width = max(1, Int((Double(display.width) * scale).rounded()))
                    height = max(1, Int((Double(display.height) * scale).rounded()))
                }

                let config = SCStreamConfiguration()
                config.width = width
                config.height = height
                config.showsCursor = false
                config.capturesAudio = false

                captured = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            } catch {
                captureError = error
            }
            sema.signal()
        }

        sema.wait()
        if let err = captureError { throw err }
        guard let img = captured else {
            throw NSError(domain: "CU", code: 500, userInfo: [NSLocalizedDescriptionKey: "Failed to capture image"])
        }
        return (img, origin, logicalSize)
    }

    func annotate(image: CGImage, origin: CGPoint, elements: [AXElementRecord]) -> CGImage {
        let w = image.width
        let h = image.height
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }

        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        // Flip to top-left coordinates to match macOS AX & screen coordinates
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx

        let font = NSFont.boldSystemFont(ofSize: 10)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white
        ]

        let maxDraw = min(elements.count, 80)
        for i in 0..<maxDraw {
            let el = elements[i]
            if !el.interactive { continue }
            let localX = el.box.x - Double(origin.x)
            let localY = el.box.y - Double(origin.y)
            // Convert top-left Y to Quartz bottom-left Y
            let quartzY = Double(h) - localY - el.box.h
            let rect = CGRect(x: localX, y: quartzY, width: el.box.w, height: el.box.h)
            if rect.maxX < 0 || rect.minX > Double(w) || rect.maxY < 0 || rect.minY > Double(h) { continue }

            ctx.setStrokeColor(CGColor(red: 0.95, green: 0.25, blue: 0.2, alpha: 0.9))
            ctx.setLineWidth(1.5)
            ctx.stroke(rect)

            let tag = el.ref.replacingOccurrences(of: "@", with: "")
            let tagStr = NSAttributedString(string: tag, attributes: attrs)
            let tagSize = tagStr.size()
            let badgeRect = CGRect(
                x: max(0, min(Double(w) - Double(tagSize.width) - 6, localX)),
                y: max(0, min(Double(h) - Double(tagSize.height) - 2, quartzY + el.box.h - Double(tagSize.height) - 2)),
                width: Double(tagSize.width) + 6,
                height: Double(tagSize.height) + 2
            )
            ctx.setFillColor(CGColor(red: 0.9, green: 0.15, blue: 0.15, alpha: 0.92))
            ctx.fill(badgeRect)
            tagStr.draw(at: CGPoint(x: badgeRect.origin.x + 3, y: badgeRect.origin.y + 1))
        }

        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage() ?? image
    }

    func savePNG(_ image: CGImage, to path: String) throws {
        let url = URL(fileURLWithPath: path)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "CU", code: 500, userInfo: [NSLocalizedDescriptionKey: "Could not create PNG destination at \(path)"])
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "CU", code: 500, userInfo: [NSLocalizedDescriptionKey: "Failed to write PNG to \(path)"])
        }
    }

    func runOCR(appName: String? = nil, windowID: CGWindowID? = nil, findQuery: String? = nil) throws -> [OCRRecord] {
        // Capture at 2x for sharper Vision OCR accuracy, map back to logical screen coords
        let (img, origin, logicalSize) = try captureImage(appName: appName, windowID: windowID, scale: 2.0)

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cgImage: img, options: [:])
        try handler.perform([request])

        let observations = request.results ?? []
        let filterLower = findQuery?.lowercased()
        var records: [OCRRecord] = []

        // Sort top-to-bottom, left-to-right
        let sorted = observations.sorted { a, b in
            let ay = 1.0 - a.boundingBox.midY
            let by = 1.0 - b.boundingBox.midY
            if abs(ay - by) > 0.015 { return ay < by }
            return a.boundingBox.minX < b.boundingBox.minX
        }

        for obs in sorted {
            guard let top = obs.topCandidates(1).first else { continue }
            let text = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            if let fl = filterLower, !fl.isEmpty, !text.lowercased().contains(fl) { continue }

            // Vision boundingBox is normalized [0..1] with origin at bottom-left
            let bb = obs.boundingBox
            let x = Double(origin.x) + Double(bb.minX) * Double(logicalSize.width)
            let y = Double(origin.y) + (1.0 - Double(bb.maxY)) * Double(logicalSize.height)
            let w = Double(bb.width) * Double(logicalSize.width)
            let h = Double(bb.height) * Double(logicalSize.height)

            let ref = "@t\(records.count + 1)"
            records.append(OCRRecord(
                ref: ref,
                text: text,
                confidence: top.confidence,
                box: RectBox(x: x, y: y, w: w, h: h)
            ))
        }

        lock.lock()
        ocrCache.removeAll()
        for r in records {
            ocrCache[r.ref] = r
        }
        lock.unlock()

        return records
    }
}
