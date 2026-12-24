//
//  CodeRequirement.swift
//  PixelDancer Power Helper
//
//  Code signing requirements for the peers and updates this project trusts.
//  The certificate fields are explained in Apple's TN3127.
//

import Foundation

public enum CodeRequirement {

    public enum Signer: String {
        case macAppStore = "certificate leaf[field.1.2.840.113635.100.6.1.9]"
        case developerID = """
            (certificate 1[field.1.2.840.113635.100.6.2.6] \
            and certificate leaf[field.1.2.840.113635.100.6.1.13] \
            and certificate leaf[subject.OU] = "S5W3985ZD8")
            """
        /// Any Apple-issued certificate of our team, Apple Development included.
        case ourTeam = "certificate leaf[subject.OU] = \"S5W3985ZD8\""
    }

    /// Callers the root daemon accepts.
    public static let daemonCallers = anyOf(
        app("com.vm.PixelDancer", signedBy: .macAppStore, .ourTeam),
        app("com.vm.PixelDancerPowerHelper", signedBy: .ourTeam)
    )

    /// What a downloaded update must satisfy before it replaces the installed helper.
    public static let helperUpdate = app("com.vm.PixelDancerPowerHelper", signedBy: .developerID)

    public static func app(_ identifier: String, signedBy first: Signer, _ others: Signer...) -> String {
        "(anchor apple generic and identifier \"\(identifier)\" and \(anyOf([first] + others)))"
    }

    private static func anyOf(_ signers: [Signer]) -> String {
        "(" + signers.map(\.rawValue).joined(separator: " or ") + ")"
    }

    private static func anyOf(_ requirements: String...) -> String {
        requirements.joined(separator: " or ")
    }
}
