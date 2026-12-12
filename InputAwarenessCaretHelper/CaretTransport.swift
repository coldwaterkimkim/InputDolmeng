import Darwin
import Foundation
import Security

/// The user-scoped Unix socket carries only foreground application IDs and insertion rectangles.
enum CaretTransport {
    static let helperIdentifier = "com.codex.InputAwareness.CaretHelper"
    static let hostIdentifiers: Set<String> = ["com.codex.InputAwareness", "com.codex.InputAwareness.local"]

    struct Sample: Codable {
        let bundleID: String
        /// AppKit screen points, in x, y, width, height order.
        let rect: [Double]?
        var sampledAtUptime = ProcessInfo.processInfo.systemUptime
    }

    static let directoryURL: URL = {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("InputDolmengCaret", isDirectory: true)
        if directory.appendingPathComponent("v1.sock").path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) {
            return directory
        }
        return URL(fileURLWithPath: "/tmp/InputDolmengCaret-\(getuid())", isDirectory: true)
    }()
    static let socketURL = directoryURL.appendingPathComponent("v1.sock")

    static func withAddress(_ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = sockaddr_un()
        let path = Array(socketURL.path.utf8CString)
        guard path.count <= MemoryLayout.size(ofValue: address.sun_path) else { errno = ENAMETOOLONG; return -1 }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { target in
            path.withUnsafeBytes { target.copyBytes(from: $0) }
        }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    static let signingTeam: String? = {
        var ownCode: SecCode?
        var staticCode: SecStaticCode?
        var details: CFDictionary?
        guard SecCodeCopySelf([], &ownCode) == errSecSuccess, let ownCode,
              SecCodeCopyStaticCode(ownCode, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &details) == errSecSuccess
        else { return nil }
        return (details as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }()

    /// The audit token identifies this connection's actual peer even if a PID is later reused.
    static func verifyPeer(_ fd: Int32, identifiers: Set<String>) -> Bool {
        var peerUID = uid_t.max, peerGID = gid_t.max
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout.size(ofValue: token))
        guard getpeereid(fd, &peerUID, &peerGID) == 0, peerUID == geteuid(),
              getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0,
              length == MemoryLayout.size(ofValue: token),
              let team = signingTeam, !identifiers.isEmpty else { return false }

        var peer: SecCode?
        let tokenData = withUnsafeBytes(of: token) { Data($0) }
        let lookup = [kSecGuestAttributeAudit as String: tokenData] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, lookup, [], &peer) == errSecSuccess, let peer else { return false }

        let allowed = identifiers.sorted().map { "identifier \"\($0)\"" }.joined(separator: " or ")
        let condition = "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and (\(allowed))"
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(condition as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(peer, [], requirement) == errSecSuccess
    }
}
