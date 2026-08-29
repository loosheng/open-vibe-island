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
}
