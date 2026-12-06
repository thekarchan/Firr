import Foundation
import Darwin

/// The same physical-footprint metric is used for the app and its own helpers.
nonisolated struct DiagnosticResourceUsage: Codable, Sendable, Equatable {
  let pid: Int32
  let footprintBytes: UInt64
  let peakFootprintBytes: UInt64
  let userTimeTicks: UInt64
  let systemTimeTicks: UInt64

  static func read(pid: Int32 = getpid()) -> Self? {
    var usage = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &usage) { pointer in
      pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
        proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
      }
    }
    guard result == 0 else { return nil }
    return Self(pid: pid, footprintBytes: usage.ri_phys_footprint,
      peakFootprintBytes: usage.ri_lifetime_max_phys_footprint,
      userTimeTicks: usage.ri_user_time, systemTimeTicks: usage.ri_system_time)
  }
}

/// No localized description or NSError userInfo crosses the diagnostics boundary.
nonisolated struct DiagnosticFailure: Codable, Sendable, Equatable {
  enum Source: String, Codable, Sendable {
    case ocrWorker, imageStore, canvasStore, annotationRenderer, translation, clipboard, settingsProtocol, system, other
  }
  enum Domain: String, Codable, Sendable {
    case cocoa = "NSCocoaErrorDomain", posix = "NSPOSIXErrorDomain"
    case osStatus = "NSOSStatusErrorDomain", url = "NSURLErrorDomain"
    case vision = "com.apple.Vision", legacyVision = "com.apple.vis", coreML = "com.apple.CoreML"
    case capture = "com.apple.ScreenCaptureKit.SCStreamErrorDomain"
    case application = "Firr.Error", other = "Other"
  }
  let domain: Domain
  let code: Int
  let source: Source?
  let underlyingDomain: Domain?
  let underlyingCode: Int?
  private static func classify(_ domain: String) -> Domain {
    Domain(rawValue: domain) ?? (domain.hasPrefix("Firr.") ? .application : .other)
  }
  init(_ error: any Error) {
    let ns = error as NSError
    domain = Self.classify(ns.domain)
    code = ns.code
    let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError
    underlyingDomain = underlying.map { Self.classify($0.domain) }
    underlyingCode = underlying?.code
    let type = String(reflecting: Swift.type(of: error))
    let known: [(String, Source)] = [(".OCRWorkerFailure", .ocrWorker), (".ImageAssetStore.Failure", .imageStore),
      (".CanvasDocumentStore.Failure", .canvasStore), (".AnnotationRenderer.Failure", .annotationRenderer),
      (".TranslationService.Failure", .translation), (".Clipboard.Failure", .clipboard),
      (".SettingsWire.Failure", .settingsProtocol)]
    source = known.first { type.hasSuffix($0.0) }?.1 ?? (domain == .other || domain == .application ? .other : .system)
  }
}
