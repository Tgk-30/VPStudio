import Foundation

struct YAWFViewingProfiles: Sendable {
    struct Profile: Decodable, Equatable, Identifiable, Sendable {
        let id: String
        let displayName: String
        let isKid: Bool
        let maturityMax: String?
        let hasPin: Bool
        let isDefault: Bool?

        init(id: String, displayName: String, isKid: Bool, maturityMax: String?, hasPin: Bool,
             isDefault: Bool? = nil) {
            self.id = id
            self.displayName = displayName
            self.isKid = isKid
            self.maturityMax = maturityMax
            self.hasPin = hasPin
            self.isDefault = isDefault
        }

        var requiresRestrictedSession: Bool { isKid || maturityMax != nil }

        func named(_ name: String) -> Self {
            .init(id: id, displayName: name, isKid: isKid, maturityMax: maturityMax, hasPin: hasPin,
                  isDefault: isDefault)
        }

        static func isProfileID(_ id: String) -> Bool {
            !id.isEmpty && id.utf8.count <= 128 && id.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
            }
        }
    }

    struct Payload: Decodable, Sendable {
        let profiles: [Profile]
        let activeProfileId: String
    }

    enum Selection: Equatable, Sendable {
        case active, available, pin, accountPassword, restrictedProfile, incompatibleLocks
    }

    let profiles: [Profile]
    let current: Profile
    let authority: YAWFHistoryAuthority

    var canManageNames: Bool { authority.permitsProfileNames && !current.requiresRestrictedSession }
    var canAddProfile: Bool { canManageNames && profiles.count < 12 }

    /// The server's US movie certificates; TV ratings are folded onto them.
    static let viewingLimits = ["G", "PG", "PG-13", "R", "NC-17"]

    /// Owners and admins can limit other profiles, never the one in use,
    /// so they can't lock themselves out of changing it back.
    func canSetViewingLimit(on target: Profile) -> Bool {
        authority.permitsViewingLimits && !current.requiresRestrictedSession && target.id != current.id
            && profiles.contains(target)
    }

    static func limitDescription(_ profile: Profile) -> String? {
        guard profile.requiresRestrictedSession else { return nil }
        return profile.maturityMax.map { "Kids · rated \($0) and below" } ?? "Kids profile"
    }

    func canDelete(_ target: Profile) -> Bool {
        canManageNames && target.id != current.id && target.isDefault == false && profiles.contains(target)
            && profiles.allSatisfy { $0.isDefault != nil }
            && profiles.count(where: { $0.isDefault == true }) == 1
    }

    init(payload: Payload, identity: YAWFServerIdentity, isKid: Bool, maturityMax: String?,
         authority: YAWFHistoryAuthority) throws {
        try YAWFServerReportPolicy.unique(payload.profiles.map(\.id), maximum: 32)
        guard identity.profileId == payload.activeProfileId,
              let current = payload.profiles.first(where: { $0.id == identity.profileId }),
              current.displayName == identity.displayName, current.isKid == isKid,
              current.maturityMax == maturityMax else { throw YAWFViewingProfilesError.changed }
        for profile in payload.profiles {
            try YAWFServerReportPolicy.text(profile.displayName, maximum: 256)
            guard Profile.isProfileID(profile.id) else { throw YAWFStreamError.invalidResponse }
            if let cap = profile.maturityMax { try YAWFServerReportPolicy.text(cap, maximum: 24) }
        }
        profiles = payload.profiles
        self.current = current
        self.authority = authority
    }

    func selection(for target: Profile) -> Selection {
        if target == current { return .active }
        // VPStudio can automatically create a new account session after expiry
        // or relaunch. Do not offer a locked viewing mode that can disappear
        // when that happens. The server still enforces externally active locks.
        if target.requiresRestrictedSession { return .restrictedProfile }
        if current.isKid { return target.hasPin ? .incompatibleLocks : .accountPassword }
        return target.hasPin ? .pin : .available
    }
}

enum YAWFProfileDeletionError: LocalizedError, Equatable {
    case protectedProfile, denied, unconfirmed

    var errorDescription: String? {
        switch self {
        case .protectedProfile: "VPStudio can only delete an inactive, non-default viewing profile."
        case .denied: "The server didn’t allow this profile to be deleted. Reload profiles before trying again."
        case .unconfirmed: "Couldn’t confirm the deletion. Reload profiles before taking another action."
        }
    }
}

enum YAWFProfileNameEdit: Equatable, Sendable {
    case create
    case rename(YAWFViewingProfiles.Profile)

    static func normalizedName(_ input: String) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        // Match the server's JS string limit without admitting a name that
        // this client couldn't read back as a validated profile.
        guard name.utf16.count <= 100,
              (try? YAWFServerReportPolicy.text(name, maximum: 256)) != nil else { return nil }
        return name
    }
}

enum YAWFProfileNameError: LocalizedError, Equatable {
    case invalidName, limitReached, unavailable, denied, unconfirmed

    var errorDescription: String? {
        switch self {
        case .invalidName: "Enter a name of up to 100 characters without line breaks."
        case .limitReached: "This account has reached its viewing profile limit."
        case .unavailable: "This connection doesn’t support editing viewing profile names."
        case .denied: "The server didn’t allow this profile change."
        case .unconfirmed: "Couldn’t confirm the change. Reload profiles before trying again."
        }
    }
}

enum YAWFViewingProfilesError: LocalizedError, Equatable {
    case unavailable, changed, unsupportedRestriction, incompatibleLocks, unlockRequired, unlockRejected
    case denied, rateLimited, switching, unconfirmed, finishPlayback

    var errorDescription: String? {
        switch self {
        case .unavailable: "This server doesn’t report viewing profiles on this connection."
        case .changed: "The active profile or destination changed. Reload the profiles and choose again."
        case .unsupportedRestriction: "Use YAWF Stream for this protected viewing profile. VPStudio can’t keep its restrictions across sign-ins yet."
        case .incompatibleLocks: "Switch to a profile without a PIN first. This server accepts only one unlock field at a time."
        case .unlockRequired: "Enter the PIN or account password required for this switch."
        case .unlockRejected: "The server didn’t accept that unlock. Check it and try again."
        case .denied: "The server refused the switch. Reload profiles before trying again."
        case .rateLimited: "Too many unlock attempts. Wait before trying again."
        case .switching: "A profile switch is already in progress."
        case .unconfirmed: "Couldn’t confirm which profile is active. Reload before trying again."
        case .finishPlayback: "Close the player before switching YAWF viewing profiles."
        }
    }
}
