/**
 * dcg-gate.ts — Rip Cage pi-cage DCG guard (rip-cage-bl1; compound-blocker removed rip-cage-4r8)
 *
 * Brings pi cages to DCG parity with Claude Code cages.
 * Fires for EVERY pi tool call (not just "bash"), closing the multi-tool bypass
 * that a name-"bash"-only override would leave open.
 *
 * Single-gate design (compound-blocker removed in rip-cage-4r8 — DCG is chaining-robust):
 *   1. DCG destructive-command guard — delegated to dcg-guard wrapper
 *      (/usr/local/lib/rip-cage/bin/dcg-guard, ADR-025 D3+D4 FIRM).
 *      The envelope always uses tool_name="bash" (a value in dcg's
 *      is_supported_shell_tool allowlist) regardless of the originating
 *      pi tool name — otherwise dcg's tool_name filter returns no-command
 *      and silently FAILS OPEN for MCP/custom exec tools.
 *      Decision is read from dcg stdout JSON hookSpecificOutput.permissionDecision,
 *      NOT the exit code.
 *      DCG rules are unanchored whole-command regexes, so chaining (&&, ;, ||)
 *      does NOT bypass them — verified live 2026-06-03 (rip-cage-4r8).
 *
 * On deny → { block: true, reason } (agent receives readable refusal).
 * On guard internal error (spawn failure, timeout, unexpected exit status, non-JSON output)
 * → one retry, then fail CLOSED (block); each try is time-capped so the agent never wedges
 * (rip-cage-rsh9.12).
 *
 * ADR refs: ADR-024 D2 (on-device-harm symmetry), ADR-019 D4 (goal-FIRM),
 *           ADR-025 D3/D4 (dcg-guard wrapper, FIRM), ADR-001 (fail-loud),
 *           ADR-002 D5 (compound-blocker removal rationale).
 */

import { spawnSync } from "node:child_process";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

// Path to the cage-owned, root-owned (agent-unwritable) DCG guard wrapper.
// Baked into the image; the agent cannot modify or delete it.
const DCG_GUARD = "/usr/local/lib/rip-cage/bin/dcg-guard";

/**
 * Extract a command string from a tool input, if present.
 *
 * Field coverage rationale (F3, rip-cage-bl1 repair):
 *   - "command": pi's built-in bash tool (bash.ts:34 bashSchema) AND all known exec-capable
 *     extension tools (ssh.ts, sandbox.ts) replace/override the built-in bash tool and use the
 *     same BashToolInput schema — field "command" covers all real exec-capable tools in the
 *     current pi install (PI_VERSION pin, ADR-019 D8).
 *   - "powershell" (pi 1.x, off by default) shares bash's schema, so "command" covers it. A
 *     command run through pi's codemode tool arrives here as its own bash call
 *     (tests/test-pi-guard-herdr-live.sh drives it).
 *   - An MCP tool (pi has an MCP client since 0.99) arrives with the server's own field names.
 *
 * Known acceptable gap: an MCP server or custom extension that registers a NEW exec-capable tool (not
 * replacing "bash") with a different field name (e.g. "script", "cmd") would pass through
 * unguarded here. For the tools in pi's allToolNames the gap is bounded by the guard-parity check in
 * examples/dcg/smoke.sh (the DCG-PI-PARITY-5a/5b/5c checks, rip-cage-9yg0), which fires FAIL in rc test when
 * a non-"command" exec field appears in the installed pi dist — catching drift before it
 * reaches a running cage. The live-fire proof (F2) uses the non-bash tool name path
 * to verify the tool_name="bash" pinning guards it.
 *
 * Returns undefined if the input has no "command" field or it is not a non-empty string.
 */
function extractCommand(input: Record<string, unknown>): string | undefined {
	const cmd = input?.command;
	if (typeof cmd === "string" && cmd.length > 0) {
		return cmd;
	}
	return undefined;
}

/**
 * Call dcg-guard with the command.
 * ALWAYS uses tool_name="bash" in the envelope — dcg's is_supported_shell_tool allowlist
 * accepts: "bash" | "launch-process" | "run_shell_command" | "run-shell-command" (case-insensitive).
 * We pin to "bash" (lowercase) so the guard evaluates any exec-capable tool regardless of
 * the originating pi tool's native name.
 *
 * Returns { decision: "deny", reason } | { decision: "allow" } | { decision: "error", message }
 */
function callDcgGuard(command: string): { decision: "deny"; reason: string } | { decision: "allow" } | { decision: "error"; message: string } {
	const envelope = JSON.stringify({
		tool_name: "bash",
		tool_input: { command },
	});

	let result: ReturnType<typeof spawnSync>;
	try {
		result = spawnSync(DCG_GUARD, [], {
			input: envelope,
			encoding: "utf8",
			timeout: 5000,
		});
	} catch (err) {
		return { decision: "error", message: `dcg-guard spawn failed: ${err instanceof Error ? err.message : String(err)}` };
	}

	if (result.error) {
		return { decision: "error", message: `dcg-guard error: ${result.error.message}` };
	}

	// dcg-guard exits 0 (allow / deny JSON) or 2 (block). Anything else — including a
	// signal (status null) — is a guard fault, not a verdict (rip-cage-rsh9.12).
	if (result.status !== 0 && result.status !== 2) {
		return { decision: "error", message: `dcg-guard exited ${result.status ?? `by signal ${result.signal}`}` };
	}

	const stdout = String(result.stdout ?? "");
	if (!stdout.trim()) {
		if (result.status === 2) {
			return { decision: "deny", reason: "Command blocked by DCG destructive-command guard" };
		}
		// Exit 0, no output → dcg found no issue
		return { decision: "allow" };
	}

	let parsed: Record<string, unknown>;
	try {
		parsed = JSON.parse(stdout);
	} catch {
		return { decision: "error", message: "dcg-guard printed non-JSON output" };
	}

	const hookOutput = parsed?.hookSpecificOutput as Record<string, unknown> | undefined;
	const permissionDecision = hookOutput?.permissionDecision;

	if (permissionDecision === "deny" || result.status === 2) {
		const reason = (hookOutput?.permissionDecisionReason as string | undefined)
			?? (parsed?.reason as string | undefined)
			?? "Command blocked by DCG destructive-command guard";
		return { decision: "deny", reason };
	}

	return { decision: "allow" };
}

export default function (pi: ExtensionAPI) {
	pi.on("tool_call", async (event) => {
		const ev = event as { toolName: string; input: Record<string, unknown> };

		// Extract command from input — works for "bash" and any custom/MCP exec tool
		const command = extractCommand(ev.input);
		if (!command) {
			// Not an exec-capable call (no "command" field) → pass through
			return undefined;
		}

		// DCG destructive-command guard
		// CRITICAL: always pass tool_name="bash" to dcg regardless of ev.toolName —
		// otherwise dcg's is_supported_shell_tool filter returns no-command and silently
		// FAILS OPEN for MCP/custom tool names not in dcg's allowlist.
		// DCG uses unanchored whole-command regexes — chaining (&&, ;, ||) does NOT bypass
		// it; a compound-blocker is therefore not needed here (rip-cage-4r8 / ADR-002 D5).
		// Fail closed (rip-cage-rsh9.12): a guard error gets one bounded retry (each try
		// is capped at 5 s, so the gate never hangs), then the call is blocked.
		let dcgResult = callDcgGuard(command);
		if (dcgResult.decision === "error") {
			dcgResult = callDcgGuard(command);
		}
		if (dcgResult.decision === "deny") {
			return { block: true, reason: dcgResult.reason };
		}
		if (dcgResult.decision === "error") {
			console.error(`[rip-cage dcg-gate] dcg-guard internal error (failing closed): ${dcgResult.message}`);
			return { block: true, reason: `DCG guard could not evaluate this command (${dcgResult.message}); blocked rather than run unguarded.` };
		}

		return undefined;
	});
}
