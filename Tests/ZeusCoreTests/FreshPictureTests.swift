import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

@Suite("Fresh pictures, videos and privacy questions")
struct FreshPictureTests {
    // MARK: - Marks

    /// The board opens while the AI still thinks about the list of boards.
    private static func openingBoard() -> ScriptedRun {
        let isOpen = Mutex(false), plans = Mutex(0)
        var run = ScriptedRun(goal: SkydiveUsesTests.pointing)
        run.titleNow = { isOpen.withLock { $0 } ? "Untitled 8" : "All Boards" }
        run.onHint = { _ in if plans.withLock({ $0 += 1; return $0 }) == 1 { isOpen.withLock { $0 = true } } }
        return run
    }

    @Test(arguments: [ScriptedCall.annotate, .ink("circle 300 300 20")])
    func nothingIsMarkedOnAPictureThatIsOutOfDate(mark: ScriptedCall) async throws {
        let result = try await Self.openingBoard().start([.turn([mark, .done("You are on the list.")]), .turn([mark, .done("It is in the toolbar.")])])
        #expect(result.hints.count == 2 && result.hints.last?.contains("screen changed after the picture") == true)
        #expect(result.succeeded && result.summary.contains("toolbar"))
    }

    @Test func aScreenThatNeverHoldsStillIsMarkedInTheEnd() async throws {
        var run = ScriptedRun(goal: SkydiveUsesTests.pointing)
        run.movingScreen = true
        let result = try await run.start([.turn([.annotate, .done("Marked.")])])
        #expect(result.succeeded && result.hints.count { $0.contains("screen changed after the picture") } == 2)
    }

    // MARK: - Questions of macOS

    @Test func aQuestionOfMacOSIsNotAnswered() async throws {
        var run = ScriptedRun(goal: "Add the meeting", app: "com.apple.iCal")
        run.asksPrivacy = { _ in true }
        let result = try await run.start([.rightClick, .rightClick, .done("The question is still waiting.")])
        #expect(result.clicks == 0 && !result.operations.contains { $0.lowercased().contains("click") })
        #expect(result.hints.contains { $0.contains("Only the person answers") && $0.contains("Go on in App") })
    }

    @Test func keysAreNotSentToAQuestionThatIsInFront() async throws {
        let run = ScriptedRun(goal: "Add the meeting", appAtStep: { _ in "com.apple.CoreLocationAgent" })
        let result = try await run.start([.keys(["return"]), .type("x"), .done("Waiting.")])
        #expect(result.operations.isEmpty)
        #expect(result.hints.contains { $0.contains("with `open_app`") })
    }

    @Test func aClickBesideTheQuestionGoesOn() async throws {
        var run = ScriptedRun(goal: "Add the meeting")
        run.asksPrivacy = { _ in false }
        #expect(try await run.start([.rightClick, .done("Done.")]).operations.count == 1)
    }

    @Test func theQuestionIsFoundUnderThePointer() {
        func row(_ owner: String, alpha: Double = 1) -> [String: Any] {
            [kCGWindowOwnerName as String: owner, kCGWindowAlpha as String: alpha,
             kCGWindowBounds as String: CGRect(x: 100, y: 100, width: 300, height: 200).dictionaryRepresentation]
        }
        let inside = CGPoint(x: 200, y: 200)
        #expect(PrivacyPrompt.isAsking(at: inside, rows: [row("Calendar"), row("CoreLocationAgent")]))
        #expect(!PrivacyPrompt.isAsking(at: CGPoint(x: 10, y: 10), rows: [row("CoreLocationAgent")]))
        #expect(!PrivacyPrompt.isAsking(at: inside, rows: [row("Calendar"), row("CoreLocationAgent", alpha: 0)]))
        #expect(PrivacyPrompt.isAsking(bundleID: "com.apple.UserNotificationCenter") && !PrivacyPrompt.isAsking(bundleID: "com.apple.iCal"))
    }

    // MARK: - Videos

    @Test(arguments: [("Open /a/clip.mp4, find the moment where a green circle is visible", true), ("Jump to the scene in the video when she laughs", true),
                      ("Tell me where the video shows a dog", true), ("Rename clip.mp4 to old.mp4", false), ("Find the place where we met", false)])
    func momentsAreRecognised(goal: String, expected: Bool) { #expect(VideoMoment.applies(to: goal) == expected) }

    @Test func theFileIsReadFromTheRequest() {
        #expect(VideoMoment.file(in: "Open /a/my clip.mp4 in QuickTime Player")?.path == "/a/my clip.mp4")
        #expect(VideoMoment.file(in: #"Find it in "~/Movies/Trip.MOV"."#, home: "/Users/x")?.path == "/Users/x/Movies/Trip.MOV")
        #expect(VideoMoment.file(in: "Find the moment in https://example.com/clip.mp4") == nil)
        #expect(VideoMoment.file(in: "Find it in clip.mp4") == nil)
    }

    @Test func theStillsGoAlongWhileTheVideoIsInFront() async throws {
        var run = ScriptedRun(goal: "Open /a/clip.mp4 and find the moment where a green circle is visible", title: "clip.mp4")
        run.stills = VideoStills(jpegData: Data([1]), length: 150, spacing: 4.2)
        let shown = try await run.start([.wait, .wait, .wait, .wait, .done("Found it.")])
        #expect(shown.pictureNotes.count == VideoMoment.maxShown)
        #expect(shown.pictureNotes.first?.contains("The video is 2:30 long") == true)
        run.title = "Notes"
        #expect(try await run.start([.wait, .done("Found it.")]).pictureNotes.isEmpty)
    }

    @Test func aVideoWithoutAFileIsSearchedInEvenSteps() async throws {
        let result = try await ScriptedRun(goal: "Find the moment in this video where the dog jumps").start([.done("Found it.")])
        #expect(result.hints.first == VideoMoment.stepEvenly)
    }

    @Test func timesAreEvenAndReadable() {
        #expect(VideoStills.times(length: 4) == [0.5, 1.5, 2.5, 3.5])
        #expect(VideoStills.times(length: 3600).count == 36 && VideoStills.times(length: 0).isEmpty && VideoStills.times(length: .nan).isEmpty)
        #expect(VideoStills.clock(95.8) == "1:35" && VideoStills.clock(3725) == "1:02:05")
    }

    @Test func aShortSceneIsOnTheStills() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        // Two and a half minutes, and green for six seconds only.
        try await Self.writeVideo(to: file, seconds: 150) { (94..<100).contains($0) }
        let stills = try #require(await VideoStills.make(from: file))
        #expect(abs(stills.length - 150) < 1.5 && stills.spacing < 6)
        let source = try #require(CGImageSourceCreateWithData(stills.jpegData as CFData, nil))
        let sheet = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(sheet.width == 1536 && Self.hasGreen(sheet))
        #expect(await VideoStills.make(from: URL(fileURLWithPath: "/nowhere/clip.mp4")) == nil)
    }

    private static func context(_ width: Int, _ height: Int, _ data: UnsafeMutableRawPointer?, _ rowBytes: Int) -> CGContext? {
        CGContext(data: data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: rowBytes, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }

    private static func hasGreen(_ image: CGImage) -> Bool {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        pixels.withUnsafeMutableBytes { context(image.width, image.height, $0.baseAddress, image.width * 4)?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)) }
        return stride(from: 0, to: pixels.count, by: 4).contains { pixels[$0 + 1] > 150 && pixels[$0] < 110 && pixels[$0 + 2] < 110 }
    }

    /// One picture a second.
    private static func writeVideo(to file: URL, seconds: Int, isGreen: (Int) -> Bool) async throws {
        let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180])
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for second in 0..<seconds {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &made)
            let buffer = try #require(made)
            CVPixelBufferLockBaseAddress(buffer, [])
            let drawing = context(320, 180, CVPixelBufferGetBaseAddress(buffer), CVPixelBufferGetBytesPerRow(buffer))
            drawing?.setFillColor(isGreen(second) ? CGColor(red: 0.1, green: 0.85, blue: 0.2, alpha: 1) : CGColor(red: 0.3, green: 0.2, blue: 0.5, alpha: 1))
            drawing?.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            try #require(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(second), timescale: 1)))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(seconds), timescale: 1))
        await writer.finishWriting()
    }
}
