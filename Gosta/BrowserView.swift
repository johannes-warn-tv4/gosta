import SwiftUI
import WebKit
import AppKit

// MARK: - Browser Window Controller

final class BrowserWindowController: ObservableObject {
    private var window: NSWindow?
    private var workingDir: String
    private var onPrompt: (String) -> Void

    @Published var isVisible = false
    let browserState: BrowserState

    init(browserState: BrowserState, workingDir: String, onPrompt: @escaping (String) -> Void) {
        self.browserState = browserState
        self.workingDir = workingDir
        self.onPrompt = onPrompt
    }

    func toggle() {
        if let window, window.isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        if window == nil {
            createWindow()
        }
        window?.makeKeyAndOrderFront(nil)
        isVisible = true
    }

    func hide() {
        window?.orderOut(nil)
        isVisible = false
    }

    func updateWorkingDir(_ newDir: String) {
        self.workingDir = newDir
    }

    private func createWindow() {
        let content = BrowserView(state: browserState)

        let hostingView = NSHostingView(rootView: content)
        hostingView.frame = NSRect(x: 0, y: 0, width: 900, height: 600)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Browser"
        window.contentView = hostingView
        window.isMovableByWindowBackground = false

        if let screen = NSScreen.main {
            let x = screen.visibleFrame.maxX - 920
            let y = screen.visibleFrame.maxY - 620
            window.setFrameOrigin(NSPoint(x: x, y: y))
        }

        self.window = window
    }
}

// MARK: - Inspect Types

struct SelectedElement {
    let selector: String
    let tagName: String
    let textPreview: String
    let outerHTML: String
}

private class InspectMessageHandler: NSObject, WKScriptMessageHandler {
    var onSelect: ((SelectedElement) -> Void)?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? String,
              let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }

        let element = SelectedElement(
            selector: json["selector"] as? String ?? "",
            tagName: json["tagName"] as? String ?? "",
            textPreview: json["textPreview"] as? String ?? "",
            outerHTML: json["outerHTML"] as? String ?? ""
        )
        DispatchQueue.main.async { self.onSelect?(element) }
    }
}

// MARK: - Browser State

final class BrowserState: ObservableObject {
    @Published var urlString: String = ""
    @Published var currentURL: URL?
    @Published var isLoading = false
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var pageTitle: String = ""
    @Published var isInspecting = false
    @Published var selectedElement: SelectedElement?
    @Published var sessionCSS: String = ""
    @Published var sessionScripts: [(name: String, code: String)] = []

    let webView: WKWebView
    private let inspectHandler = InspectMessageHandler()
    private var urlObservation: NSKeyValueObservation?

    init() {
        let config = WKWebViewConfiguration()
        config.preferences.isElementFullscreenEnabled = true
        config.userContentController.add(inspectHandler, name: "gostaInspect")
        config.userContentController.addUserScript(WKUserScript(
            source: Self.helperJS,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_5) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Safari/605.1.15"
        webView = wv

        inspectHandler.onSelect = { [weak self] element in
            self?.selectedElement = element
            self?.isInspecting = false
        }

        // KVO on url catches pushState/replaceState changes (SPAs)
        urlObservation = wv.observe(\.url, options: .new) { [weak self] webView, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.currentURL = webView.url
                self.urlString = webView.url?.absoluteString ?? ""
                self.pageTitle = webView.title ?? self.pageTitle
            }
        }
    }

    func navigate(to urlString: String) {
        var str = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if str.isEmpty { return }

        // Local file
        if str.hasPrefix("/") || str.hasPrefix("file://") {
            let path = str.hasPrefix("file://") ? String(str.dropFirst(7)) : str
            let url = URL(fileURLWithPath: path)
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
            return
        }

        if !str.contains("://") {
            str = "https://" + str
        }
        guard let url = URL(string: str) else { return }
        webView.load(URLRequest(url: url))
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }

    func reload() {
        // If showing a local file, re-read from disk
        if let url = currentURL, url.isFileURL {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            webView.reload()
        }
    }

    // MARK: - Session CSS

    func setSessionCSS(_ css: String) {
        sessionCSS = css
        injectSessionCSS()
    }

    func clearSessionCSS() {
        sessionCSS = ""
        injectSessionCSS()
    }

    /// Inject current sessionCSS into the live page via a <style> tag.
    func injectSessionCSS() {
        let escaped = sessionCSS
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "`", with: "\\`")
            .replacingOccurrences(of: "$", with: "\\$")
        let js = """
        (function() {
          var el = document.getElementById('__gosta_session_css');
          if (!el) { el = document.createElement('style'); el.id = '__gosta_session_css'; document.documentElement.appendChild(el); }
          el.textContent = `\(escaped)`;
        })();
        """
        webView.evaluateJavaScript(js) { _, _ in }
    }

    // MARK: - Session scripts

    func addScript(name: String, code: String) {
        sessionScripts.append((name: name, code: code))
        webView.evaluateJavaScript(code) { _, _ in }
    }

    func clearScripts() {
        sessionScripts.removeAll()
    }

    func replayScripts() {
        for script in sessionScripts {
            webView.evaluateJavaScript(script.code) { _, _ in }
        }
    }

    // MARK: - Save / Load .gosta-website

    struct WebsiteProject: Codable {
        var url: String
        var css: String
        var scripts: [Script]

        struct Script: Codable {
            var name: String
            var code: String
        }
    }

    func saveProject(to path: String) throws {
        let project = WebsiteProject(
            url: currentURL?.absoluteString ?? urlString,
            css: sessionCSS,
            scripts: sessionScripts.map { .init(name: $0.name, code: $0.code) }
        )
        let data = try JSONEncoder().encode(project)
        try data.write(to: URL(fileURLWithPath: path))
    }

    func loadProject(from path: String) throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let project = try JSONDecoder().decode(WebsiteProject.self, from: data)
        sessionCSS = project.css
        sessionScripts = project.scripts.map { (name: $0.name, code: $0.code) }
        navigate(to: project.url)
        // CSS and scripts will be applied after navigation finishes
    }

    // MARK: - Helper JS (injected via WKUserScript on every page load)

    private static let helperJS = """
    (function() {
      if (window.__gosta) return;

      function getStyles(el) {
        var cs = getComputedStyle(el);
        return {
          fontSize: cs.fontSize,
          fontWeight: cs.fontWeight,
          color: cs.color,
          backgroundColor: cs.backgroundColor,
          padding: cs.padding,
          margin: cs.margin,
          display: cs.display,
          position: cs.position
        };
      }

      function measureOne(el) {
        var r = el.getBoundingClientRect();
        return Object.assign({
          tag: el.tagName.toLowerCase(),
          id: el.id || undefined,
          className: (el.className && typeof el.className === 'string') ? el.className.trim().split(/\\s+/).slice(0, 3).join(' ') : undefined,
          width: Math.round(r.width),
          height: Math.round(r.height),
          x: Math.round(r.x),
          y: Math.round(r.y)
        }, getStyles(el));
      }

      window.__gosta = {
        measure: function(sel) {
          var el = document.querySelector(sel);
          if (!el) return { error: 'not found: ' + sel };
          return measureOne(el);
        },

        measureAll: function(sel) {
          var els = document.querySelectorAll(sel);
          return Array.from(els).map(function(el) { return measureOne(el); });
        },

        tree: function(sel, depth) {
          depth = depth || 2;
          var root = sel ? document.querySelector(sel) : document.body;
          if (!root) return { error: 'not found: ' + sel };
          function walk(el, d) {
            var r = el.getBoundingClientRect();
            var node = {
              tag: el.tagName.toLowerCase(),
              id: el.id || undefined,
              className: (el.className && typeof el.className === 'string') ? el.className.trim().split(/\\s+/).slice(0, 2).join(' ') : undefined,
              size: Math.round(r.width) + 'x' + Math.round(r.height)
            };
            if (d > 0 && el.children.length) {
              node.children = Array.from(el.children).slice(0, 20).map(function(c) { return walk(c, d - 1); });
            }
            return node;
          }
          return walk(root, depth);
        }
      };
    })();
    """

    /// Evaluate JavaScript in the live page and return the result (or error) via callback.
    func evaluateJS(_ code: String, completion: @escaping (_ result: String?, _ error: String?) -> Void) {
        webView.evaluateJavaScript(code) { result, error in
            if let error {
                completion(nil, error.localizedDescription)
            } else if let result {
                completion(String(describing: result), nil)
            } else {
                completion("undefined", nil)
            }
        }
    }

    /// Take a screenshot of the web view and write it to the given path. Returns the path on success.
    func takeScreenshot(to path: String, completion: @escaping (_ path: String?, _ error: String?) -> Void) {
        let config = WKSnapshotConfiguration()
        webView.takeSnapshot(with: config) { image, error in
            if let error {
                completion(nil, error.localizedDescription)
                return
            }
            guard let image,
                  let tiff = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiff),
                  let png = bitmap.representation(using: .png, properties: [:]) else {
                completion(nil, "Failed to capture screenshot")
                return
            }
            do {
                try png.write(to: URL(fileURLWithPath: path))
                completion(path, nil)
            } catch {
                completion(nil, error.localizedDescription)
            }
        }
    }

    // MARK: - Inspect mode

    func toggleInspect() {
        if isInspecting {
            webView.evaluateJavaScript("if(window.__gostaInspectCleanup) window.__gostaInspectCleanup()") { _, _ in }
            isInspecting = false
        } else {
            selectedElement = nil
            isInspecting = true
            webView.evaluateJavaScript(Self.inspectJS) { _, _ in }
        }
    }

    private static let inspectJS = """
    (function() {
      if (window.__gostaInspectCleanup) window.__gostaInspectCleanup();

      var overlay = document.createElement('div');
      overlay.style.cssText = 'position:fixed;pointer-events:none;z-index:2147483647;background:rgba(59,130,246,0.12);border:2px solid rgba(59,130,246,0.7);border-radius:2px;transition:all 0.05s ease;display:none;';
      document.documentElement.appendChild(overlay);

      var label = document.createElement('div');
      label.style.cssText = 'position:fixed;z-index:2147483647;pointer-events:none;background:#1e293b;color:#e2e8f0;font:11px/1.4 -apple-system,sans-serif;padding:2px 6px;border-radius:3px;white-space:nowrap;display:none;';
      document.documentElement.appendChild(label);

      var current = null;

      function getSelector(el) {
        if (el.id) return '#' + CSS.escape(el.id);
        var parts = [];
        while (el && el !== document.documentElement) {
          var seg = el.tagName.toLowerCase();
          if (el.id) { parts.unshift('#' + CSS.escape(el.id)); break; }
          var cls = Array.from(el.classList || []).slice(0, 2).map(function(c) { return '.' + CSS.escape(c); }).join('');
          if (cls) seg += cls;
          parts.unshift(seg);
          el = el.parentElement;
        }
        return parts.join(' > ');
      }

      function onMove(e) {
        var el = document.elementFromPoint(e.clientX, e.clientY);
        if (!el || el === overlay || el === label) return;
        current = el;
        var rect = el.getBoundingClientRect();
        overlay.style.left = rect.left + 'px';
        overlay.style.top = rect.top + 'px';
        overlay.style.width = rect.width + 'px';
        overlay.style.height = rect.height + 'px';
        overlay.style.display = 'block';
        var tag = el.tagName.toLowerCase();
        var id = el.id ? '#' + el.id : '';
        var cls = el.className && typeof el.className === 'string' ? '.' + el.className.trim().split(/\\s+/).slice(0, 2).join('.') : '';
        label.textContent = tag + id + cls;
        var lx = rect.left;
        var ly = rect.top - 22;
        if (ly < 0) ly = rect.bottom + 4;
        label.style.left = lx + 'px';
        label.style.top = ly + 'px';
        label.style.display = 'block';
      }

      function onClick(e) {
        e.preventDefault();
        e.stopPropagation();
        e.stopImmediatePropagation();
        var el = current || document.elementFromPoint(e.clientX, e.clientY);
        if (!el || el === overlay || el === label) return;
        var info = {
          selector: getSelector(el),
          tagName: el.tagName.toLowerCase(),
          textPreview: (el.textContent || '').trim().substring(0, 200),
          outerHTML: el.outerHTML.substring(0, 1000)
        };
        window.webkit.messageHandlers.gostaInspect.postMessage(JSON.stringify(info));
        cleanup();
      }

      function onKey(e) {
        if (e.key === 'Escape') { cleanup(); }
      }

      function cleanup() {
        document.removeEventListener('mousemove', onMove, true);
        document.removeEventListener('click', onClick, true);
        document.removeEventListener('keydown', onKey, true);
        if (overlay.parentNode) overlay.remove();
        if (label.parentNode) label.remove();
        delete window.__gostaInspectCleanup;
      }

      window.__gostaInspectCleanup = cleanup;
      document.addEventListener('mousemove', onMove, true);
      document.addEventListener('click', onClick, true);
      document.addEventListener('keydown', onKey, true);
    })();
    """
}

// MARK: - WebView Wrapper

struct WebViewWrapper: NSViewRepresentable {
    let webView: WKWebView
    @ObservedObject var state: BrowserState

    func makeNSView(context: Context) -> WKWebView {
        webView.navigationDelegate = context.coordinator
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(state: state)
    }

    class Coordinator: NSObject, WKNavigationDelegate {
        let state: BrowserState

        init(state: BrowserState) {
            self.state = state
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.state.isLoading = true
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.state.isLoading = false
                self.state.currentURL = webView.url
                self.state.urlString = webView.url?.absoluteString ?? ""
                self.state.canGoBack = webView.canGoBack
                self.state.canGoForward = webView.canGoForward
                self.state.pageTitle = webView.title ?? ""
                // Re-inject session CSS and scripts on navigation
                if !self.state.sessionCSS.isEmpty {
                    self.state.injectSessionCSS()
                }
                if !self.state.sessionScripts.isEmpty {
                    self.state.replayScripts()
                }
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            DispatchQueue.main.async {
                self.state.isLoading = false
                self.state.canGoBack = webView.canGoBack
                self.state.canGoForward = webView.canGoForward
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            DispatchQueue.main.async {
                self.state.isLoading = false
            }
        }
    }
}

// MARK: - Browser View

struct BrowserView: View {
    @ObservedObject var state: BrowserState
    @State private var showingCSS = false
    @State private var cssText = ""

    var body: some View {
        VStack(spacing: 0) {
            // Navigation bar
            HStack(spacing: 6) {
                Button(action: { state.goBack() }) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .medium))
                }
                .disabled(!state.canGoBack)
                .buttonStyle(.plain)
                .foregroundStyle(state.canGoBack ? .primary : .tertiary)

                Button(action: { state.goForward() }) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .medium))
                }
                .disabled(!state.canGoForward)
                .buttonStyle(.plain)
                .foregroundStyle(state.canGoForward ? .primary : .tertiary)

                Button(action: { state.reload() }) {
                    Image(systemName: state.isLoading ? "xmark" : "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)

                TextField("Enter URL or file path...", text: $state.urlString)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13, design: .monospaced))
                    .onSubmit {
                        state.navigate(to: state.urlString)
                    }

                Button(action: { state.toggleInspect() }) {
                    Image(systemName: "cursorarrow.click.2")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(state.isInspecting ? .blue : .secondary)
                .help("Inspect element")

                Button(action: { showingCSS.toggle() }) {
                    Image(systemName: "paintbrush")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(state.sessionCSS.isEmpty ? Color.secondary : Color.orange)
                .help("Edit session CSS")

                Divider()
                    .frame(height: 14)

                Button(action: saveProject) {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(state.sessionCSS.isEmpty && state.sessionScripts.isEmpty)
                .help("Save .gosta-website project")

                Button(action: openProject) {
                    Image(systemName: "folder")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Open .gosta-website project")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(.windowBackgroundColor))

            Divider()

            if showingCSS {
                // CSS editor panel
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Session CSS")
                            .font(.caption)
                            .fontWeight(.semibold)
                        Spacer()
                        Button("Apply") {
                            state.setSessionCSS(cssText)
                        }
                        .font(.caption)
                        .buttonStyle(.plain)
                        .foregroundStyle(.blue)
                        Button("Clear") {
                            cssText = ""
                            state.clearSessionCSS()
                        }
                        .font(.caption)
                        .buttonStyle(.plain)
                        .foregroundStyle(.red)
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 6)

                    TextEditor(text: $cssText)
                        .font(.system(.caption, design: .monospaced))
                        .frame(height: 120)
                        .padding(.horizontal, 6)
                        .scrollContentBackground(.hidden)
                        .background(Color(.textBackgroundColor))
                }
                .background(Color(.controlBackgroundColor))
                .onAppear { cssText = state.sessionCSS }
                .onChange(of: state.sessionCSS) { _, newCSS in
                    if cssText != newCSS { cssText = newCSS }
                }

                Divider()
            }

            // Web content
            WebViewWrapper(webView: state.webView, state: state)
        }
    }

    private func saveProject() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: "gosta-website")!]
        panel.nameFieldStringValue = (state.pageTitle.isEmpty ? "project" : state.pageTitle) + ".gosta-website"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try state.saveProject(to: url.path)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func openProject() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "gosta-website")!]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try state.loadProject(from: url.path)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
