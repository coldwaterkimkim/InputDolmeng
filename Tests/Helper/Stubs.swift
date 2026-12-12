import Foundation
import Darwin

// The test module deliberately does not import AppKit, Carbon or Accessibility.
enum Fixture {
    static let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    static let embedded = root.appendingPathComponent("embedded", isDirectory: true)
    static let directory = root.appendingPathComponent("service", isDirectory: true)
    static let socketDirectory = root.appendingPathComponent("ipc", isDirectory: true)
    static let installed = directory.appendingPathComponent("InputDolmengCaretHelper.app", isDirectory: true)
    static var trusted = true, secure = false, enabled = true, selected = true, registered = true
    static var failRegister = false, failLaunch = false, refuseCleanup = false, hangOnQuit = false
    static var launchCount = 0, registerCount = 0, selectionCount = 0, selectionFailures = 0
    static var selectionError: OSStatus = paramErr
    static var active: NSRunningApplication?
    static var launchDelay: Double = 0
}

typealias OSStatus = Int32
let noErr: OSStatus = 0, paramErr: OSStatus = -50
func AXIsProcessTrusted() -> Bool { Fixture.trusted }
func IsSecureEventInputEnabled() -> Bool { Fixture.secure }
final class TISInputSource {}
let kTISPropertyBundleID = "bundle" as CFString
let kTISPropertyInputSourceID = "id" as CFString
let kTISPropertyInputSourceCategory = "category" as CFString
let kTISCategoryPaletteInputSource = "palette" as CFString
let kTISPropertyInputSourceIsSelectCapable = "selectable" as CFString
let kTISPropertyInputSourceIsEnableCapable = "enableable" as CFString
let kTISPropertyInputSourceIsEnabled = "enabled" as CFString
let kTISPropertyInputSourceIsSelected = "selected" as CFString

func TISCreateInputSourceList(_ filter: CFDictionary, _ all: Bool) -> Unmanaged<CFArray>? {
    Unmanaged.passRetained((Fixture.registered ? [TISInputSource()] : []) as CFArray)
}
func TISGetInputSourceProperty(_ source: TISInputSource, _ key: CFString) -> UnsafeMutableRawPointer? {
    let value: Bool
    switch key as String {
    case "enabled": value = Fixture.enabled
    case "selected": value = Fixture.selected
    default: value = true
    }
    return Unmanaged.passUnretained(value ? kCFBooleanTrue! : kCFBooleanFalse!).toOpaque()
}
func TISRegisterInputSource(_ url: CFURL) -> OSStatus {
    precondition((url as URL).path == Fixture.installed.path)
    Fixture.registerCount += 1
    if Fixture.failRegister { Fixture.failRegister = false; return paramErr }
    Fixture.registered = true
    return noErr
}
func TISEnableInputSource(_ source: TISInputSource) -> OSStatus { Fixture.enabled = true; return noErr }
func TISSelectInputSource(_ source: TISInputSource) -> OSStatus {
    Fixture.selectionCount += 1
    if Fixture.selectionFailures > 0 { Fixture.selectionFailures -= 1; return Fixture.selectionError }
    Fixture.selected = true
    return noErr
}
func TISDeselectInputSource(_ source: TISInputSource) -> OSStatus {
    if Fixture.refuseCleanup { return paramErr }
    Fixture.selected = false
    return noErr
}
func TISDisableInputSource(_ source: TISInputSource) -> OSStatus {
    if Fixture.refuseCleanup { return paramErr }
    Fixture.enabled = false
    return noErr
}

// Every PID here belongs to a subprocess that runs this same disposable test
// binary. No system-wide application search or process signal is used.
final class NSRunningApplication {
    let bundleURL: URL? = Fixture.installed
    let executableURL: URL? = Fixture.installed.appendingPathComponent("Contents/MacOS/TestPeer")
    private let child = Process()
    private let pipe = Pipe()
    var processIdentifier: pid_t { child.processIdentifier }
    var isTerminated: Bool { !child.isRunning }

    init(binary: String = "peer") {
        child.executableURL = Fixture.root.appendingPathComponent(binary)
        child.arguments = ["sender"]
        child.standardInput = pipe
        try! child.run()
    }

    static func runningApplications(withBundleIdentifier _: String) -> [NSRunningApplication] {
        guard let app = Fixture.active, !app.isTerminated else { return [] }
        return [app]
    }

    func send(_ action: String) {
        try! pipe.fileHandleForWriting.write(contentsOf: Data((action + "\n").utf8))
    }

    @discardableResult func terminate() -> Bool {
        guard !Fixture.refuseCleanup else { return false }
        if Fixture.hangOnQuit { return true }
        if !isTerminated { send("exit") }
        return true
    }
}

final class NSWorkspace {
    static let shared = NSWorkspace()
    let notificationCenter = NotificationCenter()
    static let willSleepNotification = Notification.Name("TestWillSleep")
    static let didWakeNotification = Notification.Name("TestDidWake")
    final class OpenConfiguration { var activates = true, addsToRecentItems = true }

    func openApplication(at url: URL, configuration: OpenConfiguration,
                         completion: @escaping (NSRunningApplication?, Error?) -> Void) {
        check(url == Fixture.installed.standardizedFileURL && !configuration.activates && !configuration.addsToRecentItems, "unexpected launch path or options")
        Fixture.launchCount += 1
        let app: NSRunningApplication?
        if Fixture.failLaunch { app = nil }
        else {
            app = NSRunningApplication.runningApplications(withBundleIdentifier: "").first ?? NSRunningApplication()
            Fixture.active = app
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Fixture.launchDelay) {
            completion(app, app == nil ? NSError(domain: "TestLaunch", code: 1) : nil)
        }
    }
}
