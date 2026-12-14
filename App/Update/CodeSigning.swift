import Foundation
import Security

/// Reads how an app is code-signed. The decisions (which line to show) are the core's; this only asks the Security framework.
enum CodeSigning {
    /// Apple's Developer ID Application requirement. A self-signed certificate does not satisfy it.
    static let developerID = "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13]"

    static func staticCode(at url: URL) -> SecStaticCode? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess else { return nil }
        return code
    }

    static func hasDeveloperID(_ code: SecStaticCode) -> Bool {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(developerID as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    static func isAdHoc(_ code: SecStaticCode) -> Bool {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return false }
        let raw = ((info as? [String: Any])?[kSecCodeInfoFlags as String] as? UInt32) ?? 0
        return SecCodeSignatureFlags(rawValue: raw).contains(.adhoc)
    }

    static func kind(of code: SecStaticCode) -> Core.SigningKind {
        Core.signingKind(valid: SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess, adHoc: isAdHoc(code), developerID: hasDeveloperID(code))
    }

    /// The line About shows for this running copy.
    static var aboutLine: String {
        let kind = staticCode(at: Bundle.main.bundleURL).map(kind(of:)) ?? .unsigned
        switch kind {
        case .developerID: return String(localized: "Signed with an Apple Developer ID certificate")
        case .ownCertificate: return String(localized: "Signed by the developer · not notarized by Apple")
        case .adHoc: return String(localized: "Ad-hoc signed (built from source)")
        case .unsigned: return String(localized: "This copy is not signed")
        }
    }

    /// nil when the app's signature is intact and, when this copy has an Apple Developer ID, is by the same developer. An own-certificate
    /// or ad-hoc copy does not compare developers: that would reject a later Developer ID release, and the signed list is the check until
    /// this copy has a Developer ID itself.
    static func problem(with app: URL) -> String? {
        guard let code = staticCode(at: app) else { return "unreadable" }
        let strict = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures)
        guard SecStaticCodeCheckValidity(code, strict, nil) == errSecSuccess else { return "invalid" }
        guard let mine = staticCode(at: Bundle.main.bundleURL), hasDeveloperID(mine) else { return nil }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(mine, [], &requirement) == errSecSuccess, let requirement else { return "unreadable" }
        return SecStaticCodeCheckValidity(code, strict, requirement) == errSecSuccess ? nil : "other developer"
    }
}
