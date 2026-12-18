import CoreGraphics
import Foundation
import ZeusCore
import ZeusDesktop

public struct GroundedROIPoint: Sendable, Equatable {
    public let logicalPoint: CGPoint
    public let normX: Double
    public let normY: Double
    public let modelUsed: String
    public let latencyMs: Double

    public init(
        logicalPoint: CGPoint,
        normX: Double,
        normY: Double,
        modelUsed: String,
        latencyMs: Double
    ) {
        self.logicalPoint = logicalPoint
        self.normX = normX
        self.normY = normY
        self.modelUsed = modelUsed
        self.latencyMs = latencyMs
    }
}

/// Apple Silicon local visual grounder adapted from DeskDive's ROI `norm1000` grounder,
/// routing ambiguous `.query` fallbacks to a local Ollama/OpenAI-compatible VLM (`qwen3-vl:8b-instruct`).
public enum LocalROIGrounder {
    public static func remapROIPoint(
        roiNormX: Double,
        roiNormY: Double,
        roi: Box2D?,
        geometry: DisplayGeometry
    ) -> (logicalPoint: CGPoint, fullNormX: Double, fullNormY: Double) {
        let leftNorm: Double
        let topNorm: Double
        let spanW: Double
        let spanH: Double
        if let roi {
            let scale = roi.unit == .unit01 ? 1000.0 : 1.0
            leftNorm = min(1000.0, max(0.0, roi.xmin * scale))
            topNorm = min(1000.0, max(0.0, roi.ymin * scale))
            let rightNorm = min(1000.0, max(leftNorm + 1.0, roi.xmax * scale))
            let bottomNorm = min(1000.0, max(topNorm + 1.0, roi.ymax * scale))
            spanW = rightNorm - leftNorm
            spanH = bottomNorm - topNorm
        } else {
            leftNorm = 0.0
            topNorm = 0.0
            spanW = 1000.0
            spanH = 1000.0
        }

        let clampedROI_X = min(1000.0, max(0.0, roiNormX))
        let clampedROI_Y = min(1000.0, max(0.0, roiNormY))
        let fullNormX = min(1000.0, max(0.0, leftNorm + (clampedROI_X / 1000.0) * spanW))
        let fullNormY = min(1000.0, max(0.0, topNorm + (clampedROI_Y / 1000.0) * spanH))

        let width = max(1.0, geometry.logicalWidth)
        let height = max(1.0, geometry.logicalHeight)
        let logicalX = geometry.logicalOriginX + (fullNormX / 1000.0) * width
        let logicalY = geometry.logicalOriginY + (fullNormY / 1000.0) * height
        return (CGPoint(x: logicalX, y: logicalY), fullNormX, fullNormY)
    }

    public static func parseGroundingJSON(_ rawText: String) -> (x: Double, y: Double)? {
        let cleaned = stripReasoningAndFences(rawText)
        guard let jsonString = extractFirstJSONObject(in: cleaned),
              let data = jsonString.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        if let found = dict["found"] as? Bool, !found {
            return nil
        }

        let x: Double?
        let y: Double?
        if let pointDict = dict["point"] as? [String: Any] {
            x = (pointDict["x"] as? NSNumber)?.doubleValue
            y = (pointDict["y"] as? NSNumber)?.doubleValue
        } else if let pointArray = dict["point"] as? [Any], pointArray.count >= 2 {
            x = (pointArray[0] as? NSNumber)?.doubleValue
            y = (pointArray[1] as? NSNumber)?.doubleValue
        } else {
            x = (dict["x"] as? NSNumber)?.doubleValue
            y = (dict["y"] as? NSNumber)?.doubleValue
        }

        guard let validX = x, let validY = y,
              validX.isFinite, validY.isFinite,
              (0.0...1000.0).contains(validX),
              (0.0...1000.0).contains(validY) else {
            return nil
        }
        return (validX, validY)
    }

    public static func ollamaNativeBaseURL(from baseURL: String) -> String {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if trimmed.lowercased().hasSuffix("/v1") {
            trimmed.removeLast(3)
        }
        return trimmed.isEmpty ? "http://127.0.0.1:11434" : trimmed
    }

    private static func normalizeOllamaModelTag(_ name: String) -> String {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.hasSuffix(":latest") {
            return String(lower.dropLast(":latest".count))
        }
        return lower
    }

    public static func isModelWarm(
        model: String = "qwen3-vl:8b-instruct",
        baseURL: String = "http://127.0.0.1:11434/v1",
        timeoutSeconds: Double = 1.5,
        session: URLSession = WarmHTTPTransport.shared
    ) async -> Bool {
        let target = normalizeOllamaModelTag(model)
        guard !target.isEmpty else { return false }
        let nativeBase = ollamaNativeBaseURL(from: baseURL)
        guard let url = URL(string: "\(nativeBase)/api/ps") else { return false }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = max(0.3, timeoutSeconds)

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let models = json["models"] as? [[String: Any]] else {
                return false
            }
            for entry in models {
                for key in ["name", "model"] {
                    if let candidate = entry[key] as? String,
                       normalizeOllamaModelTag(candidate) == target {
                        return true
                    }
                }
            }
            return false
        } catch {
            return false
        }
    }

    public static func warmup(
        model: String = "qwen3-vl:8b-instruct",
        baseURL: String = "http://127.0.0.1:11434/v1",
        keepAlive: String = "10m",
        timeoutSeconds: Double = 45.0,
        session: URLSession = WarmHTTPTransport.shared
    ) async -> Bool {
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else { return false }
        let nativeBase = ollamaNativeBaseURL(from: baseURL)
        guard let url = URL(string: "\(nativeBase)/api/generate") else { return false }

        let payload: [String: Any] = [
            "model": trimmedModel,
            "prompt": "",
            "keep_alive": keepAlive,
            "stream": false,
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return false }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = max(1.0, timeoutSeconds)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        do {
            let (_, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else { return false }
            return (200...299).contains(http.statusCode)
        } catch {
            return false
        }
    }

    public static func ground(
        query: String,
        in cgImage: CGImage,
        geometry: DisplayGeometry,
        roi: Box2D? = nil,
        baseURL: String = "http://127.0.0.1:11434/v1",
        model: String = "qwen3-vl:8b-instruct",
        timeoutSeconds: Double = 8.0,
        session: URLSession = WarmHTTPTransport.shared,
        skipIfCold: Bool = false
    ) async -> GroundedROIPoint? {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { return nil }

        if skipIfCold {
            let warm = await isModelWarm(model: model, baseURL: baseURL, session: session)
            if !warm {
                Task.detached(priority: .utility) {
                    _ = await LocalROIGrounder.warmup(
                        model: model,
                        baseURL: baseURL,
                        keepAlive: "10m",
                        session: session
                    )
                }
                return nil
            }
        }

        let targetImage: CGImage
        if let roi, let cropped = cropImage(cgImage, to: roi) {
            targetImage = cropped
        } else {
            targetImage = cgImage
        }

        let scaled = downscaleIfNeeded(targetImage, maxLongEdge: 1024)
        guard let jpegData = try? ScreenCaptureUtilities.encodeJPEG(scaled, compressionQuality: 0.72) else {
            return nil
        }

        let cleanBase = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        guard let url = URL(string: "\(cleanBase)/chat/completions") else {
            return nil
        }

        let prompt = """
        Locate the UI control or visual target described as: "\(trimmedQuery)".
        Respond ONLY with a single JSON object (no markdown fences or prose):
        If clearly visible: {"x": <0..1000>, "y": <0..1000>, "found": true}
        If not visible: {"found": false}
        Coordinates use normalized 0..1000 where (0, 0) is top-left and (1000, 1000) is bottom-right.
        """

        let payload: [String: Any] = [
            "model": model,
            "temperature": 0.0,
            "max_tokens": 96,
            "stream": false,
            "think": false,
            "messages": [[
                "role": "user",
                "content": [
                    ["type": "text", "text": prompt],
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(jpegData.base64EncodedString())", "detail": "high"]],
                ],
            ]],
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = max(1.0, timeoutSeconds)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            return nil
        }
        request.httpBody = body

        let start = ContinuousClock.now
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choice = (json["choices"] as? [[String: Any]])?.first,
                  let msg = choice["message"] as? [String: Any],
                  let text = msg["content"] as? String,
                  let coords = parseGroundingJSON(text) else {
                return nil
            }
            let mapped = remapROIPoint(roiNormX: coords.x, roiNormY: coords.y, roi: roi, geometry: geometry)
            let resolvedModel = (json["model"] as? String) ?? model
            return GroundedROIPoint(
                logicalPoint: mapped.logicalPoint,
                normX: mapped.fullNormX,
                normY: mapped.fullNormY,
                modelUsed: resolvedModel,
                latencyMs: start.elapsedMilliseconds
            )
        } catch {
            return nil
        }
    }

    private static func cropImage(_ image: CGImage, to roi: Box2D) -> CGImage? {
        let scale = roi.unit == .unit01 ? 1.0 : 0.001
        let x0 = min(1.0, max(0.0, roi.xmin * scale))
        let y0 = min(1.0, max(0.0, roi.ymin * scale))
        let x1 = min(1.0, max(x0 + 0.01, roi.xmax * scale))
        let y1 = min(1.0, max(y0 + 0.01, roi.ymax * scale))
        let rect = CGRect(
            x: x0 * Double(image.width),
            y: y0 * Double(image.height),
            width: max(8.0, (x1 - x0) * Double(image.width)),
            height: max(8.0, (y1 - y0) * Double(image.height))
        ).integral
        return image.cropping(to: rect)
    }

    private static func downscaleIfNeeded(_ image: CGImage, maxLongEdge: Int) -> CGImage {
        let longEdge = max(image.width, image.height)
        guard longEdge > maxLongEdge, maxLongEdge > 0 else { return image }
        let ratio = Double(maxLongEdge) / Double(longEdge)
        let newW = max(1, Int((Double(image.width) * ratio).rounded()))
        let newH = max(1, Int((Double(image.height) * ratio).rounded()))
        let colorSpace = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: newW,
            height: newH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: newW, height: newH))
        return ctx.makeImage() ?? image
    }

    static func stripReasoningAndFences(_ raw: String) -> String {
        var text = raw.replacingOccurrences(
            of: "<think>[\\s\\S]*?</think>",
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        text = text.replacingOccurrences(of: "```json", with: "", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "```", with: "")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func extractFirstJSONObject(in text: String) -> String? {
        guard let start = text.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var idx = start
        while idx < text.endIndex {
            let ch = text[idx]
            if escaped {
                escaped = false
            } else if ch == "\\" && inString {
                escaped = true
            } else if ch == "\"" {
                inString.toggle()
            } else if !inString {
                if ch == "{" { depth += 1 }
                else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        return String(text[start...idx])
                    }
                }
            }
            idx = text.index(after: idx)
        }
        return nil
    }
}
