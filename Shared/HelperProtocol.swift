//
//  HelperProtocol.swift
//  FanGuard
//
//  XPC contract between the menu bar app and the privileged helper daemon.
//

import Foundation
import Security

enum FanGuardIDs {
    static let app = "app.fanguard"
    static let helper = "app.fanguard.helper"
    static let helperPlist = "app.fanguard.helper.plist"
    /// Bump when the XPC contract or helper behaviour changes; the app re-registers on mismatch.
    static let helperVersion = "1.0.0"
}

@objc protocol FanHelperProtocol {
    func version(reply: @escaping (String) -> Void)

    /// Force every fan to its maximum RPM. The helper reverts to automatic on its own
    /// if no `heartbeat` arrives within `leaseSeconds` (crash / hang protection).
    func engageMax(leaseSeconds: Int, reply: @escaping (Bool, String) -> Void)

    /// Extend the lease and re-assert max speed. Replies whether fans are still engaged.
    func heartbeat(reply: @escaping (Bool) -> Void)

    /// Hand all fans back to the system.
    func restoreAutomatic(reply: @escaping (Bool, String) -> Void)
}

enum CodeSigning {
    /// Team identifier of the running binary, or nil if ad-hoc/unsigned.
    static func ownTeamID() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// False for an unsigned or ad-hoc build. Such a build cannot use SMAppService; its helper
    /// is installed by hand with `install-helper.sh`.
    static let hasTeam = ownTeamID() != nil

    /// Hex code-directory hash of the executable at `path`, or nil if it has none.
    static func cdhash(ofPath path: String) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess,
              let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, [], &info) == errSecSuccess,
              let dict = info as? [String: Any],
              let hash = dict[kSecCodeInfoUnique as String] as? Data else { return nil }
        return hash.map { String(format: "%02x", $0) }.joined()
    }

    /// Requirement that the peer is exactly the binary with this code-directory hash.
    static func requirement(forCDHash hex: String) -> String? {
        guard hex.count == 40, hex.allSatisfy(\.isHexDigit) else { return nil }
        return "cdhash H\"\(hex.lowercased())\""
    }

    /// Requirement that the peer is `identifier`, signed by the same team as us.
    static func requirement(forIdentifier identifier: String) -> String? {
        guard let team = ownTeamID() else { return nil }
        return "identifier \"\(identifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
    }
}
