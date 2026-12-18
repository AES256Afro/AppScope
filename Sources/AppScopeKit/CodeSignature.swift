import Foundation
import Security

public struct SignatureInfo: Codable, Sendable {
    public enum Signer: String, Codable, Sendable {
        case apple, appStore, developerID, development, adhoc, unsigned, other
    }

    public var signer: Signer
    public var isValid: Bool
    public var validationError: String?
    /// Certificate chain, leaf first ("Developer ID Application: Zoom … (BJ4HAAB9B3)").
    public var authorities: [String]
    public var teamID: String?
    public var identifier: String?
    public var isNotarized: Bool?
    public var hardenedRuntime: Bool
    public var signingTime: Date?
    public var entitlementKeys: [String]
    /// Whether the running process still matches a valid signature (catches
    /// binaries replaced on disk after launch). `nil` when not checked.
    public var runningCodeValid: Bool?
    public var runningCodeError: String?
    /// True when bundle resources were verified too (`--deep-verify`; slow on big apps).
    public var resourcesVerified: Bool
    /// The path that was assessed (the bundle for apps, else the executable).
    public var assessedPath: String
}

enum CodeSignature {
    // SecCSFlags raw values (from SecCode.h / SecStaticCode.h).
    private static let signingInformation: UInt32 = 1 << 1
    private static let requirementInformation: UInt32 = 1 << 2
    private static let doNotValidateResources: UInt32 = 1 << 2
    private static let flagAdhoc: UInt32 = 0x2
    private static let flagRuntime: UInt32 = 0x1_0000

    static func inspect(path: String, pid: Int32?, deep: Bool) -> SignatureInfo {
        var info = SignatureInfo(signer: .unsigned, isValid: false, authorities: [], hardenedRuntime: false,
                                 entitlementKeys: [], resourcesVerified: deep, assessedPath: path)
        var codeRef: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &codeRef) == errSecSuccess,
              let code = codeRef else {
            info.validationError = "could not open code at path"
            return info
        }

        let validity = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: deep ? 0 : doNotValidateResources), nil)
        info.isValid = validity == errSecSuccess
        if !info.isValid { info.validationError = message(validity) }

        var dict: CFDictionary?
        SecCodeCopySigningInformation(code, SecCSFlags(rawValue: signingInformation | requirementInformation), &dict)
        let signing = dict as? [String: Any] ?? [:]

        let flags = (signing[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        info.identifier = signing[kSecCodeInfoIdentifier as String] as? String
        info.teamID = signing[kSecCodeInfoTeamIdentifier as String] as? String
        info.hardenedRuntime = flags & flagRuntime != 0
        info.signingTime = (signing[kSecCodeInfoTimestamp as String] as? Date) ?? (signing[kSecCodeInfoTime as String] as? Date)
        info.authorities = (signing[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? [])
            .compactMap { SecCertificateCopySubjectSummary($0) as String? }
        info.entitlementKeys = (signing[kSecCodeInfoEntitlementsDict as String] as? [String: Any])?.keys.sorted() ?? []

        if validity == errSecCSUnsigned || (info.identifier == nil && flags == 0) {
            info.signer = .unsigned
        } else if flags & flagAdhoc != 0 {
            info.signer = .adhoc
        } else if satisfies(code, "anchor apple") {
            info.signer = .apple
        } else if satisfies(code, "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9] exists") {
            info.signer = .appStore
        } else if satisfies(code, "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists") {
            info.signer = .developerID
        } else if satisfies(code, "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.12] exists") {
            info.signer = .development
        } else {
            info.signer = .other
        }

        // Notarization only applies to Developer ID software outside the App Store.
        if info.signer == .developerID {
            info.isNotarized = satisfies(code, "notarized")
        }

        if let pid {
            var guest: SecCode?
            let attrs = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
            if SecCodeCopyGuestWithAttributes(nil, attrs, [], &guest) == errSecSuccess, let guest {
                let status = SecCodeCheckValidity(guest, [], nil)
                info.runningCodeValid = status == errSecSuccess
                if status != errSecSuccess { info.runningCodeError = message(status) }
            }
        }
        return info
    }

    private static func satisfies(_ code: SecStaticCode, _ requirement: String) -> Bool {
        var req: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess, let req else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: doNotValidateResources), req) == errSecSuccess
    }

    private static func message(_ status: OSStatus) -> String {
        (SecCopyErrorMessageString(status, nil) as String?).map { "\($0) (\(status))" } ?? "OSStatus \(status)"
    }
}

extension CodeSignature {
    /// The code's designated requirement as text (`identifier "x" and anchor apple generic and …`):
    /// what a privacy (PPPC) payload uses to recognize the app.
    static func designatedRequirement(path: String) -> String? {
        var codeRef: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &codeRef) == errSecSuccess, let code = codeRef else { return nil }
        var req: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(code, [], &req) == errSecSuccess, let req else { return nil }
        var text: CFString?
        guard SecRequirementCopyString(req, [], &text) == errSecSuccess else { return nil }
        return text as String?
    }
}
