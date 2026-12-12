// AppKit replacement for the run_local.sh installer test only. The helper
// scripts use real renamex_np inside a disposable directory.
import Foundation

let scenario = CommandLine.arguments[4]
final class NSRunningApplication {
    var isTerminated = false
    let bundleURL: URL?
    var executableURL: URL? { bundleURL?.appendingPathComponent("Contents/MacOS/InputAwareness") }
    init(_ url: URL) { bundleURL = url }
    static var original = NSRunningApplication(scenario == "other" ? target.appendingPathComponent("other") : target)
    static func runningApplications(withBundleIdentifier _: String) -> [NSRunningApplication] { [original] }
    func terminate() -> Bool {
        print("requested quit")
        isTerminated = true
        return true
    }
}
final class NSWorkspace {
    static let shared = NSWorkspace()
    final class OpenConfiguration { var createsNewApplicationInstance = false }
    func openApplication(at url: URL, configuration: OpenConfiguration,
                         completion: @escaping (NSRunningApplication?, Error?) -> Void) {
        let version = try! String(contentsOf: url.appendingPathComponent("version"), encoding: .utf8)
        print("opened " + version)
        if scenario == "rollback" && version == "new" {
            completion(nil, NSError(domain: "SimulatedNewBuildFailure", code: 1))
        } else {
            completion(NSRunningApplication(url), nil)
        }
    }
}
