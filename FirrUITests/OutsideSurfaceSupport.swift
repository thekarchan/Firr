import AppKit
import Foundation

/// A disposable, separate GUI process keeps outside clicks away from user documents.
@MainActor enum OutsideSurfaceSupport {
  private static var cachedApp: URL?

  static func launch(stateURL: URL) async throws -> NSRunningApplication {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    configuration.createsNewApplicationInstance = true
    configuration.arguments = [stateURL.path, String(ProcessInfo.processInfo.processIdentifier)]
    return try await NSWorkspace.shared.openApplication(at: application(), configuration: configuration)
  }

  private static func application() throws -> URL {
    if let cachedApp { return cachedApp }
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("FirrUITestSurface-\(UUID().uuidString)", isDirectory: true)
    let app = root.appendingPathComponent("Firr UI Surface.app", isDirectory: true)
    let contents = app.appendingPathComponent("Contents", isDirectory: true)
    let executable = contents.appendingPathComponent("MacOS/Surface")
    try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
    let info: [String: Any] = ["CFBundleIdentifier": "local.Firr.UITestSurface.\(UUID().uuidString)",
      "CFBundleExecutable": "Surface", "CFBundleName": "Firr UI Surface", "CFBundlePackageType": "APPL",
      "CFBundleVersion": "1", "LSUIElement": true, "NSPrincipalClass": "NSApplication"]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
      .write(to: contents.appendingPathComponent("Info.plist"))
    let source = root.appendingPathComponent("Surface.swift")
    try program.write(to: source, atomically: true, encoding: .utf8)
    let log = root.appendingPathComponent("build.log")
    func run(_ tool: String, _ arguments: [String]) throws {
      FileManager.default.createFile(atPath: log.path, contents: nil)
      let output = try FileHandle(forWritingTo: log)
      defer { try? output.close() }
      let process = Process()
      process.executableURL = URL(fileURLWithPath: tool); process.arguments = arguments
      let names: Set<String> = ["PATH", "HOME", "TMPDIR", "DEVELOPER_DIR", "SDKROOT", "MACOSX_DEPLOYMENT_TARGET", "LANG", "LC_ALL"]
      process.environment = ProcessInfo.processInfo.environment.filter { names.contains($0.key) }
      process.standardOutput = output; process.standardError = output
      try process.run(); process.waitUntilExit()
      guard process.terminationStatus == 0 else {
        throw NSError(domain: "Firr.UITestSurface", code: Int(process.terminationStatus),
          userInfo: [NSLocalizedDescriptionKey: (try? String(contentsOf: log, encoding: .utf8)) ?? "Surface build failed"])
      }
    }
    try run("/usr/bin/xcrun", ["swiftc", "-swift-version", "6", "-O", "-parse-as-library", source.path, "-o", executable.path])
    try run("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
    cachedApp = app
    return app
  }

  private static let program = #"""
  import AppKit
  import Dispatch
  import Darwin

  enum ParentExit {
    nonisolated static func stop() { _exit(0) }
  }

  @MainActor final class SurfaceWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
  }

  @MainActor final class SurfaceDelegate: NSObject, NSApplicationDelegate {
    let stateURL: URL
    let owner: pid_t
    var windows: [NSWindow] = []
    var parent: DispatchSourceProcess?
    init(stateURL: URL, owner: pid_t) { self.stateURL = stateURL; self.owner = owner }
    func applicationDidFinishLaunching(_ notification: Notification) {
      guard kill(owner, 0) == 0 else { _exit(0) }
      parent = DispatchSource.makeProcessSource(identifier: owner, eventMask: .exit, queue: .global())
      parent?.setEventHandler(handler: ParentExit.stop); parent?.resume()
      guard kill(owner, 0) == 0 else { _exit(0) }
      windows = NSScreen.screens.map { screen in
        let window = SurfaceWindow(contentRect: screen.visibleFrame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.title = "Firr isolated test surface"; window.isReleasedWhenClosed = false
        window.backgroundColor = .windowBackgroundColor; window.isOpaque = true
        window.level = .normal
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.isMovable = false; window.orderFrontRegardless()
        return window
      }
      let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
      let geometry: [[String: Double]] = windows.map { window in
        let frame = window.frame
        return ["number": Double(window.windowNumber), "x": frame.minX, "y": primaryTop - frame.maxY,
          "width": frame.width, "height": frame.height]
      }
      let payload: [String: Any] = ["ready": true, "pid": getpid(), "windows": geometry]
      try? JSONSerialization.data(withJSONObject: payload).write(to: stateURL, options: .atomic)
    }
  }

  @MainActor @main struct SurfaceMain {
    static func main() {
      guard CommandLine.arguments.count == 3, let owner = pid_t(CommandLine.arguments[2]), owner > 1 else { return }
      let app = NSApplication.shared
      let delegate = SurfaceDelegate(stateURL: URL(fileURLWithPath: CommandLine.arguments[1]), owner: owner)
      app.delegate = delegate; app.setActivationPolicy(.accessory)
      withExtendedLifetime(delegate) { app.run() }
    }
  }
  """#
}
