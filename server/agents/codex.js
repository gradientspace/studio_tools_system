// Codex adapter: `codex exec --json`, resuming with `codex exec resume <id>`.
//
// Codex reads AGENTS.md by itself. The chat instructions are passed as
// developer instructions (-c developer_instructions=...). Codex only applies
// them when a session starts; a resumed session keeps its original ones.
//
// Commands run in Codex's sandbox: CODEX_SANDBOX (default "workspace-write":
// edit the repo and local packs, no network; "danger-full-access" for
// everything). Codex's own config (~/.codex/config.toml) applies otherwise.
//
// MCP tool calls need approval, which a headless run can't get, so the tools
// of the servers in CODEX_APPROVED_MCP (default "Roblox_Studio", the Studio
// MCP; comma-separated, empty for none) are approved up front.

const path = require("node:path");
const { execFileSync } = require("node:child_process");
const { runJsonLines, resolveCommand } = require("./process");

const CHANGE_VERBS = { add: "Create", update: "Edit", delete: "Delete" };

function binPath() {
  return process.env.CODEX_BIN || "codex";
}

// MCP servers (names from Codex's config) whose tools run without approval.
// Nobody can approve a tool call in a headless run, so without this Codex
// refuses them, and the Studio MCP is how the agent edits the place.
// Only servers Codex has configured count: an override for any other name
// makes Codex fail to start ("invalid transport").
function approvedMcpServers() {
  const wanted = (process.env.CODEX_APPROVED_MCP ?? "Roblox_Studio")
    .split(",")
    .map((name) => name.trim())
    .filter((name) => /^[\w-]+$/.test(name));
  if (wanted.length === 0) return [];
  const configured = configuredMcpServers();
  return wanted.filter((name) => configured.includes(name));
}

// The MCP server names in Codex's config (`codex mcp list --json`), looked up
// at most once a minute. Empty if they can't be listed.
let mcpServers = { names: [], time: 0 };

function configuredMcpServers() {
  if (Date.now() - mcpServers.time < 60000) return mcpServers.names;
  let names = [];
  try {
    const { command, args } = resolveCommand(binPath());
    const output = execFileSync(command, [...args, "mcp", "list", "--json"], { timeout: 10000, encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] });
    names = JSON.parse(output).map((server) => server.name).filter((name) => typeof name === "string");
  } catch {
    // approve nothing
  }
  mcpServers = { names, time: Date.now() };
  return names;
}

function run(turn, handlers) {
  const bin = binPath();
  const sandbox = process.env.CODEX_SANDBOX || "workspace-write";

  // Options go before the `resume` subcommand, which doesn't accept --sandbox
  // or --add-dir itself; config overrides (-c) work for both.
  const args = ["exec", "--json", "-c", `sandbox_mode="${sandbox}"`];
  // The value is TOML; a JSON string literal is also a valid TOML string.
  if (turn.instructions) args.push("-c", `developer_instructions=${JSON.stringify(turn.instructions)}`);
  if (turn.extraDirs.length > 0) {
    args.push("-c", `sandbox_workspace_write.writable_roots=${JSON.stringify(turn.extraDirs)}`);
  }
  for (const server of approvedMcpServers()) {
    args.push("-c", `mcp_servers.${server}.default_tools_approval_mode="approve"`);
  }
  if (turn.model) args.push("-m", turn.model);
  if (turn.effort) args.push("-c", `model_reasoning_effort="${turn.effort}"`);
  if (turn.sessionId) args.push("resume", turn.sessionId);
  args.push("-"); // prompt from stdin

  const rel = (file) => {
    if (typeof file !== "string") return "";
    const r = path.relative(turn.cwd, file);
    return r.startsWith("..") ? file : r;
  };

  let failure = null; // from turn.failed
  let lastError = null; // from "error" events (may be transient, e.g. reconnects)
  let summary = "";

  return runJsonLines(
    { bin, args, cwd: turn.cwd, input: turn.message },
    (event) => {
      const item = event.item || {};
      switch (event.type) {
        case "thread.started":
          if (event.thread_id) handlers.session(event.thread_id);
          break;
        case "item.started":
          if (item.type === "command_execution") handlers.activity("Running a command…");
          else if (item.type === "reasoning") handlers.activity("Thinking…");
          break;
        case "item.completed":
          if (item.type === "agent_message" && item.text && item.text.trim()) {
            handlers.reply(item.text.trim());
          } else if (item.type === "file_change") {
            for (const change of item.changes || []) {
              handlers.step(`${CHANGE_VERBS[change.kind] || "Change"} ${rel(change.path)}`);
            }
          } else if (item.type === "web_search") {
            handlers.step(`Search ${item.query || "the web"}`);
          } else if (item.type === "mcp_tool_call") {
            handlers.step(item.tool || "Tool call");
          }
          break;
        case "turn.completed":
          if (event.usage) summary = `${event.usage.input_tokens ?? "?"} in / ${event.usage.output_tokens ?? "?"} out tokens`;
          break;
        case "turn.failed":
          failure = (event.error && event.error.message) || "The agent's turn failed.";
          break;
        case "error":
          lastError = event.message || null;
          break;
      }
    },
    (code, stderr, spawnError) => {
      if (spawnError) return handlers.finish({ unavailable: `Couldn't start ${bin}: ${spawnError.message}` });
      if (code !== 0 && /no rollout found/i.test(stderr)) return handlers.finish({ sessionMissing: true });
      if (failure) return handlers.finish({ error: failure, summary });
      if (code !== 0) {
        return handlers.finish({ error: lastError || stderr.trim() || `${bin} exited with code ${code}`, summary });
      }
      handlers.finish({ summary });
    }
  );
}

module.exports = {
  id: "codex",
  displayName: "Codex",
  shortName: "Codex",
  models: [
    { id: "gpt-6.1-terra", name: "6.1 Terra", short: "6.1 Terra" },
    { id: "gpt-6.2-sol", name: "6.2 Sol", short: "6.2 Sol" },
    { id: "gpt-6.3-astra", name: "6.3 Astra", short: "6.3 Astra" },
  ],
  defaultModel: "gpt-6.3-astra",
  defaultEffort: "medium",
  setupHint: "Install Codex, or set CODEX_BIN in .env if it isn't on the server's PATH.",
  bin: binPath,
  run,
};
