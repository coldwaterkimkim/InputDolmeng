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
    static func runningApplications(withBundleIdentifier _: String) -> [NSRunningApplication] {
        if (scenario == "moved" && !original.isTerminated) ||
           (scenario == "moved-before-rollback" && FileManager.default.fileExists(atPath: keep.path)) {
            // Simulate a destination replaced while Launch Services enumerates apps.
            try! FileManager.default.moveItem(atPath: target.path, toPath: target.path + ".original")
            try! FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            try! Data("other".utf8).write(to: target.appendingPathComponent("version"))
        }
        return [original]
    }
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
        if scenario == "early-exit" && version == "new" {
            let app = NSRunningApplication(url)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { app.isTerminated = true }
            completion(app, nil)
        } else if scenario == "changed" && version == "new" {
            let root = url.deletingLastPathComponent()
            try! FileManager.default.moveItem(at: url, to: root.appendingPathComponent("detached"))
            try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            try! Data("other".utf8).write(to: url.appendingPathComponent("version"))
            completion(nil, NSError(domain: "SimulatedExternalReplacement", code: 1))
        } else if scenario == "hold" {
            let folder = url.deletingLastPathComponent()
            try! Data().write(to: folder.appendingPathComponent("ready"))
            let deadline = Date(timeIntervalSinceNow: 5)
            while Date() < deadline && !FileManager.default.fileExists(atPath: folder.appendingPathComponent("release").path) {
                Thread.sleep(forTimeInterval: 0.02)
            }
            completion(NSRunningApplication(url), nil)
        } else if ["rollback", "moved-before-rollback"].contains(scenario) && version == "new" {
            completion(nil, NSError(domain: "SimulatedNewBuildFailure", code: 1))
        } else {
            completion(NSRunningApplication(url), nil)
        }
    }
}
