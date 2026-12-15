// Shared helper for agent adapters: runs a CLI that prints JSON Lines on
// stdout, feeding it the prompt on stdin.

const fs = require("node:fs");
const path = require("node:path");
const { spawn } = require("node:child_process");

// What to actually run for a CLI name: { command, args } (args go before the
// caller's). Only differs on Windows, where a CLI installed with npm is a
// .cmd shim, which can't be spawned without a shell (and a shell would mangle
// arguments like the system prompt). The shim just runs a script with node,
// so that's done directly instead.
function resolveCommand(bin) {
  const asIs = { command: bin, args: [] };
  if (process.platform !== "win32") return asIs;

  let file = bin;
  if (!/[\\/]/.test(bin) && !path.extname(bin)) {
    // A bare name: find what it means on the PATH, programs before shims.
    const dirs = (process.env.PATH || "").split(path.delimiter).filter(Boolean);
    const find = (ext) => dirs.map((dir) => path.join(dir, bin + ext)).find((candidate) => fs.existsSync(candidate));
    file = find(".exe") || find(".cmd");
    if (!file) return asIs;
  }
  if (path.extname(file).toLowerCase() !== ".cmd") return { command: file, args: [] };

  let script;
  try {
    script = /"%dp0%\\([^"]+\.js)"/.exec(fs.readFileSync(file, "utf8"));
  } catch {
    return asIs;
  }
  if (!script) return asIs; // not an npm shim
  const dir = path.dirname(file);
  const node = path.join(dir, "node.exe");
  return { command: fs.existsSync(node) ? node : process.execPath, args: [path.join(dir, script[1])] };
}

// onEvent(object) per JSON line; onExit(code, stderr, spawnError) once.
// Returns { stop }.
function runJsonLines({ bin, args, cwd, input }, onEvent, onExit) {
  const resolved = resolveCommand(bin);
  const child = spawn(resolved.command, [...resolved.args, ...args], { cwd, stdio: ["pipe", "pipe", "pipe"] });
  let buffer = "";
  let stderr = "";
  let exited = false;
  const exit = (code, error) => {
    if (exited) return;
    exited = true;
    onExit(code, stderr, error);
  };

  child.stdout.on("data", (chunk) => {
    buffer += chunk.toString("utf8");
    let newline;
    while ((newline = buffer.indexOf("\n")) !== -1) {
      const line = buffer.slice(0, newline).trim();
      buffer = buffer.slice(newline + 1);
      if (!line) continue;
      let event;
      try {
        event = JSON.parse(line);
      } catch {
        continue; // ignore non-JSON lines
      }
      onEvent(event);
    }
  });
  child.stderr.on("data", (chunk) => {
    stderr += chunk.toString("utf8");
  });
  child.on("error", (err) => exit(null, err));
  child.on("close", (code) => exit(code, null));
  child.stdin.on("error", () => {}); // process may exit before reading stdin
  child.stdin.end(input);

  return {
    stop() {
      child.kill("SIGTERM");
    },
  };
}

module.exports = { runJsonLines, resolveCommand };
