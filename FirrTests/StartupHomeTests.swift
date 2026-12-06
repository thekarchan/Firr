import AppKit
import ServiceManagement
import Testing
@testable import Firr

@Suite(.serialized)
@MainActor
struct StartupHomeTests {
  private final class WeakBox<Value: AnyObject> {
    weak var value: Value?
    init(_ value: Value?) { self.value = value }
  }

  @Test func startupHomeSkipsWhenLaunchAtLoginIsEnabled() {
    #expect(StartupHome.shouldPresentAtLaunch(status: .enabled) == false)
  }

  @Test func startupHomePresentsWhenLaunchAtLoginIsNotEnabled() {
    #expect(StartupHome.shouldPresentAtLaunch(status: .notRegistered) == true)
    #expect(StartupHome.shouldPresentAtLaunch(status: .requiresApproval) == true)
    #expect(StartupHome.shouldPresentAtLaunch(status: .notFound) == true)
  }

  @Test func startupHomePresentsWindowAndReleasesOnFinish() async throws {
    let seen = Preferences[.setupGuideSeen]
    defer { Preferences[.setupGuideSeen] = seen }

    StartupHome.show(initialLaunchAtLogin: false)

    let window = try #require(NSApp.windows.first { $0.title == "Firr" && $0.contentViewController != nil })
    #expect(window.isVisible)
    #expect(StartupHome.current != nil)

    let hostBox = WeakBox(window.contentViewController)
    let viewBox = WeakBox(window.contentView)

    StartupHome.dismiss()

    #expect(Preferences[.setupGuideSeen] == true)
    #expect(StartupHome.current == nil)

    for _ in 0..<20 {
      if hostBox.value == nil && viewBox.value == nil { break }
      try await Task.sleep(for: .milliseconds(20))
    }

    #expect(hostBox.value == nil)
    #expect(viewBox.value == nil)
  }
}

@Suite
@MainActor
struct AnimationAndSpinnerTests {
  @Test func animationDurationsAreWithin180ms() {
    #expect(FirrAnimation.defaultDuration <= 0.18)
    #expect(FirrAnimation.quickDuration <= 0.18)
    #expect(FirrAnimation.quickDuration <= FirrAnimation.defaultDuration)
  }

  @Test func customEasingCurveUsesFastEaseOutWithoutEaseInLag() {
    let cp = FirrAnimation.easeOutControlPoints
    // Immediate initial steep velocity: c0y starts high (1.0) and c0x is small (<= 0.25)
    #expect(cp.c0y >= 0.9)
    #expect(cp.c0x <= 0.25)
    #expect(cp.c1y >= 0.9)

    // CAMediaTimingFunction control points
    var p1: [Float] = [0, 0]
    var p2: [Float] = [0, 0]
    FirrAnimation.customEaseOutMedia.getControlPoint(at: 1, values: &p1)
    FirrAnimation.customEaseOutMedia.getControlPoint(at: 2, values: &p2)
    #expect(p1[0] == Float(cp.c0x) && p1[1] == Float(cp.c0y))
    #expect(p2[0] == Float(cp.c1x) && p2[1] == Float(cp.c1y))
  }

  @Test func fastSpinnerRotatesFasterThanStandardProgressIndicator() {
    let fastSpinner = FastSpinner()
    // Standard system spinner is ~1.1s to 1.2s per revolution.
    // Fast spinner must spin faster (e.g. <= 0.7s per revolution).
    #expect(fastSpinner.speed <= 0.7)
    #expect(fastSpinner.speed > 0.1)
  }
}
