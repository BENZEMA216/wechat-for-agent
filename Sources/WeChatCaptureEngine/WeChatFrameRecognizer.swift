import CoreGraphics
import CryptoKit
import Foundation
import ScreenCaptureKit
import Vision
import WeChatForAgentCore

public struct RecognizedChatFrame: Sendable {
    public let title: String
    public let isGroup: Bool
    public let bubbles: [CapturedBubble]
    public let paneLeft: Double
    public let inputFloor: Double
    public let frameHash: String
}

/// Pure in-memory Apple Vision + ScreenCaptureKit recognizer for macOS WeChat 4.x chat windows.
/// Preserves green/white bubble side detection, group sender labels, centered time dividers,
/// and viewport edge clipping metadata for `TimelineStitcher`. Zero screenshots ever touch disk.
public final class WeChatFrameRecognizer {
    private static let chromeExact: Set<String> = [
        "微信", "WeChat", "搜索", "Search", "聊天", "通讯录", "收藏", "朋友圈", "视频号",
        "看一看", "搜一搜", "小程序", "发送", "Send", "表情", "发送文件", "截图", "聊天记录",
        "语音通话", "视频通话", "置顶", "更多", "折叠置顶聊天", "以下为新消息", "查看更多消息", "...", "···",
    ]
    private static let timeDividerPattern = #"^(?:昨天|今天|前天|星期[一二三四五六日天]|周[一二三四五六日天]|\d{4}[年/-]\d{1,2}[月/-]\d{1,2}日?|\d{1,2}月\d{1,2}日)?\s*(?:上午|下午|晚上|凌晨|中午)?\s*\d{1,2}:\d{2}$"#

    public struct ObsItem: Sendable {
        public var text: String
        public var x: Double
        public var y: Double
        public var w: Double
        public var h: Double
        public var confidence: Float
        public var isGreen: Bool

        public func cleaned(header: Bool = false) -> ObsItem? {
            guard confidence >= (header ? 0.35 : 0.30) else { return nil }
            var item = self
            item.text = TextSanitizer.sanitize(text, as: header ? .ocrTitle : .ocr)
            guard item.text.unicodeScalars.count > 3 || confidence >= 0.50 else { return nil }
            let memberCount = header && item.text.range(of: #"^[（(]\d+[）)]$"#, options: .regularExpression) != nil
            guard memberCount || OCRQuality.accepts(item.text, title: header) else { return nil }
            return item
        }
    }

    public struct RGBABuffer {
        public let width: Int
        public let height: Int
        public let bytes: [UInt8]
        public let area: CGRect

        public init?(cgImage: CGImage, area: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) {
            let w = cgImage.width
            let h = cgImage.height
            guard w > 0, h > 0 else { return nil }
            var buf = [UInt8](repeating: 0, count: w * h * 4)
            let cs = CGColorSpaceCreateDeviceRGB()
            let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            guard let ctx = CGContext(
                data: &buf, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w * 4, space: cs, bitmapInfo: info
            ) else { return nil }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            self.width = w
            self.height = h
            self.bytes = buf
            self.area = area
        }

        @inline(__always)
        private static func isGreenPixel(r: Int, g: Int, b: Int) -> Bool {
            g >= 115 && (g - r) >= 24 && (g - b) >= 18
        }

        public func isGreenBubble(bbox: CGRect) -> Bool {
            let leftPx = Int(bbox.minX * Double(width))
            let rightPx = Int(bbox.maxX * Double(width))
            let topPx = Int((1.0 - bbox.maxY) * Double(height))
            let botPx = Int((1.0 - bbox.minY) * Double(height))
            let midX = (leftPx + rightPx) / 2
            let midY = (topPx + botPx) / 2
            let padX = max(4, min(14, width / 140))
            let padY = max(3, min(10, height / 140))
            let probes = [
                (leftPx - padX, midY), (rightPx + padX, midY),
                (midX, topPx - padY), (midX, botPx + padY),
                (leftPx + 2, topPx - padY), (rightPx - 2, botPx + padY),
            ]
            var hits = 0
            for (px, py) in probes {
                guard px >= 0, px < width, py >= 0, py < height else { continue }
                let idx = (py * width + px) * 4
                if Self.isGreenPixel(r: Int(bytes[idx]), g: Int(bytes[idx + 1]), b: Int(bytes[idx + 2])) {
                    hits += 1
                }
            }
            return hits >= 2
        }

        private func peerBubbleFillLuma(bbox: CGRect) -> Int? {
            guard area.width > 0, area.height > 0 else { return nil }
            let localMinX = (bbox.minX - area.minX) / area.width
            let localMaxX = (bbox.maxX - area.minX) / area.width
            let localMinY = (bbox.minY - area.minY) / area.height
            let localMaxY = (bbox.maxY - area.minY) / area.height
            let leftPx = Int(localMinX * Double(width))
            let rightPx = Int(localMaxX * Double(width))
            let topPx = Int((1.0 - localMaxY) * Double(height))
            let botPx = Int((1.0 - localMinY) * Double(height))
            let midX = (leftPx + rightPx) / 2
            let midY = (topPx + botPx) / 2
            let padX = max(3, min(8, width / 180))
            let padY = max(2, min(6, height / 200))
            let probes = [
                (leftPx - padX, midY), (rightPx + padX, midY),
                (midX, topPx - padY), (midX, botPx + padY),
                (leftPx + 2, topPx - padY), (rightPx - 2, botPx + padY),
            ]
            var lumas: [Int] = []
            for (px, py) in probes {
                guard px >= 0, px < width, py >= 0, py < height else { continue }
                let idx = (py * width + px) * 4
                let r = Int(bytes[idx]), g = Int(bytes[idx + 1]), b = Int(bytes[idx + 2])
                if max(r, max(g, b)) - min(r, min(g, b)) <= 14 {
                    lumas.append((r + g + b) / 3)
                }
            }
            guard !lumas.isEmpty else { return nil }
            lumas.sort()
            return lumas[lumas.count / 2]
        }

        public func hasBubbleGap(prevBox: CGRect, nextBox: CGRect, isGreen: Bool) -> Bool {
            guard area.width > 0, area.height > 0 else { return false }
            let overlapLo = max(prevBox.minX, nextBox.minX)
            let overlapHi = min(prevBox.maxX, nextBox.maxX)
            let xLo = overlapHi > overlapLo ? overlapLo : nextBox.minX
            let xHi = overlapHi > overlapLo ? overlapHi : nextBox.maxX
            guard xHi > xLo else { return true }

            let localYTop = (prevBox.minY - area.minY) / area.height
            let localYBot = (nextBox.maxY - area.minY) / area.height
            let rawStart = max(0, min(height - 1, Int((1.0 - localYTop) * Double(height))))
            let rawEnd = max(0, min(height - 1, Int((1.0 - localYBot) * Double(height))))
            let pyStart = rawEnd - rawStart >= 5 ? rawStart + 1 : rawStart
            let pyEnd = rawEnd - rawStart >= 5 ? rawEnd - 1 : rawEnd
            let minBgRows = max(3, height / 250)
            guard pyEnd - pyStart + 1 >= minBgRows else { return false }

            let localXLo = (xLo - area.minX) / area.width
            let localXHi = (xHi - area.minX) / area.width
            let pxLo = max(0, min(width - 1, Int(localXLo * Double(width))))
            let pxHi = max(0, min(width - 1, Int(localXHi * Double(width))))
            guard pxHi > pxLo else { return false }

            let sampleCount = 7
            let span = pxHi - pxLo
            let inset = min(4, span / 8)
            let colStart = pxLo + inset
            let colEnd = max(colStart, pxHi - inset)
            let cols: [Int] = (0..<sampleCount).map { i in
                colStart + (colEnd - colStart) * i / max(1, sampleCount - 1)
            }

            if isGreen {
                var consecutiveBgRows = 0
                for py in pyStart...pyEnd {
                    var greenHits = 0
                    for px in cols {
                        let idx = (py * width + px) * 4
                        if Self.isGreenPixel(r: Int(bytes[idx]), g: Int(bytes[idx + 1]), b: Int(bytes[idx + 2])) {
                            greenHits += 1
                        }
                    }
                    if greenHits <= 1 {
                        consecutiveBgRows += 1
                        if consecutiveBgRows >= minBgRows { return true }
                    } else {
                        consecutiveBgRows = 0
                    }
                }
                return false
            }

            guard let fillLuma = peerBubbleFillLuma(bbox: prevBox) else { return false }
            let isLightBubble = fillLuma >= 252
            let isDarkBubble = fillLuma >= 34 && fillLuma <= 95
            guard isLightBubble || isDarkBubble else { return false }

            var consecutiveBgRows = 0
            for py in pyStart...pyEnd {
                var bgHits = 0
                for px in cols {
                    let idx = (py * width + px) * 4
                    let r = Int(bytes[idx]), g = Int(bytes[idx + 1]), b = Int(bytes[idx + 2])
                    let luma = (r + g + b) / 3
                    let chroma = max(r, max(g, b)) - min(r, min(g, b))
                    if isLightBubble {
                        if (chroma <= 14 && luma >= 180 && luma <= fillLuma - 4) || (chroma > 18 && luma >= 100) {
                            bgHits += 1
                        }
                    } else {
                        if (chroma <= 14 && luma <= fillLuma - 6) || (chroma > 18 && luma <= 120) {
                            bgHits += 1
                        }
                    }
                }
                if bgHits >= sampleCount - 1 {
                    consecutiveBgRows += 1
                    if consecutiveBgRows >= minBgRows { return true }
                } else {
                    consecutiveBgRows = 0
                }
            }
            return false
        }
    }

    public init() {}

    /// Captures a single in-memory frame of the target WeChat window using ScreenCaptureKit.
    public func captureWindowImage(windowID: CGWindowID) async throws -> (image: CGImage, windowFrame: CGRect, windowTitle: String)? {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let win = content.windows.first(where: { $0.windowID == windowID }),
              win.windowLayer == 0, win.isOnScreen,
              win.frame.width >= 320, win.frame.height >= 320 else {
            return nil
        }

        let filter = SCContentFilter(desktopIndependentWindow: win)
        let cfg = SCStreamConfiguration()
        cfg.width = max(1, Int(win.frame.width) * 2)
        cfg.height = max(1, Int(win.frame.height) * 2)
        cfg.showsCursor = false
        cfg.ignoreShadowsSingleWindow = true

        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        let title = (win.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return (image, win.frame, title)
    }

    /// Computes geometry + pixel hash for fast unchanged-frame detection without running Vision OCR.
    public func inspectGeometryAndHash(
        cgImage: CGImage,
        windowFrameWidth: CGFloat,
        windowTitle: String
    ) -> (paneLeft: Double, inputFloor: Double, frameHash: String) {
        let genericTitle = windowTitle.isEmpty || windowTitle == "微信" || windowTitle.lowercased() == "wechat"
        let hasSidebar = genericTitle || windowFrameWidth >= 680
        let paneLeft = detectPaneLeft(cgImage: cgImage, hasSidebar: hasSidebar)
        let floor = inputBoundary(cgImage: cgImage, paneLeft: paneLeft)
        let hash = computeFrameHash(cgImage: cgImage, paneLeft: paneLeft, heightRatio: 1.0 - floor)
        return (paneLeft, floor, hash)
    }

    /// Runs Vision OCR on an in-memory CGImage and extracts structured chat bubbles with time dividers.
    public func recognizeFrame(
        cgImage: CGImage,
        paneLeft: Double,
        inputFloor: Double,
        frameHash: String,
        windowTitleHint: String? = nil,
        fallbackSessionTitle: String? = nil
    ) throws -> RecognizedChatFrame? {
        let rawHeader = try detectHeaderTitle(cgImage: cgImage, paneLeft: paneLeft)
        let titleCandidate = rawHeader ?? windowTitleHint ?? fallbackSessionTitle
        guard let selectedRaw = titleCandidate else { return nil }
        let sanitizedRaw = TextSanitizer.singleLine(TextSanitizer.sanitize(selectedRaw, as: .ocrTitle))
        let displayTitle = TextSanitizer.displayTitle(sanitizedRaw)
        guard !displayTitle.isEmpty,
              TextSanitizer.isPlausibleChatTitle(sanitizedRaw, fromOCR: rawHeader != nil) || fallbackSessionTitle != nil else {
            return nil
        }
        let isGroup = sanitizedRaw.range(of: #"[（(]\d+[）)]$"#, options: .regularExpression) != nil

        let area = CGRect(x: paneLeft, y: inputFloor, width: 1.0 - paneLeft, height: 0.875 - inputFloor)
        let (obs, rgba) = try runVisionOCRWithBuffer(on: cgImage, probeGreen: true, region: area)
        let bubbles = buildBubbles(
            observations: obs,
            paneLeft: paneLeft,
            inputFloor: inputFloor,
            isGroup: isGroup,
            rgba: rgba
        )
        guard !bubbles.isEmpty else { return nil }

        return RecognizedChatFrame(
            title: displayTitle,
            isGroup: isGroup,
            bubbles: bubbles,
            paneLeft: paneLeft,
            inputFloor: inputFloor,
            frameHash: frameHash
        )
    }

    // MARK: - Layout Detection

    private func estimatePaneLeft(width: Int, hasSidebar: Bool) -> Double {
        guard hasSidebar else { return 0.02 }
        let logicalW = width >= 1800 ? Double(width) / 2.0 : Double(width)
        return min(0.38, max(0.22, 325.0 / max(1.0, logicalW)))
    }

    public func detectPaneLeft(cgImage: CGImage, hasSidebar: Bool) -> Double {
        let fallback = estimatePaneLeft(width: cgImage.width, hasSidebar: hasSidebar)
        guard hasSidebar, cgImage.width >= 600, cgImage.height >= 400 else { return fallback }
        let sampleW = 320
        let sampleH = 120
        var gray = [UInt8](repeating: 0, count: sampleW * sampleH)
        let cs = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &gray, width: sampleW, height: sampleH, bitsPerComponent: 8,
            bytesPerRow: sampleW, space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return fallback }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))

        let xMin = Int(Double(sampleW) * 0.22)
        let xMax = Int(Double(sampleW) * 0.44)
        let yStart = Int(Double(sampleH) * 0.16)
        let yEnd = Int(Double(sampleH) * 0.78)
        let rowCount = max(1, yEnd - yStart)

        var bestX = -1
        var bestScore = 0.0
        for x in xMin...xMax {
            var edgeHits = 0
            var lumSum = 0
            var lumSqSum = 0
            for y in yStart..<yEnd {
                let c = Int(gray[y * sampleW + x])
                let l = Int(gray[y * sampleW + max(0, x - 2)])
                let r = Int(gray[y * sampleW + min(sampleW - 1, x + 2)])
                if abs(c - l) >= 5 || abs(c - r) >= 5 || abs(l - r) >= 6 {
                    edgeHits += 1
                }
                lumSum += c
                lumSqSum += c * c
            }
            let edgeRatio = Double(edgeHits) / Double(rowCount)
            if edgeRatio < 0.72 { continue }
            let mean = Double(lumSum) / Double(rowCount)
            let variance = max(0.0, Double(lumSqSum) / Double(rowCount) - mean * mean)
            if variance <= 90.0 {
                let score = edgeRatio * 100.0 - variance * 0.25
                if score > bestScore {
                    bestScore = score
                    bestX = x
                }
            }
        }
        guard bestX > 0 else { return fallback }
        return min(0.45, max(0.20, Double(bestX) / Double(sampleW) + 0.006))
    }

    public func inputBoundary(cgImage: CGImage, paneLeft: Double) -> Double {
        let width = 160
        let height = min(1200, cgImage.height)
        let fallback = 0.20
        guard height >= 100, let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ), let pixels = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return fallback }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        let start = Int((paneLeft + 0.03) * Double(width))
        let end = width - 4
        guard start < end else { return fallback }
        for row in (height * 35 / 100)...(height * 81 / 100) {
            var changes = 0
            for col in start..<end {
                let pos = row * width + col
                let above = Int(pixels[pos - width * 2])
                let below = Int(pixels[pos + width * 2])
                let here = Int(pixels[pos])
                if abs(here - above) >= 6 || abs(here - below) >= 6 { changes += 1 }
            }
            if changes * 10 >= (end - start) * 9 {
                return max(fallback, 1.0 - Double(row) / Double(height) + 0.005)
            }
        }
        return fallback
    }

    public func computeFrameHash(cgImage: CGImage, paneLeft: Double, heightRatio: Double = 0.80) -> String {
        let x = Int(Double(cgImage.width) * paneLeft)
        let w = cgImage.width - x
        let h = Int(Double(cgImage.height) * heightRatio)
        guard w > 0, h > 0, w <= 16384, h <= 16384,
              let target = cgImage.cropping(to: CGRect(x: x, y: 0, width: w, height: h)),
              let ctx = CGContext(
                  data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
              ),
              let bytes = ctx.data else {
            return ""
        }
        ctx.draw(target, in: CGRect(x: 0, y: 0, width: w, height: h))
        let digest = withExtendedLifetime(ctx) {
            SHA256.hash(data: UnsafeRawBufferPointer(start: bytes, count: w * h))
        }
        return "\(x):\(w):\(h):" + digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Vision OCR & Bubble Assembly

    private func runVisionOCRWithBuffer(
        on cgImage: CGImage,
        probeGreen: Bool,
        region: CGRect? = nil
    ) throws -> ([ObsItem], RGBABuffer?) {
        let source: CGImage
        let area: CGRect
        if let region {
            let w = CGFloat(cgImage.width)
            let h = CGFloat(cgImage.height)
            let rect = CGRect(
                x: ceil(region.minX * w),
                y: ceil((1.0 - region.maxY) * h),
                width: floor(region.maxX * w) - ceil(region.minX * w),
                height: floor((1.0 - region.minY) * h) - ceil((1.0 - region.maxY) * h)
            )
            guard !rect.isEmpty, rect.minX >= 0, rect.minY >= 0, rect.maxX <= w, rect.maxY <= h,
                  let crop = cgImage.cropping(to: rect) else {
                return ([], nil)
            }
            source = crop
            area = CGRect(x: rect.minX / w, y: 1.0 - rect.maxY / h, width: rect.width / w, height: rect.height / h)
        } else {
            source = cgImage
            area = CGRect(x: 0, y: 0, width: 1, height: 1)
        }

        let rgba = probeGreen ? RGBABuffer(cgImage: source, area: area) : nil
        var out: [ObsItem] = []
        var errOut: Error?
        let req = VNRecognizeTextRequest { r, e in
            if let e { errOut = e; return }
            guard let results = r.results as? [VNRecognizedTextObservation] else { return }
            for o in results {
                guard let top = o.topCandidates(1).first else { continue }
                let txt = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
                if txt.isEmpty { continue }
                let local = o.boundingBox
                let box = CGRect(
                    x: area.minX + local.minX * area.width,
                    y: area.minY + local.minY * area.height,
                    width: local.width * area.width,
                    height: local.height * area.height
                )
                out.append(ObsItem(
                    text: txt,
                    x: Double(box.origin.x),
                    y: Double(box.origin.y),
                    w: Double(box.size.width),
                    h: Double(box.size.height),
                    confidence: top.confidence,
                    isGreen: rgba?.isGreenBubble(bbox: local) ?? false
                ))
            }
        }
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        req.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: source, options: [:])
        try handler.perform([req])
        if let errOut { throw errOut }
        return (out, rgba)
    }

    private func detectHeaderTitle(cgImage: CGImage, paneLeft: Double) throws -> String? {
        let paneW = max(0.2, 1.0 - paneLeft)
        let rect = CGRect(
            x: Int(Double(cgImage.width) * paneLeft),
            y: 0,
            width: max(1, Int(Double(cgImage.width) * paneW * 0.72)),
            height: max(1, Int(Double(cgImage.height) * 0.125))
        )
        guard let cropped = cgImage.cropping(to: rect) else { return nil }
        let (obs, _) = try runVisionOCRWithBuffer(on: cropped, probeGreen: false)
        let candidates = obs
            .filter { $0.x <= 0.72 && !Self.chromeExact.contains($0.text) }
            .sorted { ($0.x, -$0.y) < ($1.x, -$1.y) }

        var groups: [[ObsItem]] = []
        for item in candidates {
            if let prev = groups.last?.last,
               abs(prev.y - item.y) <= 0.12,
               item.x - (prev.x + prev.w) <= 0.06 {
                groups[groups.count - 1].append(item)
            } else {
                groups.append([item])
            }
        }

        for group in groups {
            guard let first = group.first, first.x <= 0.30 else { continue }
            let fragments = group.compactMap { $0.cleaned(header: true)?.text }
            guard fragments.count == group.count,
                  TextSanitizer.isPlausibleChatTitle(fragments.joined(separator: " "), fromOCR: true) else {
                continue
            }
            return group.map(\.text).joined(separator: " ")
        }
        return nil
    }

    public func buildBubbles(
        observations: [ObsItem],
        paneLeft: Double,
        inputFloor: Double,
        isGroup: Bool,
        rgba: RGBABuffer?
    ) -> [CapturedBubble] {
        let paneWidth = max(0.2, 1.0 - paneLeft)
        let eps = 1e-4
        var chatObs = observations.compactMap { raw -> ObsItem? in
            if raw.x < paneLeft - eps || raw.x + raw.w > 1.0 + eps { return nil }
            if raw.y < inputFloor - eps || raw.y + raw.h > 0.875 + eps { return nil }
            return raw.cleaned()
        }
        chatObs.sort { (-($0.y * 1000).rounded(), $0.x) < (-($1.y * 1000).rounded(), $1.x) }

        // Merge horizontal fragments on the same visual line
        var lines: [ObsItem] = []
        for ob in chatObs {
            if var prev = lines.last,
               abs(prev.y - ob.y) <= 0.012,
               ob.x >= prev.x,
               (ob.x - (prev.x + prev.w)) <= 0.08,
               prev.isGreen == ob.isGreen
            {
                prev.text = "\(prev.text) \(ob.text)".trimmingCharacters(in: .whitespaces)
                prev.w = max(prev.w, (ob.x + ob.w) - prev.x)
                prev.h = max(prev.h, ob.h)
                lines[lines.count - 1] = prev
            } else {
                lines.append(ob)
            }
        }

        struct WorkingBubble {
            var side: BubbleSide
            var senderLabel: String?
            var lines: [String]
            var yTop: Double
            var yBottom: Double
            var lastBox: CGRect
            var isGreen: Bool
            var maxRelWidth: Double
            var timeLabel: String?
        }

        var working: [WorkingBubble] = []
        var pendingSender: (String, Double)? = nil
        var currentTimeDivider: String? = nil
        var sawTimeDivider = false
        let puncChars = CharacterSet(charactersIn: "。？！?!，,")

        for ln in lines {
            let txt = ln.text
            guard OCRQuality.accepts(txt) else { continue }
            let marker = TextSanitizer.uiMarker(txt)
            if marker.hasPrefix("[草稿]") { continue }
            if Self.chromeExact.contains(marker) || TextSanitizer.noiseMessageExact.contains(marker) { continue }

            let relLeft = (ln.x - paneLeft) / paneWidth
            let relRight = (ln.x + ln.w - paneLeft) / paneWidth
            let relCenter = (relLeft + relRight) / 2.0
            let relWidth = ln.w / paneWidth

            // Preserve WeChat centered timestamp dividers instead of discarding them!
            if relCenter >= 0.28 && relCenter <= 0.74 && relWidth <= 0.45,
               txt.range(of: Self.timeDividerPattern, options: .regularExpression) != nil
            {
                sawTimeDivider = true
                currentTimeDivider = TextSanitizer.singleLine(txt)
                pendingSender = nil
                continue
            }

            let side: BubbleSide = (ln.isGreen || (relRight >= 0.80 && relLeft >= 0.30)) ? .selfUser : .peer

            if side == .peer && isGroup && relLeft <= 0.20 && txt.count <= 18
                && txt.rangeOfCharacter(from: puncChars) == nil && !txt.contains("http")
                && pendingSender == nil
                && (working.isEmpty || working.last!.side != .peer || (working.last!.yBottom - (ln.y + ln.h)) > max(0.032, ln.h * 1.9))
            {
                pendingSender = (TextSanitizer.singleLine(txt), ln.y)
                continue
            }

            let yTop = ln.y + ln.h
            let maxGap = max(0.026, ln.h * 1.65)
            let lineBox = CGRect(x: ln.x, y: ln.y, width: ln.w, height: ln.h)

            if var prev = working.last, prev.side == side, prev.isGreen == ln.isGreen,
               prev.timeLabel == currentTimeDivider,
               pendingSender == nil,
               (prev.yBottom - yTop) >= 0.0,
               (prev.yBottom - yTop) <= maxGap,
               !(rgba?.hasBubbleGap(prevBox: prev.lastBox, nextBox: lineBox, isGreen: ln.isGreen) ?? false)
            {
                prev.lines.append(txt)
                prev.yBottom = min(prev.yBottom, ln.y)
                prev.lastBox = lineBox
                prev.maxRelWidth = max(prev.maxRelWidth, relWidth)
                working[working.count - 1] = prev
            } else {
                var senderLbl: String? = nil
                if let p = pendingSender {
                    if side == .peer && (p.1 - yTop) <= 0.055 {
                        senderLbl = p.0
                    } else {
                        // Flush buffered peer text BEFORE appending the next bubble (including `.selfUser`) to preserve order!
                        let pBox = CGRect(x: paneLeft, y: p.1, width: paneWidth * 0.25, height: 0.02)
                        working.append(WorkingBubble(
                            side: .peer, senderLabel: nil, lines: [p.0],
                            yTop: p.1 + 0.02, yBottom: p.1, lastBox: pBox,
                            isGreen: false, maxRelWidth: 0.25, timeLabel: currentTimeDivider
                        ))
                    }
                    pendingSender = nil
                }
                working.append(WorkingBubble(
                    side: side, senderLabel: senderLbl, lines: [txt],
                    yTop: yTop, yBottom: ln.y, lastBox: lineBox,
                    isGreen: ln.isGreen, maxRelWidth: relWidth, timeLabel: currentTimeDivider
                ))
            }
        }

        if let p = pendingSender {
            let pBox = CGRect(x: paneLeft, y: p.1, width: paneWidth * 0.25, height: 0.02)
            working.append(WorkingBubble(
                side: .peer, senderLabel: nil, lines: [p.0],
                yTop: p.1 + 0.02, yBottom: p.1, lastBox: pBox,
                isGreen: false, maxRelWidth: 0.25, timeLabel: currentTimeDivider
            ))
        }

        guard !working.isEmpty else { return [] }

        // Sanity guard against full-width non-chat pages
        let greenCount = working.filter(\.isGreen).count
        let selfCount = working.filter { $0.side == .selfUser }.count
        if greenCount == 0 && !sawTimeDivider && selfCount == 0 && working.count >= 4 {
            let avgRelW = working.reduce(0.0) { $0 + $1.maxRelWidth } / Double(working.count)
            if avgRelW > 0.65 {
                return []
            }
        }

        let topClipThreshold = 0.875 - 0.022
        let bottomClipThreshold = inputFloor + 0.022

        return working.compactMap { b in
            let body = b.lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty, !TextSanitizer.isSystemOrStickerNoise(body), OCRQuality.accepts(body) else {
                return nil
            }
            return CapturedBubble(
                side: b.side,
                senderLabel: b.senderLabel,
                text: body,
                timeLabel: b.timeLabel,
                isGreen: b.isGreen,
                isTopClipped: b.yTop >= topClipThreshold,
                isBottomClipped: b.yBottom <= bottomClipThreshold
            )
        }
    }
}
