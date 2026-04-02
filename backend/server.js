/**
 * Gösta Backend
 *
 * Bridges the SwiftUI app to Claude Code via the Agent SDK.
 * Communicates with Swift over a local WebSocket (port passed as argv).
 *
 * Protocol (JSON over WebSocket):
 *   → from Swift:  { type: "query", id, prompt, workingDir }
 *                  { type: "abort", id }
 *   ← to Swift:    { type: "message", id, message }  (streamed)
 *                  { type: "done", id }
 *                  { type: "error", id, error }
 */

import { query } from "@anthropic-ai/claude-code";
import { WebSocketServer } from "ws";
import { fileURLToPath } from "url";
import { dirname, join } from "path";

const __filename = fileURLToPath(import.meta.url);
const __dirname = dirname(__filename);

// Use the bundled Node 22 binary (system node may be incompatible with SDK)
const BUNDLED_NODE = join(__dirname, "node-bin", "node");

const PORT = parseInt(process.argv[2] || "9876", 10);

// Exit when parent process dies (stdin pipe closes)
process.stdin.resume();
process.stdin.on("end", () => {
  console.error("[gösta] parent process exited, shutting down");
  process.exit(0);
});
process.stdin.on("error", () => {
  process.exit(0);
});

const wss = new WebSocketServer({ port: PORT });

// Track active queries so we can abort them
const activeControllers = new Map();

wss.on("connection", (ws) => {
  console.error(`[gösta] client connected`);

  // Track session ID per connection so follow-up queries resume the conversation
  let sessionId = null;

  ws.on("message", async (raw) => {
    let msg;
    try {
      msg = JSON.parse(raw.toString());
    } catch {
      ws.send(JSON.stringify({ type: "error", error: "invalid JSON" }));
      return;
    }

    if (msg.type === "abort") {
      const controller = activeControllers.get(msg.id);
      if (controller) {
        controller.abort();
        activeControllers.delete(msg.id);
      }
      return;
    }

    if (msg.type === "query") {
      const { id, prompt, workingDir } = msg;
      const abortController = new AbortController();
      activeControllers.set(id, abortController);

      try {
        const options = {
          cwd: workingDir || process.cwd(),
          allowedTools: ["Read", "Edit", "Write", "Bash", "Glob", "Grep"],
          abortController,
          executable: BUNDLED_NODE,
        };

        // Resume previous session if we have one
        if (sessionId) {
          options.resume = sessionId;
        }

        const messages = query({ prompt, options });

        for await (const message of messages) {
          if (abortController.signal.aborted) break;

          // Capture session_id from the first message so we can resume later
          if (!sessionId && message.session_id) {
            sessionId = message.session_id;
            console.error(`[gösta] session: ${sessionId}`);
          }

          ws.send(JSON.stringify({ type: "message", id, message }));
        }

        ws.send(JSON.stringify({ type: "done", id }));
      } catch (err) {
        ws.send(
          JSON.stringify({
            type: "error",
            id,
            error: err.message || String(err),
          })
        );
      } finally {
        activeControllers.delete(id);
      }
    }
  });

  ws.on("close", () => {
    console.error(`[gösta] client disconnected`);
    // Abort all active queries for this connection
    for (const [id, controller] of activeControllers) {
      controller.abort();
      activeControllers.delete(id);
    }
  });
});

console.error(`[gösta] backend listening on ws://localhost:${PORT}`);
