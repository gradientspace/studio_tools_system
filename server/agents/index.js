// Coding agents that can power the Studio "Tools Agent" chat. The agent, its
// model and its thinking level are picked in Studio (the palette's status
// bar; see "Agent settings" in chat.js). STUDIO_AGENT in .env is the agent
// used until one is picked (default "claude").
//
// An adapter is { id, displayName, shortName, models, defaultModel,
// defaultEffort, setupHint, bin(), run(turn, handlers) -> { stop() } }.
// models is the list offered in Studio, [{ id, name, short }]: id is passed
// to the CLI, name is shown in the picker and short in the status bar.
// bin() is the CLI to run; `<bin> --version` must succeed when the agent is
// usable (checked at startup and when it's picked). setupHint tells the
// server's user how to fix a missing CLI. In run(turn, handlers),
//
//   turn = {
//     message,       // the user's text
//     sessionId,     // the agent's session id to resume, or null for a new session
//     cwd,           // the repo root
//     extraDirs,     // local pack folders outside the repo that must be editable
//     instructions,  // the chat's system prompt (server/agent-instructions.md)
//     model,         // the picked model's id (one of the adapter's models)
//     effort,        // the picked thinking level: "low", "medium" or "high"
//   }
//
// and the adapter reports progress through `handlers`:
//
//   session(id)        the agent's session id (stored and passed back to resume)
//   reply(text)        a text reply for the user
//   step(text)         a visible step for the history, e.g. "Edit path/to/file"
//   activity(text)     transient "what it's doing now" status, not recorded
//   refused(list)      actions refused because nobody could approve them
//   finish(result)     exactly once: { error?, unavailable?, sessionMissing?, summary? }
//                      unavailable = the CLI couldn't be started (detail text)
//                      sessionMissing = the session to resume no longer exists
//                      (the conversation then retries once with a new session)

const AGENTS = {
  claude: require("./claude"),
  codex: require("./codex"),
};

function getAgent(id) {
  const agent = AGENTS[(id || "claude").toLowerCase()];
  if (!agent) throw new Error(`Unknown STUDIO_AGENT "${id}"; expected one of: ${Object.keys(AGENTS).join(", ")}`);
  return agent;
}

module.exports = { AGENTS, getAgent };
