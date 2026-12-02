import Foundation

struct AntigravityResumeInput {
    var sessionID: String?
    var workingDirectory: URL?
    var binaryOverride: String?
}

enum AntigravityStrategyUsed {
    case resumeByID
    case none
}

struct AntigravityResumeResult {
    let launched: Bool
    let strategy: AntigravityStrategyUsed
    let error: String?
    let command: String?
}

/// Extracts the Antigravity CLI conversation ID from the local artifact path.
/// Antigravity brain artifacts live under
/// `~/.gemini/antigravity/brain/<conversation-id>/*.md`.
enum AntigravitySessionIDHelper {
    static func artifactID(fromArtifactURL url: URL) -> String? {
        guard let conversationID = conversationID(fromArtifactURL: url) else { return nil }
        let artifact = url.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !artifact.isEmpty else { return conversationID }
        return "\(conversationID)#\(artifact)"
    }

    static func conversationID(fromArtifactURL url: URL) -> String? {
        let comps = url.pathComponents
        if let i = comps.firstIndex(of: "brain"), i + 1 < comps.count {
            let id = comps[i + 1].trimmingCharacters(in: .whitespacesAndNewlines)
            return id.isEmpty ? nil : id
        }
        let id = url.deletingLastPathComponent().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? nil : id
    }

    static func isCLI(_ session: Session) -> Bool {
        guard session.source == .antigravity else { return false }
        if let surface = session.surface { return surface == .cli }
        let path = URL(fileURLWithPath: session.filePath).pathComponents
        return path.indices.dropLast().contains { path[$0] == "antigravity-cli" && path[$0 + 1] == "brain" }
    }

    static func isDesktop(_ session: Session) -> Bool {
        guard session.source == .antigravity else { return false }
        if let surface = session.surface { return surface == .desktop }
        let url = URL(fileURLWithPath: session.filePath)
        let path = url.pathComponents
        return url.pathExtension.lowercased() == "md"
            || path.indices.dropLast().contains { path[$0] == "antigravity" && path[$0 + 1] == "brain" }
    }

    static func deriveSessionID(from session: Session) -> String? {
        guard session.source == .antigravity else { return nil }
        let conversationID = session.id.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let conversationID, !conversationID.isEmpty else { return nil }
        return conversationID
    }
}
