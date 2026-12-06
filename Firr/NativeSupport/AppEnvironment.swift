import Foundation

/// Launch-time test isolation is separate from whether real UI should be presented.
nonisolated struct AppEnvironment: Sendable {
  enum Mode: Sendable { case application, unitTests, uiTests }
  static let current = AppEnvironment(arguments: CommandLine.arguments,
                                      environment: ProcessInfo.processInfo.environment)
  let mode: Mode
  var isTesting: Bool { mode != .application }
  var isRunningUnitTests: Bool { mode == .unitTests }

  init(arguments: [String], environment: [String: String]) {
    #if DEBUG
    if environment["XCTestConfigurationFilePath"] != nil {
      mode = .unitTests
    } else if arguments.contains("enable-testing") {
      mode = .uiTests
    } else {
      mode = .application
    }
    #else
    mode = .application
    #endif
  }
}
