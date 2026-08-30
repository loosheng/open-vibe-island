import Foundation
import Testing
@testable import OpenIslandCore

struct OMPHooksTests {
    // MARK: - Session key derivation

    @Test
    func sessionKeyIsStableForSameSessionFile() {
        let keyA = OMPEventPayload.sessionKey(sessionFile: "/home/u/.omp/agent/sessions/x/session.jsonl", cwd: "/tmp")
        let keyB = OMPEventPayload.sessionKey(sessionFile: "/home/u/.omp/agent/sessions/x/session.jsonl", cwd: "/other")
        #expect(keyA == keyB)
        #expect(keyA.hasPrefix("omp:"))
        #expect(keyA.count == "omp:".count + 32)
    }

    @Test
    func sessionKeyFallsBackToCwdWhenSessionFileMissing() {
        let key = OMPEventPayload.sessionKey(sessionFile: nil, cwd: "/tmp/work")
        #expect(key.hasPrefix("omp:"))
        #expect(key != OMPEventPayload.sessionKey(sessionFile: nil, cwd: "/tmp/other"))
    }

    // MARK: - Payload coding

    @Test
    func payloadRoundTripsThroughBridgeJSON() throws {
        let payload = OMPEventPayload(
            kind: .toolCall,
            sessionKey: "omp:abcdef",
            cwd: "/tmp/project",
            prompt: nil,
            toolName: "bash",
            toolInputPreview: "echo hi",
            isError: false,
            terminalApp: "Ghostty",
            terminalTTY: "/dev/ttys004"
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let data = try encoder.encode(payload)
        let decoded = try JSONDecoder().decode(OMPEventPayload.self, from: data)

        #expect(decoded == payload)
        #expect(String(data: data, encoding: .utf8)!.contains("\"tool_name\":\"bash\""))
        #expect(String(data: data, encoding: .utf8)!.contains("\"session_key\":\"omp:abcdef\""))
    }

    // MARK: - AgentTool wiring

    @Test
    func ompToolExposesExpectedIdentity() {
        #expect(AgentTool.omp.displayName == "OMP")
        #expect(AgentTool.omp.shortName == "OMP")
        #expect(!AgentTool.omp.isClaudeCodeFork)
        #expect(AgentTool.omp.brandColorHex.hasPrefix("#"))
    }

    @Test
    func ompSessionsAreTrackedLiveSessions() {
        let session = AgentSession(
            id: "omp:abcdef1234567890",
            title: "OMP · project",
            tool: .omp,
            origin: .live,
            phase: .running,
            summary: "Running",
            updatedAt: .now
        )
        #expect(session.isTrackedLiveSession)
        #expect(session.isVisibleInIsland == false) // not hook-managed yet, no process alive
    }

    // MARK: - Installer module identity

    @Test
    func moduleSourceCarriesManagedMarkerOnFirstLine() throws {
        let firstLine = try #require(OMPExtensionInstaller.moduleSource.split(separator: "\n").first)
        #expect(firstLine.trimmingCharacters(in: .whitespaces) == OMPExtensionInstaller.markerComment)
        #expect(OMPExtensionInstaller.isManagedModule(OMPExtensionInstaller.moduleSource))
    }

    @Test
    func moduleSourceCapturesGhosttySessionIDForHostedHerdr() {
        let source = OMPExtensionInstaller.moduleSource
        #expect(source.contains("ghosttyFocusedSessionID"))
        #expect(source.contains("cachedGhosttySessionID"))
        #expect(source.contains("herdr_tab_id"))
        #expect(source.contains("env.HERDR_TAB_ID"))
        #expect(source.contains("env.HERDR_SESSION"))
        #expect(source.contains("env.HERDR_SOCKET_PATH"))
        #expect(source.contains("env.HERDR_CLIENT_SOCKET_PATH"))
        #expect(!source.contains("terminalApp = \"herdr\""))
    }

    @Test
    func userAuthoredModuleIsNotManaged() {
        #expect(!OMPExtensionInstaller.isManagedModule("export default function (pi) {}\n"))
        #expect(!OMPExtensionInstaller.isManagedModule(""))
    }

    // MARK: - Install contents computation

    @Test
    func installContentsCreatesModuleWhenFileMissing() {
        let contents = OMPExtensionInstaller.installContents(existingContents: nil)
        #expect(contents == OMPExtensionInstaller.moduleSource)
    }

    @Test
    func installContentsIsIdempotentForCurrentModule() {
        let result = OMPExtensionInstaller.installContents(existingContents: OMPExtensionInstaller.moduleSource)
        #expect(result == nil)
    }

    @Test
    func installContentsRewritesStaleManagedModule() {
        let stale = OMPExtensionInstaller.markerComment + "\n// old version\nexport default function (pi) {}\n"
        let result = OMPExtensionInstaller.installContents(existingContents: stale)
        #expect(result == OMPExtensionInstaller.moduleSource)
    }

    @Test
    func installContentsRefusesToTouchUserAuthoredFile() {
        let userModule = "export default function (pi) { /* mine */ }\n"
        let result = OMPExtensionInstaller.installContents(existingContents: userModule)
        #expect(result == nil)
    }

    // MARK: - Manager file operations (temp directory)

    @Test
    func installWritesModuleAndStatusReportsInstalled() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("omp-inst-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let manager = OMPExtensionInstallationManager(agentDirectory: dir)
        let status = try manager.install()

        #expect(status.isInstalled)
        #expect(!status.needsUpdate)
        #expect(FileManager.default.fileExists(atPath: status.extensionFileURL.path))
        #expect(status.extensionFileURL.lastPathComponent == OMPExtensionInstaller.managedFileName)

        let written = try String(contentsOf: status.extensionFileURL, encoding: .utf8)
        #expect(written == OMPExtensionInstaller.moduleSource)
    }

    @Test
    func installIsIdempotent() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("omp-inst-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let manager = OMPExtensionInstallationManager(agentDirectory: dir)
        _ = try manager.install()
        let second = try manager.install()

        #expect(second.isInstalled)
        #expect(!second.needsUpdate)
    }

    @Test
    func installThrowsOnUserAuthoredFileAtManagedPath() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("omp-inst-tests-\(UUID().uuidString)", isDirectory: true)
        let extensionsDir = OMPExtensionInstaller.extensionsDirectory(agentDirectory: dir)
        try FileManager.default.createDirectory(at: extensionsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = OMPExtensionInstaller.extensionFileURL(agentDirectory: dir)
        try "export default function (pi) {}\n".write(to: fileURL, atomically: true, encoding: .utf8)

        let manager = OMPExtensionInstallationManager(agentDirectory: dir)
        #expect(throws: OMPExtensionInstaller.InstallError.self) {
            try manager.install()
        }
        // User file untouched.
        let after = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(after == "export default function (pi) {}\n")
    }

    @Test
    func uninstallRemovesOnlyManagedModule() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("omp-inst-tests-\(UUID().uuidString)", isDirectory: true)
        let extensionsDir = OMPExtensionInstaller.extensionsDirectory(agentDirectory: dir)
        try FileManager.default.createDirectory(at: extensionsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // A user-authored extension alongside the managed one.
        let userFileURL = extensionsDir.appendingPathComponent("my-own.ts")
        try "export default function (pi) {}\n".write(to: userFileURL, atomically: true, encoding: .utf8)

        let manager = OMPExtensionInstallationManager(agentDirectory: dir)
        _ = try manager.install()
        let afterUninstall = try manager.uninstall()

        #expect(!afterUninstall.isInstalled)
        #expect(!FileManager.default.fileExists(atPath: afterUninstall.extensionFileURL.path))
        // User extension preserved.
        #expect(FileManager.default.fileExists(atPath: userFileURL.path))
    }

    @Test
    func uninstallWithoutInstallIsClean() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("omp-inst-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let manager = OMPExtensionInstallationManager(agentDirectory: dir)
        let status = try manager.uninstall()
        #expect(!status.isInstalled)
    }

    // MARK: - SessionState integration

    @Test
    func ompMetadataEventUpdatesSession() {
        let session = AgentSession(
            id: "omp:abcdef1234567890",
            title: "OMP · project",
            tool: .omp,
            origin: .live,
            phase: .running,
            summary: "Running",
            updatedAt: .now
        )
        var state = SessionState(sessions: [session])

        let metadata = OMPSessionMetadata(
            sessionFile: "/tmp/s.jsonl",
            initialUserPrompt: "hello",
            lastUserPrompt: "hello",
            lastAssistantMessage: "hi there",
            currentTool: "bash",
            currentToolInputPreview: "echo hi"
        )
        state.apply(.ompSessionMetadataUpdated(
            OMPSessionMetadataUpdated(sessionID: session.id, ompMetadata: metadata, timestamp: .now)
        ))

        let updated = state.session(id: session.id)
        #expect(updated?.ompMetadata == metadata)
        #expect(updated?.currentToolName == "bash")
        #expect(updated?.latestUserPromptText == "hello")
        #expect(updated?.lastAssistantMessageText == "hi there")
    }

    @Test
    func ompStopCompletesAndSessionEndMarksEnded() {
        var session = AgentSession(
            id: "omp:abcdef1234567890",
            title: "OMP · project",
            tool: .omp,
            origin: .live,
            phase: .running,
            summary: "Running",
            updatedAt: .now
        )
        session.isHookManaged = true
        var state = SessionState(sessions: [session])

        state.apply(.sessionCompleted(
            SessionCompleted(sessionID: session.id, summary: "done", timestamp: .now)
        ))
        #expect(state.session(id: session.id)?.phase == .completed)
        #expect(state.session(id: session.id)?.isVisibleInIsland == true)

        state.apply(.sessionCompleted(
            SessionCompleted(sessionID: session.id, summary: "ended", timestamp: .now, isSessionEnd: true)
        ))
        #expect(state.session(id: session.id)?.isSessionEnded == true)
        #expect(state.session(id: session.id)?.isVisibleInIsland == false)
    }

    // MARK: - Subagent suppression

    @Test
    func pathIndicatesSubagentMatchesOMPLayout() throws {
        // Mirror omp's on-disk layout: main session at
        // <sessionsDir>/<stem>.jsonl, subagent at <sessionsDir>/<stem>/<AgentId>.jsonl.
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("omp-layout-\(UUID().uuidString)", isDirectory: true)
        let sessionsDir = root.appendingPathComponent("sessions")
        let stem = "2026-01-01T00-00-00-000Z_00000000-0000-0000-0000-000000000000"
        let artifactsDir = sessionsDir.appendingPathComponent(stem, isDirectory: true)
        try FileManager.default.createDirectory(at: artifactsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let mainFile = sessionsDir.appendingPathComponent(stem + ".jsonl")
        try "{}".write(to: mainFile, atomically: true, encoding: .utf8)
        let subFile = artifactsDir.appendingPathComponent("Helper.jsonl")
        try "{}".write(to: subFile, atomically: true, encoding: .utf8)

        #expect(!OMPEventPayload.pathIndicatesSubagent(mainFile.path))
        #expect(OMPEventPayload.pathIndicatesSubagent(subFile.path))
        // A session file whose parent dir has no sibling .jsonl is main.
        let other = root.appendingPathComponent("other.jsonl")
        try "{}".write(to: other, atomically: true, encoding: .utf8)
        #expect(!OMPEventPayload.pathIndicatesSubagent(other.path))
    }

    @Test
    func fromSubagentFlagClassifiesEvent() {
        var payload = OMPEventPayload(kind: .stop, sessionKey: "omp:x", cwd: "/tmp")
        #expect(!payload.isSubagentSession)

        payload.fromSubagent = true
        #expect(payload.isSubagentSession)

        // Extension flag survives wire coding.
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let data = try! encoder.encode(payload)
        let decoded = try! JSONDecoder().decode(OMPEventPayload.self, from: data)
        #expect(decoded.isSubagentSession)
        #expect(String(data: data, encoding: .utf8)!.contains("\"from_subagent\":true"))
    }

    @Test
    func nilSessionFileIsNeverSubagent() {
        let payload = OMPEventPayload(
            kind: .prompt,
            sessionKey: "omp:cwd",
            cwd: "/tmp",
            prompt: "hi"
        )
        #expect(payload.sessionFile == nil)
        #expect(!payload.isSubagentSession)
    }

    @Test
    func moduleSourceSuppressesSubagentEvents() {
        let source = OMPExtensionInstaller.moduleSource
        #expect(source.contains("isSubagentSession"))
        // Every handler must guard before sending.
        for handler in ["before_agent_start", "tool_call", "tool_result", "session_stop", "session_shutdown"] {
            let handlerRange = source.range(of: handler)!
            let afterHandler = source[handlerRange.upperBound...]
            let guardRange = afterHandler.range(of: "isSubagentSession()")
            #expect(guardRange != nil, "handler \(handler) lacks subagent guard")
            if let guardRange {
                let sendRange = afterHandler.range(of: "send(")
                #expect(sendRange != nil && guardRange.lowerBound < sendRange!.lowerBound,
                        "guard must precede send in \(handler)")
            }
        }
    }
}
