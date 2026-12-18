import CoreGraphics
import Foundation
import ZeusCore
import ZeusDesktop

public enum ActionVerificationVerdict: Sendable, Equatable {
    case confirmed(reason: String)
    case contradicted(reason: String)
    case uncertain(reason: String)
}

public struct ActionVerificationContext: Sendable {
    public let actionSummary: String
    public let beforeWindow: WindowContextSnapshot
    public let afterWindow: WindowContextSnapshot
    public let lumaDelta: Double
    public let changedTileFraction: Double
    public let beforeFrame: CapturedFrame?
    public let afterFrame: CapturedFrame?

    public init(
        actionSummary: String,
        beforeWindow: WindowContextSnapshot,
        afterWindow: WindowContextSnapshot,
        lumaDelta: Double,
        changedTileFraction: Double,
        beforeFrame: CapturedFrame? = nil,
        afterFrame: CapturedFrame? = nil
    ) {
        self.actionSummary = actionSummary
        self.beforeWindow = beforeWindow
        self.afterWindow = afterWindow
        self.lumaDelta = lumaDelta
        self.changedTileFraction = changedTileFraction
        self.beforeFrame = beforeFrame
        self.afterFrame = afterFrame
    }
}

/// Conditional `os_then_vlm` action verifier adapted from DeskDive's `Verify` layer:
/// settles most checks in 0 ms via OS window state + 4x4 luma tiles, escalating to local
/// `before -> after` vision comparison only when changes are ambiguous.
public enum VisualActionVerifier {
    public static func evaluateLocal(_ ctx: ActionVerificationContext) -> ActionVerificationVerdict {
        if ctx.beforeWindow.frontmostBundleID != ctx.afterWindow.frontmostBundleID
            || ctx.beforeWindow.windowTitle != ctx.afterWindow.windowTitle
            || ctx.beforeWindow.focusedValuePreview != ctx.afterWindow.focusedValuePreview {
            return .confirmed(reason: "Window or focus state updated after action")
        }
        if ctx.changedTileFraction >= 0.125 || ctx.lumaDelta >= 0.03 {
            return .confirmed(reason: "Visible screen transition confirmed")
        }
        if ctx.lumaDelta < 0.002 && ctx.changedTileFraction == 0.0 {
            return .contradicted(reason: "Screen did not visibly change after \(ctx.actionSummary)")
        }
        let deltaStr = String(format: "%.4f", ctx.lumaDelta)
        return .uncertain(reason: "Minimal localized change (delta=\(deltaStr))")
    }

    public static func parseVisualVerdictJSON(_ rawText: String) -> ActionVerificationVerdict? {
        let cleaned = LocalROIGrounder.stripReasoningAndFences(rawText)
        guard let jsonStr = LocalROIGrounder.extractFirstJSONObject(in: cleaned),
              let data = jsonStr.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let label = (dict["verdict"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let rawReason = (dict["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawReason.isEmpty else {
            return nil
        }

        let reason = String(rawReason.prefix(200))
        switch label {
        case "confirmed":
            return .confirmed(reason: reason)
        case "contradicted":
            return .contradicted(reason: reason)
        case "uncertain":
            return .uncertain(reason: reason)
        default:
            return nil
        }
    }

    public static func verify(
        _ ctx: ActionVerificationContext,
        visualEscalate: (@Sendable (String, CapturedFrame, CapturedFrame) async -> ActionVerificationVerdict?)? = nil
    ) async -> ActionVerificationVerdict {
        let local = evaluateLocal(ctx)
        guard case .uncertain = local,
              let visualEscalate,
              let before = ctx.beforeFrame,
              let after = ctx.afterFrame else {
            return local
        }
        return await visualEscalate(ctx.actionSummary, before, after) ?? local
    }

    public static func makeLocalOllamaEscalator(
        baseURL: String = "http://127.0.0.1:11434/v1",
        model: String = "qwen3-vl:8b-instruct",
        timeoutSeconds: Double = 6.0,
        session: URLSession = WarmHTTPTransport.shared,
        skipIfCold: Bool = false
    ) -> @Sendable (String, CapturedFrame, CapturedFrame) async -> ActionVerificationVerdict? {
        let cleanBase = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        return { actionSummary, beforeFrame, afterFrame in
            if skipIfCold {
                let warm = await LocalROIGrounder.isModelWarm(
                    model: model,
                    baseURL: cleanBase,
                    session: session
                )
                if !warm {
                    Task.detached(priority: .utility) {
                        _ = await LocalROIGrounder.warmup(
                            model: model,
                            baseURL: cleanBase,
                            keepAlive: "10m",
                            session: session
                        )
                    }
                    return nil
                }
            }
            guard let url = URL(string: "\(cleanBase)/chat/completions"),
                  let beforeImg = encodeVerificationFrame(beforeFrame),
                  let afterImg = encodeVerificationFrame(afterFrame) else {
                return nil
            }

            let prompt = """
            Compare the BEFORE image (1st) and AFTER image (2nd) for desktop action: \(actionSummary).
            Return ONLY raw JSON (no markdown fences):
            {"verdict": "confirmed"|"contradicted"|"uncertain", "reason": "short summary"}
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
                        ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(beforeImg.base64EncodedString())", "detail": "low"]],
                        ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(afterImg.base64EncodedString())", "detail": "low"]],
                    ],
                ]],
            ]

            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = max(1.0, timeoutSeconds)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
                return nil
            }
            req.httpBody = body

            do {
                let (data, response) = try await session.data(for: req)
                guard let http = response as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let choice = (json["choices"] as? [[String: Any]])?.first,
                      let msg = choice["message"] as? [String: Any],
                      let text = msg["content"] as? String else {
                    return nil
                }
                return parseVisualVerdictJSON(text)
            } catch {
                return nil
            }
        }
    }

    private static func encodeVerificationFrame(_ frame: CapturedFrame) -> Data? {
        guard let cgImage = frame.cgImage else {
            return frame.imageData.isEmpty ? nil : frame.imageData
        }
        let maxEdge = 768
        let longEdge = max(cgImage.width, cgImage.height)
        let scaled: CGImage
        if longEdge > maxEdge {
            let ratio = Double(maxEdge) / Double(longEdge)
            let newW = max(1, Int((Double(cgImage.width) * ratio).rounded()))
            let newH = max(1, Int((Double(cgImage.height) * ratio).rounded()))
            let colorSpace = cgImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
            if let ctx = CGContext(
                data: nil,
                width: newW,
                height: newH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                ctx.interpolationQuality = .medium
                ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: newW, height: newH))
                scaled = ctx.makeImage() ?? cgImage
            } else {
                scaled = cgImage
            }
        } else {
            scaled = cgImage
        }
        return try? ScreenCaptureUtilities.encodeJPEG(scaled, compressionQuality: 0.65)
    }
}
