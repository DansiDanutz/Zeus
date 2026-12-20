import AppKit
import os
import QuartzCore
import Testing
@testable import ZeusUI

@Suite("IdleCPUGuardV254")
struct IdleCPUGuardV254Tests {
    @Test func conicBorderGlowPolicyAndQuantization() {
        #expect(ConicBorderGlowPolicy.shouldAnimate(isPaused: false, reduceMotion: false, windowVisible: true) == true)
        #expect(ConicBorderGlowPolicy.shouldAnimate(isPaused: true, reduceMotion: false, windowVisible: true) == false)
        #expect(ConicBorderGlowPolicy.shouldAnimate(isPaused: false, reduceMotion: true, windowVisible: true) == false)
        #expect(ConicBorderGlowPolicy.shouldAnimate(isPaused: false, reduceMotion: false, windowVisible: false) == false)

        #expect(ConicBorderGlowPolicy.quantizedMicLevel(-0.5) == 0.0)
        #expect(ConicBorderGlowPolicy.quantizedMicLevel(1.8) == 1.0)
        #expect(ConicBorderGlowPolicy.quantizedMicLevel(0.01) == 0.0)
        #expect(ConicBorderGlowPolicy.quantizedMicLevel(0.02) == 0.0)
        #expect(ConicBorderGlowPolicy.quantizedMicLevel(0.24) == 0.25)
    }

    @MainActor
    @Test func conicBorderGlowNSViewUsesGPUConicLayerAndTogglesAnimation() {
        let view = ConicBorderGlowNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        #expect(view.wantsLayer == true)
        #expect(view.layerContentsRedrawPolicy == .never)
        #expect(view.primaryGradientLayer.type == .conic)
        #expect(view.haloGradientLayer.type == .conic)

        let colors: [NSColor] = [.systemGreen, .systemCyan, .systemGreen]
        view.apply(
            colors: colors,
            cornerRadius: 18,
            lineWidth: 3.0,
            haloWidth: 8.0,
            haloOpacity: 0.30,
            rotationPeriod: 4.5,
            animated: true
        )
        #expect(view.hasActiveRotationAnimation == true)

        view.apply(
            colors: colors,
            cornerRadius: 18,
            lineWidth: 3.0,
            haloWidth: 8.0,
            haloOpacity: 0.30,
            rotationPeriod: 4.5,
            animated: false
        )
        #expect(view.hasActiveRotationAnimation == false)
    }

    @MainActor
    @Test func buddyModelStopsTimerWhileWaitingOrPaused() async throws {
        let buddy = ZeusBuddyModel(reduceMotionProvider: { false })
        buddy.setThinking(verb: "Checking…")
        #expect(buddy.isTimerRunning == true)

        buddy.setWaiting(verb: "Paused")
        #expect(buddy.state == .waiting)
        #expect(buddy.isVisible == true)
        #expect(buddy.isTimerRunning == false)

        buddy.fly(to: CGPoint(x: 900, y: 600), verb: "Moving")
        buddy.setWaiting(verb: "Paused")
        #expect(buddy.state == .waiting)
        #expect(buddy.isFlying == true)
        #expect(buddy.isTimerRunning == true)
        buddy.hide()
        #expect(buddy.isTimerRunning == false)

        let reduceMotion = OSAllocatedUnfairLock(initialState: true)
        let dynamicBuddy = ZeusBuddyModel(reduceMotionProvider: { reduceMotion.withLock { $0 } })
        dynamicBuddy.setThinking(verb: "Checking…")
        #expect(dynamicBuddy.isTimerRunning == false)

        reduceMotion.withLock { $0 = false }
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
        for _ in 0..<25 {
            if dynamicBuddy.isTimerRunning { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(dynamicBuddy.isTimerRunning == true)

        reduceMotion.withLock { $0 = true }
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
        for _ in 0..<25 {
            if !dynamicBuddy.isTimerRunning { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(dynamicBuddy.isTimerRunning == false)
        dynamicBuddy.hide()
    }
}
