/**
 * Gösta Backend
 *
 * Bridges the SwiftUI app to Claude Code via the Agent SDK.
 * Communicates with Swift over a local WebSocket (port passed as argv).
 *
 * Protocol (JSON over WebSocket):
 *   → from Swift:  { type: "query", id, prompt, workingDir, browserContext? }
 *                  { type: "abort", id }
 *                  { type: "browser_eval_result", evalId, result?, error? }
 *   ← to Swift:    { type: "message", id, message }  (streamed)
 *                  { type: "done", id }
 *                  { type: "error", id, error }
 *                  { type: "browser_eval", evalId, code }
 */

import { query, tool, createSdkMcpServer } from "@anthropic-ai/claude-code";
import { WebSocketServer } from "ws";
import { fileURLToPath } from "url";
import { dirname, join } from "path";
import { z } from "zod";
import { randomUUID } from "crypto";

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

// ── Browser bridge ──────────────────────────────────────────────────

let currentWs = null;
const pendingRequests = new Map(); // reqId → { resolve, reject, timer }

function browserRequest(type, payload, timeoutMs = 10_000) {
  return new Promise((resolve, reject) => {
    if (!currentWs) {
      return reject(new Error("No browser connection"));
    }
    const reqId = randomUUID();
    const timer = setTimeout(() => {
      pendingRequests.delete(reqId);
      reject(new Error(`${type} timed out after ${timeoutMs / 1000} s`));
    }, timeoutMs);

    pendingRequests.set(reqId, { resolve, reject, timer });
    currentWs.send(JSON.stringify({ type, reqId, ...payload }));
  });
}

function resolveBrowserRequest(msg) {
  const pending = pendingRequests.get(msg.reqId);
  if (!pending) return;
  clearTimeout(pending.timer);
  pendingRequests.delete(msg.reqId);
  if (msg.error) {
    pending.reject(new Error(msg.error));
  } else {
    pending.resolve(msg.result);
  }
}

function rejectAllPendingRequests(reason) {
  for (const [id, pending] of pendingRequests) {
    clearTimeout(pending.timer);
    pending.reject(new Error(reason));
  }
  pendingRequests.clear();
}

// ── MCP server (in-process) ─────────────────────────────────────────

const browserServer = createSdkMcpServer({
  name: "browser",
  version: "1.0.0",
  tools: [
    tool(
      "eval",
      "Evaluate JavaScript in the built-in browser (WKWebView) and return the result. Use this to inspect the page (document.title, querySelector, getComputedStyle, etc.) or manipulate the DOM. The return value of the last expression is sent back as a string.",
      { code: z.string().describe("JavaScript code to evaluate in the browser") },
      async ({ code }) => {
        try {
          const result = await browserRequest("browser_eval", { code });
          return {
            content: [{ type: "text", text: String(result ?? "undefined") }],
          };
        } catch (err) {
          return {
            content: [{ type: "text", text: `Error: ${err.message}` }],
            isError: true,
          };
        }
      }
    ),
    tool(
      "screenshot",
      "Take a screenshot of the built-in browser and save it as a PNG file. Returns the file path. Use the Read tool to view the image.",
      { path: z.string().describe("File path to save the screenshot PNG to (e.g. /tmp/screenshot.png)") },
      async ({ path }) => {
        try {
          const result = await browserRequest("browser_screenshot", { path });
          return {
            content: [{ type: "text", text: `Screenshot saved to ${result}` }],
          };
        } catch (err) {
          return {
            content: [{ type: "text", text: `Error: ${err.message}` }],
            isError: true,
          };
        }
      }
    ),
  ],
});

// ── WebSocket server ────────────────────────────────────────────────

const wss = new WebSocketServer({ port: PORT });

// Track active queries so we can abort them
const activeControllers = new Map();

wss.on("connection", (ws) => {
  console.error(`[gösta] client connected`);
  currentWs = ws;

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

    if (msg.type === "browser_result") {
      resolveBrowserRequest(msg);
      return;
    }

    if (msg.type === "reset") {
      sessionId = null;
      console.error("[gösta] session reset");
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
      const { id, prompt, workingDir, browserContext } = msg;
      const abortController = new AbortController();
      activeControllers.set(id, abortController);

      // Prepend browser hint when the browser window is open
      let fullPrompt = prompt;
      if (browserContext?.open) {
        const page = browserContext.title || browserContext.url || "unknown page";
        let hint =
          `[The user has a web browser open showing "${page}". ` +
          `Use the mcp__browser__eval tool to evaluate JavaScript in the page — ` +
          `you can read DOM state, modify elements, extract data, etc. ` +
          `The return value of the JS expression is sent back to you.]`;

        if (browserContext.previousURL) {
          hint +=
            `\n[The user navigated here from ${browserContext.previousURL}.]`;
        }

        if (browserContext.selectedElement) {
          const el = browserContext.selectedElement;
          hint +=
            `\n\n[The user has selected this element on the page:\n` +
            `Selector: ${el.selector}\n` +
            `HTML: ${el.outerHTML}]`;
        }

        fullPrompt = hint + "\n\n" + prompt;
      }

      try {
        const options = {
          cwd: workingDir || process.cwd(),
          allowedTools: [
            "Read",
            "Edit",
            "Write",
            "Bash",
            "Glob",
            "Grep",
            "mcp__browser__eval",
            "mcp__browser__screenshot",
          ],
          mcpServers: { browser: browserServer },
          abortController,
          executable: BUNDLED_NODE,
        };

        // Resume previous session if we have one
        if (sessionId) {
          options.resume = sessionId;
        }

        const messages = query({ prompt: fullPrompt, options });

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
    currentWs = null;
    rejectAllPendingRequests("WebSocket disconnected");
    // Abort all active queries for this connection
    for (const [id, controller] of activeControllers) {
      controller.abort();
      activeControllers.delete(id);
    }
  });
});

console.error(`[gösta] backend listening on ws://localhost:${PORT}`);
