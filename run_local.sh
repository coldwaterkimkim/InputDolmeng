#!/bin/zsh
# Build and sign everything before touching a previous local build.
set -euo pipefail
root="${0:A:h}"
app_name="울트라돌멩의 인풋소스인디케이터"
usage='Usage: run_local.sh [--build-only [path.app] | --target path.app]'
mode=launch
case "${1:-}" in
  --build-only)
    (( $# <= 2 )) || { print -u2 "$usage"; exit 2; }
    mode=build
    destination="${2:-}"
    ;;
  --target)
    (( $# == 2 )) || { print -u2 "$usage"; exit 2; }
    destination="$2"
    ;;
  --help|-h) print -r -- "$usage"; exit 0 ;;
  '') destination="$root/build/$app_name.app" ;;
  *) print -u2 "$usage"; exit 2 ;;
esac

# An explicit list also makes an incomplete checkout a build error.
sources=(
  "$root"/InputAwareness/App/{main,AppDelegate,StatusItemController,ControlPanelController,DisplayIndicatorLayoutWindowController}.swift
  "$root"/InputAwareness/Monitoring/{InputSourceMonitor,UserActivityMonitor,CaretMonitor,CaretHelperBridge}.swift
  "$root"/InputAwareness/Overlay/{HaloView,OverlayPanel,OverlayCoordinator}.swift
  "$root"/InputAwareness/Support/{AppSettings,ImageAssetStore,SettingsStore}.swift
  "$root/InputAwarenessCaretHelper/CaretTransport.swift"
)
for file in "${sources[@]}" "$root"/InputAwareness/{Info.plist,Resources/AppIcon.icns} \
    "$root"/InputAwarenessCaretHelper/{main.swift,Info.plist} "$root"/{build_caret_helper,sign_local_app}.sh; do
  [[ -f "$file" ]] || { print -u2 "Missing required file: $file"; exit 1; }
done
parent_created=''
if [[ "$mode" == build && -z "$destination" ]]; then
  parent_created="$(mktemp -d "${TMPDIR:-/tmp}/InputDolmeng.XXXXXXXX")"
  destination="$parent_created/$app_name.app"
fi
[[ "$destination" == *.app && ! -L "$destination" ]] || { print -u2 'Expected an app path, not a symbolic link.'; exit 2; }
if [[ "$mode" == build && -e "$destination" ]]; then
  print -u2 'Build-only requires an unused output path.'
  exit 1
fi
mkdir -p "${destination:h}"
destination="${destination:A}"
stage="$(mktemp -d "${destination:h}/.InputDolmengBuild.XXXXXXXX")"
cleanup() {
  # If a swap could not be rolled back, keep the previous version for recovery.
  if [[ -f "$stage/keep" ]]; then
    print -u2 "Previous build retained in $stage"
  else
    /usr/bin/find "$stage" -depth -delete
  fi
  if [[ -n "$parent_created" ]]; then rmdir "$parent_created" 2>/dev/null || true; fi
}
trap cleanup EXIT
bundle="$stage/${destination:t}"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
/usr/bin/xcrun swiftc -sdk "$(/usr/bin/xcrun --show-sdk-path)" \
  -target "$(uname -m)-apple-macos13.0" -framework AppKit -framework Carbon \
  "${sources[@]}" -o "$bundle/Contents/MacOS/InputAwareness"
cp "$root/InputAwareness/Info.plist" "$bundle/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleIdentifier -string com.codex.InputAwareness.local "$bundle/Contents/Info.plist"
cp "$root/InputAwareness/Resources/AppIcon.icns" "$bundle/Contents/Resources/AppIcon.icns"
"$root/build_caret_helper.sh" "$bundle/Contents/Library/Input Methods/InputDolmengCaretHelper.app"
"$root/sign_local_app.sh" "$bundle"

# The build-only path never looks up, quits, registers or launches an application.
if [[ "$mode" == build ]]; then
  [[ ! -e "$destination" && ! -L "$destination" ]] || exit 1
  mv "$bundle" "$destination"
  print -r -- "$destination"
  exit 0
fi

previous=''
if [[ -e "$destination" || -L "$destination" ]]; then
  [[ -d "$destination" && -O "$destination" && ! -L "$destination" ]] || { print -u2 'Unexpected existing target.'; exit 1; }
  previous="$(/usr/bin/stat -f '%d:%i' "$destination")"
  team="$(/usr/bin/codesign -dv "$bundle" 2>&1 | /usr/bin/awk -F= '/^TeamIdentifier=/ { print $2 }')"
  /usr/bin/codesign --verify --strict --deep --all-architectures \
    -R="anchor apple generic and certificate leaf[subject.OU] = \"$team\" and identifier \"com.codex.InputAwareness.local\"" "$destination"
fi

# Host and helper are compiled in separate steps. Discard an intervening
# save before asking the running app to quit. The watcher retries the latest set.
if [[ -n "${INPUT_AWARENESS_WATCH_STAMP:-}" ]]; then
  current="$("$root/dev.sh" --source-stamp)" || current=''
  if [[ "$current" != "$INPUT_AWARENESS_WATCH_STAMP" ]]; then
    print -u2 'Sources changed during the build. Skipping this update.'
    exit 75
  fi
fi

# Narrow the quit request to the verified destination and its exact executable.
# Swap on the same volume so the prior app stays intact until launch succeeds.
/usr/bin/xcrun swift - "$bundle" "$destination" "$previous" <<'SWIFT'
import AppKit
import Darwin

let candidate = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let target = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let keep = candidate.deletingLastPathComponent().appendingPathComponent("keep")
func failure(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}
// A second checkout can otherwise pass the same running-app check while
// the first is between quit and launch. The kernel releases the lock on exit.
let lockFile = FileManager.default.temporaryDirectory.appendingPathComponent("InputDolmeng-\(getuid()).launch.lock")
let launchLock = open(lockFile.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
var lockInfo = stat()
guard launchLock >= 0, fstat(launchLock, &lockInfo) == 0, lockInfo.st_uid == geteuid(),
      (lockInfo.st_mode & S_IFMT) == S_IFREG else { failure("Cannot acquire the local app launch lock.") }
guard flock(launchLock, LOCK_EX | LOCK_NB) == 0 else {
    failure("Another InputDolmeng update is in progress. Retry after it finishes.")
}
let identifier = "com.codex.InputAwareness.local"
let executable = target.appendingPathComponent("Contents/MacOS/InputAwareness")
func exactTarget(_ app: NSRunningApplication) -> Bool {
    app.bundleURL?.resolvingSymlinksInPath().path == target.resolvingSymlinksInPath().path &&
        app.executableURL?.resolvingSymlinksInPath().path == executable.resolvingSymlinksInPath().path
}
func activeApps() -> [NSRunningApplication] {
    NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter { !$0.isTerminated }
}
func directoryStamp(_ url: URL) -> String? {
    var info = stat()
    if lstat(url.path, &info) != 0 { return errno == ENOENT ? "" : nil }
    guard (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
    return "\(info.st_dev):\(info.st_ino)"
}
guard let buildStamp = directoryStamp(candidate), !buildStamp.isEmpty else { failure("Missing staged build.") }
func checkDestination() {
    guard directoryStamp(target) == CommandLine.arguments[3], directoryStamp(candidate) == buildStamp else {
        failure("The destination or staged build changed during verification. Retry the build.")
    }
}
func launch(_ completion: @escaping (String?) -> Void) {
    let config = NSWorkspace.OpenConfiguration()
    config.createsNewApplicationInstance = true
    NSWorkspace.shared.openApplication(at: target, configuration: config) { app, error in
        guard let app, !app.isTerminated, exactTarget(app), error == nil else {
            completion(error?.localizedDescription ?? "Launch Services did not open the requested build.")
            return
        }
        // Launch Services can return a process before startup has finished.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            completion(app.isTerminated ? "The app quit during startup." : nil)
        }
    }
}
let replacing = !CommandLine.arguments[3].isEmpty
func checkPublishedBuild() {
    guard directoryStamp(target) == buildStamp,
          !replacing || directoryStamp(candidate) == CommandLine.arguments[3] else {
        failure("The destination or backup changed during launch. Both were left untouched.")
    }
}
let apps = activeApps()
if let other = apps.first(where: { !exactTarget($0) }) {
    failure("InputDolmeng is running at another location (\(other.bundleURL?.path ?? "unknown")). Quit that copy or use --target with its exact path. No app was stopped.")
}
guard replacing || apps.isEmpty else { failure("The running target has moved. Quit it and retry.") }
func recover(_ error: String) -> Never {
    guard !apps.isEmpty, activeApps().isEmpty else { failure(error) }
    checkDestination()
    launch { issue in
        if let issue { failure(error + " The previous build could not restart: " + issue) }
        failure(error + " Restarted the previous build.")
    }
    dispatchMain()
}
checkDestination()
for app in apps where !app.terminate() { failure("The previous build refused to quit.") }
let deadline = Date(timeIntervalSinceNow: 5)
while apps.contains(where: { !$0.isTerminated }) && Date() < deadline {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
}
guard activeApps().isEmpty else { failure("Another copy is still running. No files were replaced.") }
checkDestination()
if replacing {
    do { try Data().write(to: keep) }
    catch { recover("Could not prepare the rollback marker.") }
}
guard renamex_np(candidate.path, target.path, UInt32(replacing ? RENAME_SWAP : RENAME_EXCL)) == 0 else {
    if replacing { try? FileManager.default.removeItem(at: keep) }
    recover("Could not publish the signed build.")
}
checkPublishedBuild()
launch { error in
    // Enumerating processes can race another updater. Recheck both paths
    // after the lookup, before the swap, and before releasing the backup.
    if let error, !replacing || !activeApps().isEmpty { failure(error) }
    checkPublishedBuild()
    if let error {
        guard renamex_np(candidate.path, target.path, UInt32(RENAME_SWAP)) == 0 else { failure(error) }
        checkDestination()
        try? FileManager.default.removeItem(at: keep)
        if !apps.isEmpty {
            launch { issue in
                if let issue { failure(error + " The previous build could not restart: " + issue) }
                failure(error + " Restored and restarted the previous build.")
            }
            return
        }
        failure(error + " Restored the previous build.")
    }
    if replacing { try? FileManager.default.removeItem(at: keep) }
    exit(0)
}
dispatchMain()
SWIFT
print -r -- "$destination"
