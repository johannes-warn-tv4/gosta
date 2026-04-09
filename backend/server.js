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
      "Take a screenshot of the built-in browser and save it as a PNG file. Optionally measure elements by passing CSS selectors — returns their dimensions and styles alongside the screenshot path. Always pass selectors when verifying visual changes.",
      {
        path: z.string().describe("File path to save the screenshot PNG to (e.g. /tmp/screenshot.png)"),
        measure: z.array(z.string()).optional().describe("CSS selectors to measure (returns width, height, position, key styles)"),
      },
      async ({ path, measure }) => {
        try {
          const screenshotPath = await browserRequest("browser_screenshot", { path });
          let info = `Screenshot saved to ${screenshotPath}`;

          if (measure?.length) {
            const js = `JSON.stringify(${JSON.stringify(measure)}.map(function(sel) {
              return Object.assign({ selector: sel }, __gosta.measure(sel));
            }))`;
            try {
              const raw = await browserRequest("browser_eval", { code: js });
              const measurements = JSON.parse(raw);
              info += "\n\nMeasurements:";
              for (const m of measurements) {
                if (m.error) {
                  info += `\n  ${m.selector}: ${m.error}`;
                } else {
                  info += `\n  ${m.selector}: ${m.width}x${m.height} at (${m.x},${m.y}) fontSize=${m.fontSize} padding=${m.padding} margin=${m.margin} display=${m.display}`;
                }
              }
            } catch {
              info += "\n\n(measurement failed — helpers may not be loaded yet)";
            }
          }

          return {
            content: [{ type: "text", text: info }],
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
      "set_css",
      "Set the session CSS that is persistently applied to every page in the browser. This CSS survives page navigations. Pass the complete CSS — it replaces any previous session CSS. To clear, pass an empty string.",
      { css: z.string().describe("The full CSS to apply to the page") },
      async ({ css }) => {
        try {
          await browserRequest("browser_set_css", { css });
          return {
            content: [{ type: "text", text: css ? "Session CSS updated" : "Session CSS cleared" }],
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
      "add_script",
      "Save a named JavaScript snippet that persists across page navigations. Use this for DOM mutations you want to keep (layout changes, element modifications, etc.). The script runs immediately and replays on every navigation.",
      {
        name: z.string().describe("Short descriptive name for the script (e.g. 'Grid layout', 'Hide sidebar')"),
        code: z.string().describe("JavaScript code to execute and save"),
      },
      async ({ name, code }) => {
        try {
          await browserRequest("browser_add_script", { name, code });
          return {
            content: [{ type: "text", text: `Script "${name}" saved and executed` }],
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

      // Prepend browser context when the browser window is open
      let fullPrompt = prompt;
      if (browserContext?.open) {
        const page = browserContext.title || browserContext.url || "unknown page";
        let hint = `[Browser is showing "${page}".`;

        if (browserContext.previousURL) {
          hint += ` Navigated here from ${browserContext.previousURL}.`;
        }

        // Auto-screenshot: if a screenshot path is provided, tell Claude about it
        if (browserContext.screenshotPath) {
          hint += ` A screenshot of the current page has been saved to ${browserContext.screenshotPath} — read it first to understand the visual layout.`;
        }

        hint += `]`;

        if (browserContext.selectedElement) {
          const el = browserContext.selectedElement;
          hint +=
            `\n[The user has selected this element:\n` +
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
            "mcp__browser__set_css",
            "mcp__browser__add_script",
          ],
          mcpServers: { browser: browserServer },
          appendSystemPrompt: browserContext?.open
            ? [
                "You are a browser assistant. You have access to a live browser via these tools:",
                "- mcp__browser__eval: evaluate JS in the page (read DOM, modify elements, extract data)",
                "- mcp__browser__screenshot: save a screenshot to a given path, then Read it to see the page",
                "  - pass `measure: ['.selector']` to get element dimensions and styles alongside the screenshot",
                "- mcp__browser__set_css: set persistent session CSS applied to every page (survives navigation)",
                "- mcp__browser__add_script: save a named JS snippet that persists and replays on navigation",
                "",
                "Helper functions available on every page (window.__gosta):",
                "- __gosta.measure('.sel') → { width, height, x, y, fontSize, padding, margin, display, ... }",
                "- __gosta.measureAll('.sel') → array of measurements for all matching elements",
                "- __gosta.tree('.sel', depth) → DOM subtree summary with tag, class, and sizes",
                "",
                "Workflow for making visual changes:",
                "1. If no screenshot was provided, take one first to understand the current visual state",
                "2. Use __gosta.tree() or __gosta.measure() to understand the DOM structure",
                "3. Make your changes — prefer set_css for styling, eval for DOM/structural changes",
                "4. Take a verification screenshot with `measure` selectors for the elements you changed",
                "   - Do NOT trust screenshots alone for sizes — always check the measurements",
                "5. If measurements don't match expectations, iterate",
                "",
                "Keep your JS concise. Use the __gosta helpers instead of writing measurement boilerplate.",
              ].join("\n")
            : undefined,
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
