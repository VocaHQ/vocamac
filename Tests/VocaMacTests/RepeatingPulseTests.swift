import AppKit
import SwiftUI
import XCTest
@testable import VocaMac

/// #494: the menu panel's status dot went on animating after a dictation, in
/// a closed window, at 23–30% CPU until the app was relaunched.
@MainActor
final class RepeatingPulseTests: XCTestCase {
    private final class Model: ObservableObject {
        @Published var isActive = false
    }

    /// Counts the frames SwiftUI computes for the animated value.
    private final class FrameCounter: @unchecked Sendable {
        // Written during layout and read by the test, both on the main thread.
        var frames = 0
    }

    private struct Probe: ViewModifier, Animatable {
        var animatableData: Double {
            didSet { counter.frames += 1 }
        }
        let counter: FrameCounter

        func body(content: Content) -> some View {
            content.opacity(1 - animatableData / 2)
        }
    }

    private struct Root: View {
        @ObservedObject var model: Model
        let counter: FrameCounter

        var body: some View {
            RepeatingPulse(isActive: model.isActive, duration: 0.2) { expanded in
                Circle().modifier(Probe(animatableData: expanded ? 1 : 0, counter: counter))
            }
            .frame(width: 40, height: 40)
        }
    }

    private let model = Model()
    private let counter = FrameCounter()
    private var window: NSPanel?

    override func tearDown() async throws {
        window?.close()
        window = nil
    }

    func testStopsWhenInactive() throws {
        try showPulsingWindow()
        model.isActive = false
        assertStill()
    }

    func testStopsWhileTheWindowIsHiddenAndResumes() throws {
        let window = try showPulsingWindow()
        window.orderOut(nil)
        assertStill()
        window.orderFrontRegardless()
        let moving = framesInHalfASecond()
        XCTAssertGreaterThan(moving, 5)
    }

    func testNeverStartsInAHiddenWindow() throws {
        let window = try showPulsingWindow()
        model.isActive = false
        window.orderOut(nil)
        assertStill()
        model.isActive = true
        assertStill()
        model.isActive = false
        assertStill()
    }

    /// The reader sits inside the onboarding record button's label.
    func testVisibilityReaderNeverTakesClicks() {
        let reader = WindowVisibilityReader.ReaderView(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
        XCTAssertNil(reader.hitTest(NSPoint(x: 20, y: 20)))
    }

    @discardableResult
    private func showPulsingWindow() throws -> NSPanel {
        // AppKit needs its application object before the first window; run on
        // its own, this test would otherwise be the first to ask for it.
        _ = NSApplication.shared
        let panel = NSPanel(
            contentRect: NSRect(x: 100, y: 100, width: 40, height: 40),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.contentView = NSHostingView(rootView: Root(model: model, counter: counter))
        panel.orderFrontRegardless()
        window = panel
        pumpEvents(for: 0.3)
        // No display, a locked screen, or Reduce Motion: nothing would move.
        try XCTSkipUnless(
            panel.occlusionState.contains(.visible) && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            "Animations don't run in this session"
        )
        model.isActive = true
        let moving = framesInHalfASecond()
        XCTAssertGreaterThan(moving, 5, "the pulse never started")
        return panel
    }

    private func framesInHalfASecond() -> Int {
        pumpEvents(for: 0.3)
        let before = counter.frames
        pumpEvents(for: 0.5)
        return counter.frames - before
    }

    /// Runs the app's event loop: AppKit learns that a window was shown or
    /// hidden from its event queue, which waiting alone doesn't read.
    private func pumpEvents(for duration: TimeInterval) {
        let app = NSApplication.shared
        let end = Date().addingTimeInterval(duration)
        while Date() < end {
            if let event = app.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) {
                app.sendEvent(event)
            }
        }
    }

    private func assertStill(file: StaticString = #filePath, line: UInt = #line) {
        let frames = framesInHalfASecond()
        XCTAssertLessThanOrEqual(frames, 1, "still animating", file: file, line: line)
    }
}
