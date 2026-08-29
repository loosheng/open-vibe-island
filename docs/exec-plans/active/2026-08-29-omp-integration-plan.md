# OMP (Oh My Pi) Integration Plan

Status: implemented (branch docs/omp-integration-plan). End-to-end verified against OMP 18.0.10 on 2026-08-29.

## Problem

Open Island supports 10 coding agents (Claude Code, Codex, Gemini CLI, OpenCode, Cursor, Qoder, Qwen, Factory, CodeBuddy, Kimi CLI). OMP (`@oh-my-pi/pi-coding-agent`, `omp` CLI) is not among them. OMP users get no session visibility, no island notifications, and no jump-back.

OMP is architecturally different from every currently supported agent, and that difference dictates the integration design: **OMP has no stdin/stdout hook protocol**. Its extensibility is in-process TypeScript modules loaded into the agent runtime itself.

## Verified facts (OMP 18.0.10, inspected in installed package + live test)

### Extension model — the only supported interception path

- Extensions are TS/JS modules discovered from:
  - `~/.omp/agent/extensions/*.ts|js` (user level; `USER_CONFIG_BASES` also includes `.claude`, `.codex`, `.gemini` dirs)
  - `<project>/.omp/extensions/`, `<project>/.claude/extensions/` (project level)
  - `extensions:` key in config.yml, `--extension/-e` CLI flag, installed plugins
- A module default-exports a factory. The official docs mark `HookAPI` as legacy and recommend `ExtensionAPI` for new work; both share the same event bus (`HookAPI` handlers are bound through the extension runner).
- Event surface (verified against `src/extensibility/extensions/types.ts` and `src/extensibility/shared-events.ts`):
  - `session_start`, `session_shutdown`, `before_agent_start {prompt}`, `agent_start/end`, `turn_start/end`
  - `tool_call {toolCallId, toolName, input}` → handler may return `{ block: true, reason }` to block, or `{ input }` to replace tool input
  - `tool_result {toolCallId, toolName, input, content, isError}` → may override result
  - `tool_approval_requested {sessionId, toolCallId, toolName, reason, approvalMode}` (notification-grade; approval UI itself is TUI-internal)
  - `session_stop {messages, turn_id, last_assistant_message, session_id, session_file, stop_hook_active}` — exact Claude/Codex `Stop` analog, payload-compatible
  - `session_before_switch` (cancelable), `session_switch {reason, previousSessionFile}`, `session_compact`, subagent lifecycle events
- `ctx.ui` (notify/select/confirm/input/setStatus) exists, but extension UI only renders inside the running `omp` TUI — it cannot surface Open Island dialogs, and RPC-mode hosts answer UI requests via `extension_ui_request` frames.

### Live test performed (2026-08-29)

A test extension dropped into `~/.omp/agent/extensions/` auto-loaded on `omp -p` startup and logged: `session_start`, `before_agent_start`, `tool_call:bash`, `session_stop` (with last assistant message JSON), `session_shutdown`. A `tool_call` handler returning `{ block: true, reason: "blocked by open-island test" }` successfully blocked an `echo` command; the model received the block reason as the tool error and adapted. Cleanup: test files deleted.

### Bridge compatibility assessment

The Open Island bridge protocol is newline-delimited JSON over `~/Library/Application Support/OpenIsland/bridge.sock` (`BridgeCodec`), with envelopes `hello` / `event` / `command` / `response`. `BridgeCommand.processClaudeHook(ClaudeHookPayload)` expects fields OMP does not emit (`session_id` is non-optional, Claude event enum values). An OMP extension cannot send raw Claude hook payloads; a thin OMP-specific mapping is required.

## Design

### Architecture

```
omp runtime (in-process)
  │  extension module (~/.omp/agent/extensions/open-island.ts)
  │  subscribes: session_start / before_agent_start / tool_call /
  │              tool_result / session_stop / session_shutdown
  ▼
Unix socket (newline-delimited JSON)
  │  new BridgeCommand.processOMPEvent(OMPEventPayload)   ← new, additive
  ▼
BridgeServer → AppModel → island UI
```

The extension is a **self-contained single TS file shipped by this repo** (no npm dependency — the module only uses `node:net`/`node:fs` and never imports `@oh-my-pi/pi-coding-agent` at runtime, so it loads regardless of how omp was installed). OMP's own loader is the delivery mechanism; Open Island only needs to **install/uninstall/verify the file**, exactly the managed-installer pattern used for every other agent.

### OMP event → Open Island model mapping

| OMP event | Maps to | Notes |
|---|---|---|
| `session_start` (via `before_agent_start` first-seen + `session_switch {reason:"new"/"resume"}`) | `SessionStart` | OMP has no session_id at start; use `session_file` path hash as stable session key once available, fall back to `cwd+PID` |
| `before_agent_start {prompt}` | `UserPromptSubmit` | prompt text is on the event |
| `tool_call` | `PreToolUse` (+ optional block) | map `toolName`/`input`; block directive maps 1:1 to Claude `PreToolUse` deny semantics (verified working) |
| `tool_result` | `PostToolUse` | `isError` → `PostToolUseFailure` |
| `session_stop` | `Stop` | fields line up with Claude `Stop` incl. `stop_hook_active` |
| `session_shutdown` | `SessionEnd` | |
| `session_before_switch {reason:"new"}` | cancelable "clear" guard (parity with Claude `SessionStart` source) | phase 2 |
| `tool_approval_requested` | telemetry only in v1 | approval UI stays in omp TUI; Open Island shows "omp is awaiting approval" activity card |

### Scope decision — what v1 does NOT do

- **No outbound directives to omp except `tool_call` block.** Approval (allow/deny) round-trip is impossible without owning the TUI: omp's approval prompts are rendered by its own TUI; an extension can observe `tool_approval_requested` but not resolve it, and blocking via `tool_call` happens *before* omp's native approval. The fail-open principle still holds: if the bridge is down, the extension must swallow all errors and never throw into the agent loop.
- **No transcript discovery.** omp sessions live in `~/.omp/agent/sessions/<path-slug>/*.jsonl` with an omp-specific schema (verified). v1 is hook-streaming-only, matching the shipped Gemini/OpenCode/Kimi strategy; transcript backfill is a follow-up.
- **No `session_id` guarantees.** OMP generates UUIDs internally; the extension reports `session_file` + `cwd` + terminal TTY and Open Island keys the session on a hash of those, same approach as Kimi (hook-managed, process-assisted liveness).

## Implementation slices

Mirrors the Kimi CLI slice (#362, `375d0c4`) — that PR is the template: installer + enum/UI wiring + process discovery + tests, ~19 files.

1. **Core: payload + bridge command** (OpenIslandCore)
   - `OMPEvent.swift`: `OMPEventPayload` (Sendable/Codable per repo convention) with `kind` (`sessionStart`, `prompt`, `toolCall`, `toolResult`, `stop`, `sessionEnd`), `sessionKey`, `cwd`, `prompt`, `toolName`, `toolInputPreview`, `isError`, `terminalApp/TTY` (extension reads omp env vars it runs under: `GHOSTTY_RESOURCES_DIR`, `ITERM_SESSION_ID`, … — reuse `withRuntimeContext`-style enrichment on the Swift side instead), `sessionFile`.
   - `BridgeTransport.swift`: add `processOMPEvent(OMPEventPayload)` command + acknowledged response (no directives in v1 except none; keep door open).
   - `BridgeServer.swift`: `handleOMPEvent` — create/restore session keyed on `sessionKey`, map to `AgentTool.omp`, phase transitions identical to the Claude path (reuse `ensureClaudeSessionExists`-style helpers pattern).
2. **Core: `AgentTool.omp`** (`AgentSession.swift`)
   - `case omp`; displayName "OMP"; shortName "OMP"; brandColorHex (pick unused hue, e.g. `#38bdf8`); **not** `isClaudeCodeFork`.
   - `AgentHookIntent.AgentIdentifier`: `case omp` (raw value stable; new case is append-only per doc comment).
   - `SessionState` / `isTrackedLiveSession` inclusion (the P1 Kimi review lesson — without it, ProcessMonitoringCoordinator silently drops omp sessions).
3. **Installer + manager** (OpenIslandCore)
   - `OMPExtensionInstaller.swift`: managed-marker pattern (like `KimiHookInstaller`'s marker comment) applied to file install: write `open-island-omp.ts` into `~/.omp/agent/extensions/` (user level — omp project-level `.omp/extensions/` would leak into every repo the user opens omp in; user-level matches installer semantics of other agents). Uninstall removes only the marker-identified file. Status check verifies file presence + marker + content hash.
   - `OMPExtensionInstallationManager.swift`: mirror `KimiHookInstallationManager` (Codable status, install/uninstall/status API).
4. **App wiring** (OpenIslandApp)
   - `ActiveAgentProcessDiscovery`: `isOMPProcess` (binary basename `omp`, guard against `omp-*` subcommands the way `isKimiProcess` does).
   - `ProcessMonitoringCoordinator`: omp in live-session keep-alive set (hook-managed UUIDs unrecoverable from ps/lsof).
   - `HookInstallationCoordinator`, `AppModel` startup auto-install, `SettingsView` + `ControlCenterView` entries, `OpenIslandSetupCLI` subcommands `installOMP` / `statusOMP` / `uninstallOMP`, README/README.zh-CN agent table + count.
5. **Extension module asset**
   - New asset file (e.g. `Sources/OpenIslandCore/Resources/open-island-omp.ts`, packaged and located like the hooks binary via `HooksBinaryLocator`-style resolution, or embedded string in the installer — decide at implementation; embedded string avoids Resource-bundle edge cases in `swift run` vs Xcode).
   - Behavior: all handlers wrapped in try/catch fail-open; single persistent socket connection with reconnect backoff; send only minimal JSON (no omp internals leak); terminal metadata read from `process.env` at event time.
6. **Tests** (Tests/OpenIslandCoreTests)
   - `OMPHooksTests.swift` mirroring `KimiHooksTests`: installer install/uninstall/status idempotency, marker preservation, payload decode mapping, `resolvedAgentTool`-equivalent dispatch, `isTrackedLiveSession` inclusion.

## Verification path

- Unit: `swift test --filter OMPHooksTests` (or repo's runner convention).
- Integration smoke (manual, deterministic): install via Settings or `OpenIslandSetup installOMP`, run `omp -p "run echo hello"` in a supported terminal with the dev app running (`scripts/launch-dev-app.sh`), assert island shows session start → running → completed cards, and that a blocked `tool_call` surfaces. Uninstall removes the file and omp continues unaffected (fail-open check).
- Harness: existing `scripts/harness.sh smoke` should stay green; no changes expected.

## Open risks / decisions

- **omp updates its extension API between versions** (18.x already deprecates HookAPI in favor of ExtensionAPI). The shipped extension must be written against `ExtensionAPI` but avoid exotic API surface; smoke test pins one omp version in CI-less repo — document tested version in the PR.
- **Session identity across `--continue`/`--resume`**: `session_switch {reason:"resume", previousSessionFile}` gives continuity signals; treat resume as the same sessionKey when `session_file` matches, else new session. Edge: sessions started before extension install will surface mid-flight (first event is `before_agent_start`) — handler must create session lazily from any event (same pattern as Claude path's `ensureClaudeSessionExists`).
- **Color/UX copy**: brandColorHex and any island copy need design review before merge.
- **Upstream contribution**: an upstream-blessed `open-island` extension could live in omp's plugin marketplace later; repo scope here is the managed installer + app-side handling only, per the "do not broaden product boundaries" rule.

## References

- OMP package: `@oh-my-pi/pi-coding-agent` — `src/extensibility/` (hooks/types.ts, extensions/types.ts, shared-events.ts), `src/discovery/` (builtin.ts, omp-plugins.ts, omp-extension-roots.ts), `src/modes/rpc/rpc-types.ts`
- OMP docs (upstream): `docs/hooks.md`, `docs/skills/authoring-hooks.md`, `docs/skills/authoring-extensions.md`, `docs/extensions.md`
- In-repo template PR: Kimi CLI support `375d0c4` (+ fixes `54b5127`, `f8a7951`, `12edcc4`)
- Bridge: `Sources/OpenIslandCore/BridgeTransport.swift` (`BridgeCodec`, `BridgeSocketLocation`), `BridgeServer.swift` (`handleClaudeHook`), `ClaudeHooks.swift` (`resolvedAgentTool`)
