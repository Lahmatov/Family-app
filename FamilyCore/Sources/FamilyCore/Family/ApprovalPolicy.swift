import Foundation

/// Critical actions that need a second admin. Mirrors `public.approval_action`.
public enum ApprovalAction: String, Codable, Sendable, CaseIterable {
    case inviteMember = "invite_member"
    case removeMember = "remove_member"
    case changeRole = "change_role"
    case deleteFamily = "delete_family"
}

public enum ApprovalStatus: String, Codable, Sendable {
    case pending, executed, rejected, cancelled
}

/// Mirrors `public.request_action`: with a single admin there is nobody to ask, so the action executes immediately.
public enum ApprovalPolicy {
    public static func requiresSecondAdmin(adminCount: Int) -> Bool {
        adminCount >= 2
    }
}
