import CryptoKit
import Foundation

/// Event kinds emitted by the Open Island OMP extension module.
///
/// OMP (Oh My Pi) has no stdin/stdout hook protocol; its extension module
/// sends these kinds over the bridge socket. The set mirrors the OMP
/// lifecycle surface that Open Island can represent in the island UI
/// (see docs/exec-plans/active/2026-08-29-omp-integration-plan.md).
public enum OMPEventKind: String, Codable, Sendable {
    case sessionStart
    case prompt
    case toolCall
    case toolResult
    case stop
    case sessionEnd
}

/// Payload sent by the managed Open Island extension inside the OMP agent
/// runtime, one JSON object per bridge envelope.
///
/// OMP does not expose a stable session identifier to extensions, so the
/// module reports a `sessionKey` derived from the session file path (falling
/// back to cwd). Open Island treats `sessionKey` as the bridge-level session
/// ID (`AgentSession.id`), exactly like every other agent's `session_id`.
public struct OMPEventPayload: Equatable, Codable, Sendable {
    public var kind: OMPEventKind
    /// Stable session identity: hash of the OMP session file path, or a
    /// cwd-derived key when the session file is not yet known.
    public var sessionKey: String
    public var cwd: String
    public var prompt: String?
    public var lastAssistantMessage: String?
    public var toolName: String?
    public var toolInputPreview: String?
    public var isError: Bool?
    public var stopHookActive: Bool?
    public var sessionFile: String?
    public var terminalApp: String?
    public var terminalSessionID: String?
    public var terminalTTY: String?
    public var terminalTitle: String?

    private enum CodingKeys: String, CodingKey {
        case kind
        case sessionKey = "session_key"
        case cwd
        case prompt
        case lastAssistantMessage = "last_assistant_message"
        case toolName = "tool_name"
        case toolInputPreview = "tool_input_preview"
        case isError = "is_error"
        case stopHookActive = "stop_hook_active"
        case sessionFile = "session_file"
        case terminalApp = "terminal_app"
        case terminalSessionID = "terminal_session_id"
        case terminalTTY = "terminal_tty"
        case terminalTitle = "terminal_title"
    }

    public init(
        kind: OMPEventKind,
        sessionKey: String,
        cwd: String,
        prompt: String? = nil,
        lastAssistantMessage: String? = nil,
        toolName: String? = nil,
        toolInputPreview: String? = nil,
        isError: Bool? = nil,
        stopHookActive: Bool? = nil,
        sessionFile: String? = nil,
        terminalApp: String? = nil,
        terminalSessionID: String? = nil,
        terminalTTY: String? = nil,
        terminalTitle: String? = nil
    ) {
        self.kind = kind
        self.sessionKey = sessionKey
        self.cwd = cwd
        self.prompt = prompt
        self.lastAssistantMessage = lastAssistantMessage
        self.toolName = toolName
        self.toolInputPreview = toolInputPreview
        self.isError = isError
        self.stopHookActive = stopHookActive
        self.sessionFile = sessionFile
        self.terminalApp = terminalApp
        self.terminalSessionID = terminalSessionID
        self.terminalTTY = terminalTTY
        self.terminalTitle = terminalTitle
    }

    /// Produces the stable session key for an OMP session. Prefers a SHA-256
    /// prefix of the session file path; falls back to a cwd-derived key so
    /// events that arrive before the session file is known still map onto a
    /// consistent identity.
    public static func sessionKey(sessionFile: String?, cwd: String) -> String {
        if let sessionFile, !sessionFile.isEmpty {
            return "omp:" + Self.sha256Prefix(sessionFile)
        }
        return "omp:" + Self.sha256Prefix(cwd)
    }

    private static func sha256Prefix(_ value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        var hex = ""
        for byte in digest.prefix(16) {
            hex += String(format: "%02x", byte)
        }
        return hex
    }
}

public extension OMPEventPayload {
    var workspaceName: String {
        WorkspaceNameResolver.workspaceName(for: cwd)
    }

    var worktreeBranch: String? {
        WorkspaceNameResolver.worktreeBranch(for: cwd)
    }

    var sessionTitle: String {
        "OMP · \(workspaceName)"
    }

    var defaultJumpTarget: JumpTarget {
        JumpTarget(
            terminalApp: terminalApp ?? "Unknown",
            workspaceName: workspaceName,
            paneTitle: terminalTitle ?? "OMP \(sessionKey.suffix(8))",
            workingDirectory: cwd,
            terminalSessionID: terminalSessionID,
            terminalTTY: terminalTTY
        )
    }

    var defaultOMPMetadata: OMPSessionMetadata {
        OMPSessionMetadata(
            sessionFile: sessionFile,
            initialUserPrompt: prompt.map({ Self.clipped($0) }),
            lastUserPrompt: prompt.map({ Self.clipped($0) }),
            lastAssistantMessage: lastAssistantMessage.map({ Self.clipped($0) }),
            currentTool: toolName,
            currentToolInputPreview: toolInputPreview.map({ Self.clipped($0) })
        )
    }

    var implicitStartSummary: String {
        "Started OMP session in \(workspaceName)."
    }

    var promptSummary: String {
        if let prompt, !Self.clipped(prompt).isEmpty {
            return "Prompt: \(Self.clipped(prompt))"
        }
        return "OMP received a new prompt in \(workspaceName)."
    }

    var toolSummary: String {
        if let toolName {
            if let toolInputPreview, !Self.clipped(toolInputPreview).isEmpty {
                return "Running \(toolName): \(Self.clipped(toolInputPreview))"
            }
            return "Running \(toolName)"
        }
        return "Running an OMP tool in \(workspaceName)."
    }

    var toolResultSummary: String {
        let tool = toolName ?? "tool"
        if isError == true {
            return "\(tool) failed in \(workspaceName)."
        }
        return "\(tool) finished in \(workspaceName)."
    }

    var stopSummary: String {
        if let lastAssistantMessage, !Self.clipped(lastAssistantMessage).isEmpty {
            return Self.clipped(lastAssistantMessage)
        }
        return "OMP completed a turn in \(workspaceName)."
    }

    var sessionEndSummary: String {
        "OMP session ended in \(workspaceName)."
    }

    static func clipped(_ value: String, limit: Int = 160) -> String {
        let trimmed = value
            .replacingOccurrences(of: "\r", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit)) + "…"
    }
}

public struct OMPSessionMetadata: Equatable, Codable, Sendable {
    public var sessionFile: String?
    public var initialUserPrompt: String?
    public var lastUserPrompt: String?
    public var lastAssistantMessage: String?
    public var currentTool: String?
    public var currentToolInputPreview: String?

    public init(
        sessionFile: String? = nil,
        initialUserPrompt: String? = nil,
        lastUserPrompt: String? = nil,
        lastAssistantMessage: String? = nil,
        currentTool: String? = nil,
        currentToolInputPreview: String? = nil
    ) {
        self.sessionFile = sessionFile
        self.initialUserPrompt = initialUserPrompt
        self.lastUserPrompt = lastUserPrompt
        self.lastAssistantMessage = lastAssistantMessage
        self.currentTool = currentTool
        self.currentToolInputPreview = currentToolInputPreview
    }

    public var isEmpty: Bool {
        sessionFile == nil
            && initialUserPrompt == nil
            && lastUserPrompt == nil
            && lastAssistantMessage == nil
            && currentTool == nil
            && currentToolInputPreview == nil
    }
}
