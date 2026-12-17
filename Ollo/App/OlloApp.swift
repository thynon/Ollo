import AppKit
import Darwin

@main
struct OlloApp {
  static func main() {
    if CommandLine.arguments.contains(OlloAgentHookCLI.flag) {
      Darwin.exit(OlloAgentHookCLI.run(arguments: CommandLine.arguments))
    }

    MainActor.assumeIsolated {
      let application = NSApplication.shared
      let delegate = OlloAppDelegate()
      application.delegate = delegate
      withExtendedLifetime(delegate) {
        application.run()
      }
    }
  }
}
