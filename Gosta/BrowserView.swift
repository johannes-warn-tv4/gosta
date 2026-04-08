import SwiftUI
import WebKit
import AppKit

// MARK: - Browser Window Controller

final class BrowserWindowController: ObservableObject {
    private var window: NSWindow?
    private var workingDir: String
    private var onPrompt: (String) -> Void

    @Published var isVisible = false
    let browserState = BrowserState()

    init(workingDir: String, onPrompt: @escaping (String) -> Void) {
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

// MARK: - Browser State

final class BrowserState: ObservableObject {
    @Published var urlString: String = ""
    @Published var currentURL: URL?
    @Published var isLoading = false
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var pageTitle: String = ""

    let webView: WKWebView = {
        let config = WKWebViewConfiguration()
        config.preferences.isElementFullscreenEnabled = true
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_5) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Safari/605.1.15"
        return wv
    }()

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
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(.windowBackgroundColor))

            Divider()

            // Web content
            WebViewWrapper(webView: state.webView, state: state)
        }
    }
}
