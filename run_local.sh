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
let identifier = "com.codex.InputAwareness.local"
let executable = target.appendingPathComponent("Contents/MacOS/InputAwareness")
func exactTarget(_ app: NSRunningApplication) -> Bool {
    app.bundleURL?.resolvingSymlinksInPath().path == target.resolvingSymlinksInPath().path &&
        app.executableURL?.resolvingSymlinksInPath().path == executable.resolvingSymlinksInPath().path
}
func activeApps() -> [NSRunningApplication] {
    NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter { !$0.isTerminated }
}
func checkDestination() {
    var info = stat()
    let result = lstat(target.path, &info)
    if result == 0 {
        guard (info.st_mode & S_IFMT) == S_IFDIR, "\(info.st_dev):\(info.st_ino)" == CommandLine.arguments[3] else {
            failure("The destination changed during verification. Retry the build.")
        }
    } else if errno != ENOENT || !CommandLine.arguments[3].isEmpty {
        failure("The verified destination is no longer available.")
    }
}
func launch(_ completion: @escaping (String?) -> Void) {
    let config = NSWorkspace.OpenConfiguration()
    config.createsNewApplicationInstance = true
    NSWorkspace.shared.openApplication(at: target, configuration: config) { app, error in
        if let app, !app.isTerminated, exactTarget(app), error == nil {
            completion(nil)
        } else {
            completion(error?.localizedDescription ?? "Launch Services did not open the requested build.")
        }
    }
}
let replacing = !CommandLine.arguments[3].isEmpty
checkDestination()
let apps = activeApps()
if let other = apps.first(where: { !exactTarget($0) }) {
    failure("InputDolmeng is running at another location (\(other.bundleURL?.path ?? "unknown")). Quit that copy or use --target with its exact path. No app was stopped.")
}
guard replacing || apps.isEmpty else { failure("The running target has moved. Quit it and retry.") }
func recover(_ error: String) -> Never {
    guard !apps.isEmpty, activeApps().isEmpty else { failure(error) }
    launch { issue in
        if let issue { failure(error + " The previous build could not restart: " + issue) }
        failure(error + " Restarted the previous build.")
    }
    dispatchMain()
}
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
launch { error in
    if let error {
        guard replacing, activeApps().isEmpty,
              renamex_np(candidate.path, target.path, UInt32(RENAME_SWAP)) == 0 else { failure(error) }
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
