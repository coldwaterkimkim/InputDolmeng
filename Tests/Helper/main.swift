import Foundation
import Darwin

// A signed sender that can release a field without exiting, or exit while
// connected. The only socket it can address lives in the temporary test root.
func sender() {
    var fd: Int32 = -1
    while let action = readLine() {
        switch action {
        case "open":
            fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0, CaretTransport.withAddress({ Darwin.connect(fd, $0, $1) }) == 0,
                  CaretTransport.verifyPeer(fd, identifiers: CaretTransport.hostIdentifiers) else { exit(2) }
            let sample = CaretTransport.Sample(bundleID: "example.editor", rect: [42, 30, 0, 18])
            var data = try! JSONEncoder().encode(sample)
            data.append(10)
            _ = data.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
        case "close":
            if fd >= 0 { close(fd); fd = -1 }
        case "exit": return
        default: exit(3)
        }
    }
}
if CommandLine.arguments.dropFirst().first == "sender" {
    signal(SIGPIPE, SIG_IGN)
    sender()
    exit(0)
}

func check(_ good: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    guard good() else {
        FileHandle.standardError.write(Data("FAIL line \(line) — \(message)\n".utf8))
        exit(1)
    }
}

func spin(_ delay: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: delay)) }
func eventually(_ message: String, timeout: Double = 2, until condition: () -> Bool) {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !condition() && Date() < deadline { spin(0.015) }
    check(condition(), message)
}
func installedName() -> String {
    let data = try! Data(contentsOf: Fixture.installed.appendingPathComponent("Contents/Info.plist"))
    return (try! PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any])["CFBundleName"] as! String
}
func stagingCount() -> Int {
    try! FileManager.default.contentsOfDirectory(atPath: Fixture.directory.path).filter { $0.hasPrefix(".InputDolmeng-") }.count
}
let bridge = CaretHelperBridge()
var failure: String? {
    if case let .failed(reason) = bridge.state { return reason }
    return nil
}
var lastRect: CGRect?
bridge.onCaretChange = { _, rect, _ in lastRect = rect }
func stopAndWait() {
    bridge.stop()
    eventually("the launched process should exit") { Fixture.active?.isTerminated != false }
    spin(0.32)
    check(bridge.state == .inactive, "cleanup failure: \(String(describing: failure))")
    check(!FileManager.default.fileExists(atPath: CaretTransport.socketURL.path), "listener left open")
}

check(CaretTransport.socketURL.path.hasPrefix(Fixture.root.path + "/ipc/"), "test paths not isolated")
Fixture.trusted = false
bridge.start()
check(bridge.state == .inactive && Fixture.launchCount == 0, "started without trust")
Fixture.trusted = true
bridge.start()
check(bridge.state == .needsInstallation && installedName() == "service", "changed helper was not detected")

Fixture.failRegister = true
bridge.installAndStart()
check(failure != nil && installedName() == "service", "registration failure must restore old helper")
check(Fixture.registerCount == 2 && stagingCount() == 0, "old helper not registered or staging left behind")
Fixture.failLaunch = true
bridge.installAndStart()
eventually("launch failure must restore old helper") { failure != nil && installedName() == "service" }
Fixture.failLaunch = false
Fixture.selected = false
Fixture.selectionFailures = 1
Fixture.selectionError = -99
bridge.installAndStart()
eventually("selection failure must restore old helper") { failure != nil && installedName() == "service" }
stopAndWait()
check(stagingCount() == 0, "rollback left debris")
print("PASS registration, launch and selection rollback")

Fixture.selectionError = paramErr
Fixture.selectionFailures = 2
let beforeSelection = Fixture.selectionCount
bridge.installAndStart()
check(stagingCount() == 1, "removed the previous build before selection was confirmed")
eventually("transient selection did not recover") { bridge.state == .waiting }
check(Fixture.selectionCount == beforeSelection + 3 && stagingCount() == 0, "selection retry count or commit")
check(installedName() == "embedded", "new build not installed")
let baseline = Fixture.launchCount
let other = CaretHelperBridge()
other.start()
if case .failed = other.state {} else { check(false, "second host stole listener") }
other.stop()
let untrusted = NSRunningApplication(binary: "unknown")
untrusted.send("open")
spin(0.25)
check(lastRect == nil && bridge.state == .waiting, "unexpected sender accepted")
untrusted.send("exit")
eventually("fixture sender did not exit") { untrusted.isTerminated }
let active = Fixture.active!
active.send("open")
eventually("signed peer did not deliver") { bridge.state == .connected && lastRect?.minX == 42 }
active.send("close")
eventually("field deactivation did not clear the point") { bridge.state == .waiting && lastRect == nil }
spin(0.42)
check(Fixture.launchCount == baseline, "normal field exit launched a new helper")
print("PASS verified IPC, conflicting host, focus release without restart")

active.send("open")
eventually("rejoin failed") { bridge.state == .connected }
active.send("exit")
eventually("process exit should trigger recovery") { Fixture.launchCount == baseline + 1 && bridge.state == .waiting && lastRect == nil }
let recovered = Fixture.active!
recovered.send("open")
eventually("recovered sender could not publish") { lastRect?.minX == 42 }
Fixture.failLaunch = true
recovered.send("exit")
eventually("reconnect loop did not stop", timeout: 6) { failure != nil }
check(Fixture.launchCount == baseline + 3, "unexpected bounded restart count")
Fixture.failLaunch = false
bridge.start()
spin(0.1)
check(Fixture.launchCount == baseline + 3, "passive refresh erased persistent failure")
let registrations = Fixture.registerCount
bridge.installAndStart()
eventually("explicit retry failed") { bridge.state == .waiting }
check(Fixture.registerCount == registrations, "retry unnecessarily reinstalled a current build")
let beforeIdleExit = Fixture.launchCount
Fixture.active!.send("exit")
eventually("exit without an active client did not recover") { Fixture.launchCount == beforeIdleExit + 1 && bridge.state == .waiting }
stopAndWait()
check(!Fixture.selected, "reconnecting forgot original selection ownership")
print("PASS idle and connected exits, crash budget, manual retry without install")

Fixture.enabled = false
Fixture.selected = false
bridge.start()
eventually("failed to enable and select") { bridge.state == .waiting }
Fixture.refuseCleanup = true
bridge.stop()
check(failure != nil && Fixture.enabled && Fixture.selected, "failed cleanup was hidden")
Fixture.refuseCleanup = false
stopAndWait()
check(!Fixture.enabled && !Fixture.selected, "failed cleanup could not be retried")
Fixture.enabled = true
Fixture.selected = true
bridge.start()
eventually("quit verification setup") { bridge.state == .waiting }
Fixture.hangOnQuit = true
bridge.stop()
eventually("an accepted quit request was mistaken for an exit", timeout: 4) { failure != nil }
Fixture.hangOnQuit = false
stopAndWait()
let external = NSRunningApplication()
Fixture.active = external
bridge.start()
eventually("adopting an existing instance failed") { bridge.state == .waiting }
bridge.stop()
check(!external.isTerminated && Fixture.enabled && Fixture.selected, "stopped a preexisting palette")
external.send("exit")
eventually("prior fixture did not exit") { external.isTerminated }

Fixture.launchDelay = 0.2
bridge.start()
bridge.stop()
spin(0.75)
check(bridge.state == .inactive && Fixture.active?.isTerminated == true, "late launch leaked a helper")
Fixture.launchDelay = 0
bridge.start()
eventually("next start failed") { bridge.state == .waiting }
let count = Fixture.launchCount
Fixture.active!.send("exit")
eventually("missing exit notification") { bridge.state == .inactive }
bridge.stop()
spin(0.5)
check(Fixture.launchCount == count && bridge.state == .inactive, "restart timer survived a stop")
bridge.start()
eventually("permission test setup") { bridge.state == .waiting }
let beforeRevocation = Fixture.launchCount
Fixture.active!.send("exit")
Fixture.trusted = false
spin(0.65)
check(Fixture.launchCount == beforeRevocation && bridge.state == .inactive, "restarted after losing trust")
check(!FileManager.default.fileExists(atPath: CaretTransport.socketURL.path), "permission loss left a listener")
print("PASS cleanup failure, retry, preexisting ownership, late callbacks and timer cancellation")
