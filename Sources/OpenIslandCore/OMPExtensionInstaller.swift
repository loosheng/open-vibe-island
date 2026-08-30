import Foundation

public struct OMPExtensionInstallationStatus: Equatable, Sendable, Codable {
    public var ompAgentDirectory: URL
    public var extensionsDirectory: URL
    public var extensionFileURL: URL
    public var isInstalled: Bool
    /// True when the file exists but its contents no longer match the
    /// bundled extension (stale copy from an older Open Island version).
    public var needsUpdate: Bool

    public init(
        ompAgentDirectory: URL,
        extensionsDirectory: URL,
        extensionFileURL: URL,
        isInstalled: Bool,
        needsUpdate: Bool
    ) {
        self.ompAgentDirectory = ompAgentDirectory
        self.extensionsDirectory = extensionsDirectory
        self.extensionFileURL = extensionFileURL
        self.isInstalled = isInstalled
        self.needsUpdate = needsUpdate
    }
}

/// Installs/uninstalls the managed Open Island extension module for OMP
/// (Oh My Pi) at `~/.omp/agent/extensions/open-island-omp.ts`.
///
/// OMP has no stdin/stdout hook protocol: its only interception surface is
/// in-process TypeScript extension modules. OMP's own loader is the delivery
/// mechanism — this installer just writes, verifies, and removes the managed
/// file. The module is identified by its filename plus a first-line marker
/// comment so uninstall never touches user-authored extensions.
public enum OMPExtensionInstaller {
    public static let managedFileName = "open-island-omp.ts"
    public static let markerComment = "// open-island: managed omp extension — do not edit"

    /// Default agent directory used by omp 18.x. `~/.omp/agent` is the
    /// primary `USER_CONFIG_BASES` entry (`~/.omp/agent`, `~/.claude`,
    /// `~/.codex`, `~/.gemini` are all scanned; installing into the omp
    /// primary keeps the module scoped to omp itself).
    public static func defaultAgentDirectory(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".omp", isDirectory: true)
            .appendingPathComponent("agent", isDirectory: true)
    }

    public static func extensionsDirectory(agentDirectory: URL) -> URL {
        agentDirectory.appendingPathComponent("extensions", isDirectory: true)
    }

    public static func extensionFileURL(agentDirectory: URL) -> URL {
        extensionsDirectory(agentDirectory: agentDirectory)
            .appendingPathComponent(managedFileName)
    }

    /// The bundled extension module source. Embedded as a string (instead of
    /// a packaged resource) so it works identically under `swift run`, Xcode
    /// builds, and the packaged .app — no bundle-path resolution.
    public static var moduleSource: String { OMPExtensionModule.source }

    /// True when `contents` starts with the managed marker. Uninstall only
    /// removes marker-identified files, mirroring the Kimi installer's
    /// marker-comment protection for user-authored configuration.
    public static func isManagedModule(_ contents: String) -> Bool {
        guard let firstLine = contents.split(separator: "\n", omittingEmptySubsequences: false).first else {
            return false
        }
        return firstLine.trimmingCharacters(in: .whitespaces) == markerComment
    }

    public enum InstallError: Error, LocalizedError {
        case existingFileNotManaged(URL)

        public var errorDescription: String? {
            switch self {
            case let .existingFileNotManaged(url):
                "Refusing to overwrite user-authored OMP extension at \(url.path) (missing Open Island marker)."
            }
        }
    }

    /// Computes the mutation for an install: returns the module source when
    /// the file needs to be created or rewritten, nil when already current.
    public static func installContents(
        existingContents: String?,
        moduleSource: String = OMPExtensionModule.source
    ) -> String? {
        guard let existingContents else {
            return moduleSource
        }
        guard isManagedModule(existingContents) else {
            return nil
        }
        return existingContents == moduleSource ? nil : moduleSource
    }

    public static func status(
        agentDirectory: URL = defaultAgentDirectory(),
        fileManager: FileManager = .default
    ) -> OMPExtensionInstallationStatus {
        let extensionsDir = extensionsDirectory(agentDirectory: agentDirectory)
        let fileURL = extensionFileURL(agentDirectory: agentDirectory)
        let contents = try? String(contentsOf: fileURL, encoding: .utf8)

        let installed: Bool
        let needsUpdate: Bool
        if let contents, isManagedModule(contents) {
            installed = true
            needsUpdate = contents != OMPExtensionModule.source
        } else if let contents {
            // User-authored file at the managed path: report not installed
            // and never overwrite it implicitly.
            installed = false
            needsUpdate = false
            _ = contents
        } else {
            installed = false
            needsUpdate = false
        }

        return OMPExtensionInstallationStatus(
            ompAgentDirectory: agentDirectory,
            extensionsDirectory: extensionsDir,
            extensionFileURL: fileURL,
            isInstalled: installed,
            needsUpdate: needsUpdate
        )
    }
}

/// High-level install/uninstall/status operations over `OMPExtensionInstaller`.
public final class OMPExtensionInstallationManager: @unchecked Sendable {
    public let agentDirectory: URL
    private let fileManager: FileManager

    public init(
        agentDirectory: URL = OMPExtensionInstaller.defaultAgentDirectory(),
        fileManager: FileManager = .default
    ) {
        self.agentDirectory = agentDirectory
        self.fileManager = fileManager
    }

    public func status() throws -> OMPExtensionInstallationStatus {
        OMPExtensionInstaller.status(agentDirectory: agentDirectory, fileManager: fileManager)
    }

    @discardableResult
    public func install() throws -> OMPExtensionInstallationStatus {
        let extensionsDir = OMPExtensionInstaller.extensionsDirectory(agentDirectory: agentDirectory)
        let fileURL = OMPExtensionInstaller.extensionFileURL(agentDirectory: agentDirectory)
        try fileManager.createDirectory(at: extensionsDir, withIntermediateDirectories: true)

        let existingContents = try? String(contentsOf: fileURL, encoding: .utf8)

        if let existingContents, !OMPExtensionInstaller.isManagedModule(existingContents) {
            throw OMPExtensionInstaller.InstallError.existingFileNotManaged(fileURL)
        }

        let target = OMPExtensionInstaller.installContents(existingContents: existingContents)
        if let target {
            try backupFile(at: fileURL)
            try target.write(to: fileURL, atomically: true, encoding: .utf8)
        }

        return try status()
    }

    @discardableResult
    public func uninstall() throws -> OMPExtensionInstallationStatus {
        let fileURL = OMPExtensionInstaller.extensionFileURL(agentDirectory: agentDirectory)
        let existingContents = try? String(contentsOf: fileURL, encoding: .utf8)

        // Only remove the managed module; a user-authored file with the same
        // name is left untouched (fail-safe, mirrors Kimi marker policy).
        if let existingContents, OMPExtensionInstaller.isManagedModule(existingContents) {
            try fileManager.removeItem(at: fileURL)
        }

        return try status()
    }

    private func backupFile(at url: URL) throws {
        guard fileManager.fileExists(atPath: url.path) else { return }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let timestamp = formatter.string(from: .now).replacingOccurrences(of: ":", with: "-")
        let backupURL = url.appendingPathExtension("backup.\(timestamp)")
        if fileManager.fileExists(atPath: backupURL.path) {
            try fileManager.removeItem(at: backupURL)
        }
        try fileManager.copyItem(at: url, to: backupURL)
    }
}

/// The TypeScript extension module source shipped inside the app.
///
/// Kept as a Swift string constant so the installer is fully self-contained.
/// The module is loaded by OMP's own extension loader (no npm dependency —
/// it only uses `node:net`). Its first line MUST equal
/// `OMPExtensionInstaller.markerComment`.
public enum OMPExtensionModule {
    public static let source: String = """
    \(OMPExtensionInstaller.markerComment)
    // Open Island bridge extension for OMP (Oh My Pi).
    // Sends OMP lifecycle events to the Open Island app over a local Unix
    // socket. Fail-open: any transport error is swallowed so the agent loop
    // is never disturbed. Protocol: newline-delimited JSON envelopes
    // { "type": "command", "command": { "type": "processOMPEvent", "ompEvent": {...} } }.
    import * as net from "node:net";
    import * as fs from "node:fs";
    import * as os from "node:os";
    import * as path from "node:path";

    const SOCKET_CANDIDATES = [
        path.join(os.homedir(), "Library", "Application Support", "OpenIsland", "bridge.sock"),
        path.join("/tmp", `open-island-${process.getuid()}.sock`),
    ];

    const RECONNECT_BASE_MS = 500;
    const RECONNECT_MAX_MS = 8000;

    export default function (pi) {
      let socket = null;
      let reconnectDelay = RECONNECT_BASE_MS;
      let reconnectTimer = null;
      let disposed = false;
      let cachedGhosttySessionID = undefined;
      function currentSocketPath() {
        const override = process.env.OPEN_ISLAND_SOCKET_PATH;
        if (override) return override;
        for (const candidate of SOCKET_CANDIDATES) {
          try {
            const fs = require("node:fs");
            fs.accessSync(candidate);
            return candidate;
          } catch {}
        }
        return SOCKET_CANDIDATES[0];
      }

      function send(event) {
        if (disposed || !socket || socket.destroyed) return;
        const payload = {
          type: "command",
          command: { type: "processOMPEvent", ompEvent: event },
        };
        socket.write(JSON.stringify(payload) + "\\n");
      }

      function connect() {
        if (disposed) return;
        const socketPath = currentSocketPath();
        const next = net.createConnection(socketPath);

        next.on("connect", () => {
          reconnectDelay = RECONNECT_BASE_MS;
          socket = next;
        });
        next.on("data", () => {
          // Responses are plain acknowledgements; nothing to do.
        });
        next.on("error", () => {
          if (socket === next) socket = null;
          next.destroy();
          scheduleReconnect();
        });
        next.on("close", () => {
          if (socket === next) socket = null;
          scheduleReconnect();
        });
      }

      function scheduleReconnect() {
        if (disposed || reconnectTimer) return;
        reconnectTimer = setTimeout(() => {
          reconnectTimer = null;
          if (!socket) connect();
        }, reconnectDelay);
        reconnectDelay = Math.min(reconnectDelay * 2, RECONNECT_MAX_MS);
      }

      function ghosttyFocusedSessionID() {
        if (cachedGhosttySessionID) return cachedGhosttySessionID;
        try {
          const { execFileSync } = require("node:child_process");
          const out = execFileSync(
            "/usr/bin/osascript",
            [
              "-e",
              'tell application "Ghostty"\\nif not (it is running) then return ""\\ntell focused terminal of selected tab of front window\\nreturn (id as text)\\nend tell\\nend tell',
            ],
            { encoding: "utf8", timeout: 1500, stdio: ["ignore", "pipe", "ignore"] }
          );
          const id = String(out || "").trim();
          if (id) cachedGhosttySessionID = id;
          return cachedGhosttySessionID;
        } catch {
          return undefined;
        }
      }

      function terminalMetadata() {
        const env = process.env;
        let terminalApp = env.TERM_PROGRAM || undefined;
        if (env.GHOSTTY_RESOURCES_DIR || env.TERM_PROGRAM === "ghostty") terminalApp = "Ghostty";
        else if (env.ITERM_SESSION_ID || env.LC_TERMINAL === "iTerm2") terminalApp = "iTerm";
        else if (env.CMUX_WORKSPACE_ID || env.CMUX_SOCKET_PATH) terminalApp = "cmux";
        else if (env.WARP_IS_LOCAL_SHELL_SESSION) terminalApp = "Warp";
        else if (env.TERM_PROGRAM === "Apple_Terminal") terminalApp = "Terminal";
        else if (env.TERM_PROGRAM === "WezTerm") terminalApp = "WezTerm";
        let zellijTarget = undefined;
        if (env.ZELLIJ_PANE_ID) {
          zellijTarget = env.ZELLIJ_SESSION_NAME
            ? env.ZELLIJ_PANE_ID + ":" + env.ZELLIJ_SESSION_NAME
            : env.ZELLIJ_PANE_ID;
        }
        return {
          terminal_app: terminalApp,
          terminal_session_id:
            env.ITERM_SESSION_ID ||
            env.CMUX_SURFACE_ID ||
            (terminalApp === "Ghostty" ? ghosttyFocusedSessionID() : undefined),
          terminal_tty: env.TTY_PATH || undefined,
          terminal_title: env.terminal_title || undefined,
          herdr_tab_id: env.HERDR_TAB_ID || undefined,
          herdr_session_name: env.HERDR_SESSION || undefined,
          herdr_socket_path: env.HERDR_SOCKET_PATH || undefined,
          herdr_client_socket_path: env.HERDR_CLIENT_SOCKET_PATH || undefined,
          zellij_target: zellijTarget,
        };
      }

      function sessionFileOf() {
        return typeof pi?.sessionManager?.getSessionFile === "function"
          ? pi.sessionManager.getSessionFile()
          : undefined;
      }

      // OMP nests subagent session files inside the parent session's artifacts
      // directory: `<parent>.jsonl` minus its suffix becomes the artifacts dir,
      // and each child writes `<parent-dir>/<AgentId>.jsonl`. A session file
      // whose containing directory corresponds to an existing session JSONL is
      // therefore a subagent transcript (same rule as omp's
      // resolveBreadcrumbToInteractiveRoot walk-up). Main sessions report a
      // cwd-derived key before their file exists, so undefined => main.
      function isSubagentSession() {
        const sessionFile = sessionFileOf();
        if (!sessionFile) return false;
        try {
          // Child transcripts live at <parent-stem>/<AgentId>.jsonl where
          // <parent-stem>.jsonl is the parent session file in the same
          // directory as <parent-stem>/ ... i.e. the file's containing
          // directory itself corresponds to a session JSONL one level up:
          // dirname(sessionFile) + ".jsonl" exists => subagent.
          return fs.existsSync(path.dirname(sessionFile) + ".jsonl");
        } catch {
          return false;
        }
      }

      function baseEvent(kind, extra) {
        const sessionFile = sessionFileOf();
        return {
          kind,
          session_key: sessionFile ? "omp:" + sessionFile : "omp:" + process.cwd(),
          cwd: process.cwd(),
          session_file: sessionFile || undefined,
          from_subagent: isSubagentSession(),
          ...terminalMetadata(),
          ...extra,
        };
      }

      function clip(value, limit = 160) {
        if (typeof value !== "string") return undefined;
        const trimmed = value.replace(/\\r/g, "").trim();
        if (!trimmed) return undefined;
        return trimmed.length <= limit ? trimmed : trimmed.slice(0, limit) + "…";
      }

      function lastAssistantText() {
        try {
          const entries = pi?.sessionManager?.getEntries?.() ?? [];
          for (let i = entries.length - 1; i >= 0; i--) {
            const entry = entries[i];
            if (entry?.type === "message" && entry?.message?.role === "assistant") {
              const content = entry.message.content;
              if (Array.isArray(content)) {
                const text = content
                  .filter((c) => c?.type === "text")
                  .map((c) => c.text)
                  .join("\\n");
                if (text) return text;
              }
            }
          }
        } catch {}
        return undefined;
      }

      connect();

      pi.on("before_agent_start", (event) => {
        if (isSubagentSession()) return;
        send(baseEvent("prompt", { prompt: clip(event?.prompt, 400) }));
      });

      pi.on("tool_call", (event) => {
        if (isSubagentSession()) return undefined;
        const input = event?.input ?? {};
        const preview =
          typeof input.command === "string"
            ? input.command
            : typeof input.path === "string"
              ? input.path
              : typeof input.file_path === "string"
                ? input.file_path
                : undefined;
        send(
          baseEvent("toolCall", {
            tool_name: event?.toolName,
            tool_input_preview: clip(preview),
          })
        );
        // v1: never block. Blocking is available ({ block: true, reason }) but
        // approval stays inside the omp TUI; Open Island is observe-only.
        return undefined;
      });

      pi.on("tool_result", (event) => {
        if (isSubagentSession()) return;
        send(
          baseEvent("toolResult", {
            tool_name: event?.toolName,
            is_error: event?.isError === true,
          })
        );
      });

      pi.on("session_stop", (event) => {
        if (isSubagentSession()) return;
        send(
          baseEvent("stop", {
            last_assistant_message: clip(lastAssistantText() ?? event?.last_assistant_message, 400),
            stop_hook_active: event?.stop_hook_active === true,
          })
        );
      });

      pi.on("session_shutdown", () => {
        if (!isSubagentSession()) {
          send(baseEvent("sessionEnd", {}));
        }
        disposed = true;
        if (reconnectTimer) {
          clearTimeout(reconnectTimer);
          reconnectTimer = null;
        }
        if (socket) {
          socket.destroy();
          socket = null;
        }
      });
    }
    """
}
