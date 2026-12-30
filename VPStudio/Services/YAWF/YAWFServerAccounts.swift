import Foundation

/// Server access is separate from the account's "who's watching" profiles.
/// The administrative endpoint may include several profiles for one username.
struct YAWFServerAccounts: Equatable, Sendable {
    struct Entry: Decodable, Equatable, Identifiable, Sendable {
        let id: String
        let displayName: String
        let username: String?
        let role: YAWFServerRole
        let simpleMode: Bool?
        let disabled: Bool?

        init(id: String, displayName: String, username: String?, role: YAWFServerRole,
             simpleMode: Bool? = nil, disabled: Bool? = nil) {
            self.id = id
            self.displayName = displayName
            self.username = username
            self.role = role
            self.simpleMode = simpleMode
            self.disabled = disabled
        }
    }

    struct Payload: Decodable { let profiles: [Entry] }

    let serverName: String
    let identity: YAWFServerIdentity
    let entries: [Entry]
    let showsRoster: Bool
    let creationAuthority: YAWFAccountCreationAuthority?
    let usesSecureTransport: Bool

    init(serverName: String, identity: YAWFServerIdentity, roster: Payload?,
         creationAuthority: YAWFAccountCreationAuthority? = nil, usesSecureTransport: Bool = true) throws {
        self.serverName = serverName
        self.identity = identity
        self.creationAuthority = roster != nil ? creationAuthority : nil
        self.usesSecureTransport = usesSecureTransport
        showsRoster = roster != nil
        guard let roster else {
            entries = [.init(id: identity.profileId, displayName: identity.displayName,
                             username: identity.username, role: identity.role)]
            return
        }
        try YAWFServerReportPolicy.unique(roster.profiles.map(\.id), maximum: 1_000)
        for entry in roster.profiles {
            try YAWFServerReportPolicy.text(entry.displayName, maximum: 256)
            try YAWFServerReportPolicy.text(entry.username, maximum: 128)
        }
        guard identity.role.canAdminister,
              let current = roster.profiles.first(where: { $0.id == identity.profileId }),
              current.username == identity.username, current.displayName == identity.displayName,
              current.role == identity.role, current.disabled != true else {
            throw YAWFServerAccountsError.connectionChanged
        }
        // Keep the signed-in profile first; preserve the server's order for
        // every other entry, including distinct profiles sharing a username.
        entries = [current] + roster.profiles.filter { $0.id != current.id }
    }

    func matching(_ query: String) -> [Entry] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard showsRoster, !term.isEmpty else { return entries }
        return entries.filter {
            $0.displayName.localizedStandardContains(term) || $0.username?.localizedStandardContains(term) == true
                || $0.role.label.localizedStandardContains(term)
        }
    }

    func canEdit(_ entry: Entry) -> Bool {
        showsRoster && creationAuthority != nil && identity.role.canAdminister
            && entry.role != .unknown && entry.username != nil && YAWFInvitePolicy.isRouteID(entry.id)
            && entries.contains(entry)
    }

    func profiles(for entry: Entry) -> [Entry] {
        guard let username = entry.username, !username.isEmpty else { return [] }
        return entries.filter { $0.username?.caseInsensitiveCompare(username) == .orderedSame }
    }

    func roleChoices(for entry: Entry) -> [YAWFServerRole] {
        guard canEdit(entry), let username = entry.username,
              username.caseInsensitiveCompare(identity.username) != .orderedSame else { return [] }
        let siblings = profiles(for: entry)
        guard !siblings.isEmpty, siblings.allSatisfy({ $0.role == entry.role }) else { return [] }
        let choices: [YAWFServerRole]
        if identity.role == .owner {
            choices = [.owner, .admin, .member, .restricted]
        } else {
            guard !entry.role.canAdminister else { return [] }
            choices = [.member, .restricted]
        }
        return choices.filter { $0 != entry.role }
    }
}

struct YAWFServerAccountRoleChange: Equatable, Sendable {
    let original: YAWFServerAccounts.Entry
    let role: YAWFServerRole
    let affectedProfiles: [YAWFServerAccounts.Entry]

    init(original: YAWFServerAccounts.Entry, role: YAWFServerRole, directory: YAWFServerAccounts) throws {
        guard directory.roleChoices(for: original).contains(role) else { throw YAWFServerAccountEditError.accessDenied }
        self.original = original
        self.role = role
        affectedProfiles = directory.profiles(for: original).sorted { $0.id < $1.id }
    }

    func stillMatches(_ directory: YAWFServerAccounts) -> Bool {
        (try? Self(original: original, role: role, directory: directory)) == self
    }

    func verified(in directory: YAWFServerAccounts) -> Bool {
        let current = directory.profiles(for: original).sorted { $0.id < $1.id }
        return current == affectedProfiles.map { row in
            .init(id: row.id, displayName: row.displayName, username: row.username,
                  role: role, simpleMode: row.simpleMode, disabled: row.disabled)
        }
    }
}

struct YAWFServerAccountEdit: Equatable, Sendable {
    struct Patch: Encodable, Equatable, Sendable {
        let displayName: String?
        let simpleMode: Bool?
    }

    let original: YAWFServerAccounts.Entry
    let patch: Patch
    var displayName: String { patch.displayName ?? original.displayName }
    var simpleMode: Bool? { patch.simpleMode ?? original.simpleMode }

    init(original: YAWFServerAccounts.Entry, displayName: String, simpleMode: Bool?) throws {
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf16.count <= 100, name.utf8.count <= 256,
              name.rangeOfCharacter(from: .controlCharacters) == nil,
              (simpleMode == nil) == (original.simpleMode == nil) else {
            throw YAWFServerAccountEditError.invalidDraft
        }
        guard name != original.displayName || simpleMode != original.simpleMode else {
            throw YAWFServerAccountEditError.noChanges
        }
        self.original = original
        patch = .init(displayName: name == original.displayName ? nil : name,
                      simpleMode: simpleMode == original.simpleMode ? nil : simpleMode)
    }

    func matches(_ entry: YAWFServerAccounts.Entry) -> Bool {
        entry.id == original.id && entry.username == original.username && entry.role == original.role
            && entry.disabled == original.disabled && entry.displayName == displayName && entry.simpleMode == simpleMode
    }
}

enum YAWFServerAccountEditError: LocalizedError, Equatable {
    case invalidDraft, noChanges, inProgress, connectionChanged, accountChanged, accessDenied, unsupported, unavailable, unconfirmed

    var errorDescription: String? {
        switch self {
        case .invalidDraft: "Enter a display name of up to 100 characters."
        case .noChanges: "Make a change before reviewing."
        case .inProgress: "An account request is already running."
        case .connectionChanged: "The saved server or signed-in profile changed. Reload Accounts."
        case .accountChanged: "This account changed on the server. Reload Accounts before editing it again."
        case .accessDenied: "This session is not allowed to edit that account."
        case .unsupported: "The server didn’t accept this account edit. Reload Accounts to check the current entry."
        case .unavailable: "Couldn’t verify the account on the saved server. No edit was sent."
        case .unconfirmed: "The server may have saved the edit. Reload Accounts to check before making another change."
        }
    }
}

struct YAWFServerAccountDraft: Sendable {
    var displayName = ""
    var username = ""
    var password = ""
    var role: YAWFInviteRole = .member
    var simpleMode = true

    struct Submission: Encodable, Sendable {
        let displayName: String
        let username: String
        let password: String
        let role: YAWFInviteRole
        let simpleMode: Bool

        func matches(_ entry: YAWFServerAccounts.Entry) -> Bool {
            entry.displayName == displayName && entry.username?.lowercased() == username
                && entry.role.rawValue == role.rawValue && entry.simpleMode == simpleMode
                && entry.disabled != true && YAWFInvitePolicy.isRouteID(entry.id)
        }
    }

    func submission(under role: YAWFServerRole) throws -> Submission {
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let login = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf16.count <= 100, name.rangeOfCharacter(from: .controlCharacters) == nil,
              (3...64).contains(login.utf8.count), login.utf8.allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                      || $0 == 45 || $0 == 46 || $0 == 95
              }), (8...512).contains(password.utf16.count) else { throw YAWFServerAccountCreationError.invalidDraft }
        guard YAWFInviteRole.available(to: role).contains(self.role) else {
            throw YAWFServerAccountCreationError.accessDenied
        }
        return .init(displayName: name, username: login.lowercased(), password: password,
                     role: self.role, simpleMode: simpleMode)
    }
}

struct YAWFCreatedServerAccount: Sendable {
    let account: YAWFServerAccounts.Entry
    let directory: YAWFServerAccounts
}

enum YAWFServerAccountCreationError: LocalizedError, Equatable {
    case invalidDraft, inProgress, connectionChanged, accessDenied, alreadyExists, unsupported, unavailable, unconfirmed

    var errorDescription: String? {
        switch self {
        case .invalidDraft: "Enter a display name, valid username, and a password of 8 to 512 characters."
        case .inProgress: "An account request is already running."
        case .connectionChanged: "The server or signed-in profile changed. Reload Accounts before trying again."
        case .accessDenied: "This session cannot create an account with that role."
        case .alreadyExists: "This username is already listed. Reload Accounts to check its status."
        case .unsupported: "This server does not accept account creation from this app."
        case .unavailable: "Couldn’t verify this server before creating the account. Reload Accounts to try again."
        case .unconfirmed: "The server may have created this account. Reload Accounts and check for it before trying again."
        }
    }
}

enum YAWFServerAccountsError: LocalizedError, Equatable {
    case notConfigured, reconnectRequired, connectionChanged, accessDenied, unsupported, invalidData, unavailable

    var errorDescription: String? {
        switch self {
        case .notConfigured: "Save and test your YAWF Stream connection first."
        case .reconnectRequired: "Your saved session ended. Use Sign In & Save in YAWF Stream settings before reloading."
        case .connectionChanged: "The server account or viewing profile changed. Reload to see the current account."
        case .accessDenied: "The server didn’t allow this account information to be read."
        case .unsupported: "This server doesn’t provide a server account roster."
        case .invalidData: "Couldn’t verify the server’s account information. No roster is shown."
        case .unavailable: "Couldn’t reach the saved YAWF Stream server. Try again."
        }
    }
}
