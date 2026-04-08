import SwiftUI
import AppKit

// MARK: - Window Controller

final class FigmaWindowController: ObservableObject {
    private var window: NSWindow?
    private var onPrompt: (String) -> Void

    @Published var isVisible = false

    init(onPrompt: @escaping (String) -> Void) {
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

    private func createWindow() {
        let content = FigmaWindowView(onPrompt: onPrompt)
        let hostingView = NSHostingView(rootView: content)
        hostingView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Figma"
        window.contentView = hostingView
        window.isMovableByWindowBackground = false

        if let screen = NSScreen.main {
            let x = screen.visibleFrame.maxX - 820
            let y = screen.visibleFrame.maxY - 420
            window.setFrameOrigin(NSPoint(x: x, y: y))
        }

        self.window = window
    }
}

// MARK: - (URL parsing removed — using local .fig files)

// MARK: - Figma Node Tree

class FigmaNode: Identifiable, ObservableObject {
    let id: String
    let name: String
    let type: String
    let x: Double?
    let y: Double?
    let width: Double?
    let height: Double?
    let fills: [FigmaFill]
    let strokes: [FigmaFill]
    let strokeWeight: Double?
    let strokeAlign: String? // "INSIDE", "OUTSIDE", "CENTER"
    let cornerRadius: Double?
    let rectangleCornerRadii: [Double]? // [topLeft, topRight, bottomRight, bottomLeft]
    let opacity: Double
    let clipsContent: Bool
    let visible: Bool
    let children: [FigmaNode]
    // Text properties
    let characters: String?
    let fontSize: Double?
    let fontFamily: String?
    let fontWeight: Int?
    let textAlignHorizontal: String? // "LEFT", "CENTER", "RIGHT"
    let letterSpacing: Double?
    let lineHeightPx: Double?

    init(id: String, name: String, type: String,
         x: Double?, y: Double?, width: Double?, height: Double?,
         fills: [FigmaFill] = [], strokes: [FigmaFill] = [],
         strokeWeight: Double? = nil, strokeAlign: String? = nil,
         cornerRadius: Double? = nil, rectangleCornerRadii: [Double]? = nil,
         opacity: Double = 1, clipsContent: Bool = false, visible: Bool = true,
         children: [FigmaNode] = [],
         characters: String? = nil, fontSize: Double? = nil,
         fontFamily: String? = nil, fontWeight: Int? = nil,
         textAlignHorizontal: String? = nil,
         letterSpacing: Double? = nil, lineHeightPx: Double? = nil) {
        self.id = id
        self.name = name
        self.type = type
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.fills = fills
        self.strokes = strokes
        self.strokeWeight = strokeWeight
        self.strokeAlign = strokeAlign
        self.cornerRadius = cornerRadius
        self.rectangleCornerRadii = rectangleCornerRadii
        self.opacity = opacity
        self.clipsContent = clipsContent
        self.visible = visible
        self.children = children
        self.characters = characters
        self.fontSize = fontSize
        self.fontFamily = fontFamily
        self.fontWeight = fontWeight
        self.textAlignHorizontal = textAlignHorizontal
        self.letterSpacing = letterSpacing
        self.lineHeightPx = lineHeightPx
    }

    var sizeLabel: String? {
        guard let w = width, let h = height else { return nil }
        return "\(Int(w))×\(Int(h))"
    }

    var iconName: String {
        switch type {
        case "FRAME", "GROUP", "SECTION": return "rectangle.3.group"
        case "COMPONENT", "COMPONENT_SET": return "puzzlepiece"
        case "INSTANCE": return "diamond"
        case "TEXT": return "textformat"
        case "VECTOR", "LINE", "ELLIPSE", "REGULAR_POLYGON", "STAR", "BOOLEAN_OPERATION":
            return "pencil.and.outline"
        case "RECTANGLE": return "rectangle"
        case "IMAGE": return "photo"
        default: return "square"
        }
    }

    // Node trees are now built by FigmaFileParser.toFigmaNodeTree()
}

struct FigmaFill {
    let type: String // "SOLID", "GRADIENT_LINEAR", "IMAGE", etc.
    let color: (r: Double, g: Double, b: Double, a: Double)?
    let opacity: Double

    var hexColor: String? {
        guard let c = color else { return nil }
        let r = Int(c.r * 255)
        let g = Int(c.g * 255)
        let b = Int(c.b * 255)
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    var nsColor: NSColor? {
        guard let c = color else { return nil }
        return NSColor(red: c.r, green: c.g, blue: c.b, alpha: c.a * opacity)
    }

    // Fill objects are now built by FigmaFileParser.toFigmaNodeTree()
}

// MARK: - View Model

@MainActor
class FigmaViewModel: ObservableObject {
    @Published var rootNode: FigmaNode?
    @Published var selectedNodeId: String?
    @Published var isLoading = false
    @Published var error: String?
    @Published var fileName: String?

    var selectedNode: FigmaNode? {
        guard let id = selectedNodeId, let root = rootNode else { return nil }
        return findNode(id: id, in: root)
    }

    private func findNode(id: String, in node: FigmaNode) -> FigmaNode? {
        if node.id == id { return node }
        for child in node.children {
            if let found = findNode(id: id, in: child) { return found }
        }
        return nil
    }

    func selectNode(_ node: FigmaNode) {
        selectedNodeId = node.id
    }

    func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "fig")!]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true // to allow opening .fig directories
        panel.message = "Select a .fig file"
        panel.prompt = "Open"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        loadFile(at: url)
    }

    func loadFile(at url: URL) {
        isLoading = true
        error = nil
        rootNode = nil
        selectedNodeId = nil
        fileName = url.lastPathComponent

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let data: Data
                // .fig "files" from Figma are sometimes directories; the actual data is canvas.fig inside
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                    let canvasURL = url.appendingPathComponent("canvas.fig")
                    data = try Data(contentsOf: canvasURL)
                } else {
                    data = try Data(contentsOf: url)
                }

                let file = try FigmaFileParser.parse(data: data)
                let tree = file.toFigmaNodeTree()

                DispatchQueue.main.async {
                    self?.rootNode = tree
                    self?.selectedNodeId = tree?.id
                    self?.isLoading = false
                }
            } catch {
                DispatchQueue.main.async {
                    self?.error = "Failed to parse .fig file: \(error)"
                    self?.isLoading = false
                }
            }
        }
    }
}

// MARK: - View

struct FigmaWindowView: View {
    var onPrompt: (String) -> Void
    @StateObject private var viewModel = FigmaViewModel()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            if viewModel.isLoading {
                Spacer()
                ProgressView("Fetching from Figma...")
                Spacer()
            } else if let error = viewModel.error {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                    Text(error)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            } else if viewModel.rootNode != nil {
                HSplitView {
                    layerSidebar
                        .frame(minWidth: 200, idealWidth: 240, maxWidth: 350)
                    designPanel
                }
            } else {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "paintbrush.pointed")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text("Paste a Figma URL above to get started")
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .background(Color(.windowBackgroundColor))
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc")
                .foregroundStyle(.secondary)
            if let name = viewModel.fileName {
                Text(name)
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(1)
            } else {
                Text("No file open")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Open .fig file...") {
                viewModel.openFile()
            }
        }
        .padding(12)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                DispatchQueue.main.async {
                    viewModel.loadFile(at: url)
                }
            }
            return true
        }
    }

    // MARK: - Layer Sidebar

    private var layerSidebar: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Layers")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let root = viewModel.rootNode {
                        LayerRow(node: root, depth: 0, selectedId: viewModel.selectedNodeId) { node in
                            viewModel.selectNode(node)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .background(Color(.controlBackgroundColor))
    }

    // MARK: - Design Panel (right side)

    private var designPanel: some View {
        VStack(spacing: 0) {
            // Selected node info bar
            if let node = viewModel.selectedNode {
                HStack(spacing: 12) {
                    Image(systemName: node.iconName)
                        .foregroundStyle(.secondary)
                    Text(node.name)
                        .font(.caption)
                        .fontWeight(.medium)
                    Text(node.type)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(.controlBackgroundColor))
                        .cornerRadius(4)
                    if let size = node.sizeLabel {
                        Label(size, systemImage: "ruler")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(Array(node.fills.prefix(3).enumerated()), id: \.offset) { _, fill in
                        if let nsColor = fill.nsColor {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(Color(nsColor: nsColor))
                                    .frame(width: 10, height: 10)
                                    .overlay(Circle().stroke(Color.secondary.opacity(0.3), lineWidth: 0.5))
                                if let hex = fill.hexColor {
                                    Text(hex)
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    Spacer()
                    Button("Send to Claude") {
                        sendToClaudePrompt()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                Divider()
            }

            // Canvas renderer
            if let root = viewModel.rootNode {
                FigmaCanvasView(root: root, selectedNodeId: viewModel.selectedNodeId)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func sendToClaudePrompt() {
        guard let node = viewModel.selectedNode else { return }
        var parts: [String] = []
        parts.append("I'm looking at a Figma design:")
        if let name = viewModel.fileName {
            parts.append("File: \(name)")
        }
        parts.append("Component: \(node.name)")
        parts.append("Type: \(node.type)")
        if let size = node.sizeLabel {
            parts.append("Size: \(size)")
        }
        if !node.fills.isEmpty {
            let colors = node.fills.compactMap { $0.hexColor }
            if !colors.isEmpty {
                parts.append("Colors: \(colors.joined(separator: ", "))")
            }
        }
        // Include child layer names for context
        if !node.children.isEmpty {
            parts.append("Layers: \(describeChildren(node, depth: 0))")
        }
        parts.append("")
        parts.append("Please help me implement this design in code.")
        onPrompt(parts.joined(separator: "\n"))
    }

    private func describeChildren(_ node: FigmaNode, depth: Int) -> String {
        let indent = String(repeating: "  ", count: depth)
        var lines: [String] = []
        for child in node.children {
            var desc = "\(indent)- \(child.name) (\(child.type))"
            if let size = child.sizeLabel { desc += " \(size)" }
            lines.append(desc)
            if !child.children.isEmpty && depth < 2 {
                lines.append(describeChildren(child, depth: depth + 1))
            }
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Canvas Renderer

struct FigmaCanvasView: View {
    let root: FigmaNode
    let selectedNodeId: String?

    @State private var zoom: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var dragStart: CGSize = .zero

    private var canvasWidth: CGFloat {
        CGFloat(root.width ?? 400)
    }

    private var canvasHeight: CGFloat {
        CGFloat(root.height ?? 400)
    }

    // The root's absolute position — all children are offset relative to this
    private var rootX: CGFloat { CGFloat(root.x ?? 0) }
    private var rootY: CGFloat { CGFloat(root.y ?? 0) }

    var body: some View {
        GeometryReader { geo in
            let initialScale = min(
                (geo.size.width - 32) / canvasWidth,
                (geo.size.height - 32) / canvasHeight,
                1.0
            )

            ZStack {
                // Checkerboard background
                Color(.windowBackgroundColor)

                Canvas { context, size in
                    let scale = initialScale * zoom
                    let offsetX = (size.width - canvasWidth * scale) / 2 + panOffset.width
                    let offsetY = (size.height - canvasHeight * scale) / 2 + panOffset.height

                    context.translateBy(x: offsetX, y: offsetY)
                    context.scaleBy(x: scale, y: scale)
                    // Translate so root is at origin
                    context.translateBy(x: -rootX, y: -rootY)

                    drawNode(root, in: &context, selectedId: selectedNodeId)
                }
            }
            .clipped()
            .gesture(
                MagnificationGesture()
                    .onChanged { value in
                        zoom = max(0.1, min(10, value))
                    }
            )
            .gesture(
                DragGesture()
                    .onChanged { value in
                        panOffset = CGSize(
                            width: dragStart.width + value.translation.width,
                            height: dragStart.height + value.translation.height
                        )
                    }
                    .onEnded { _ in
                        dragStart = panOffset
                    }
            )
        }
    }

    private func drawNode(_ node: FigmaNode, in context: inout GraphicsContext, selectedId: String?) {
        guard node.visible else { return }
        guard let x = node.x, let y = node.y,
              let w = node.width, let h = node.height else {
            // Nodes without bounds (like DOCUMENT) — just draw children
            for child in node.children {
                drawNode(child, in: &context, selectedId: selectedId)
            }
            return
        }

        let rect = CGRect(x: x, y: y, width: w, height: h)
        let cr = CGFloat(node.cornerRadius ?? 0)
        let path: Path
        if let radii = node.rectangleCornerRadii, radii.count == 4 {
            let size = CGSize(width: w, height: h)
            path = Path(roundedRect: CGRect(origin: rect.origin, size: size),
                       cornerRadii: RectangleCornerRadii(
                           topLeading: radii[0], bottomLeading: radii[3],
                           bottomTrailing: radii[2], topTrailing: radii[1]))
        } else if cr > 0 {
            path = Path(roundedRect: rect, cornerRadius: cr)
        } else if node.type == "ELLIPSE" {
            path = Path(ellipseIn: rect)
        } else {
            path = Path(rect)
        }

        // Apply opacity
        if node.opacity < 1 {
            context.opacity = node.opacity
        }

        // Draw fills
        for fill in node.fills {
            if let nsColor = fill.nsColor {
                context.fill(path, with: .color(Color(nsColor: nsColor)))
            }
        }

        // Draw text
        if node.type == "TEXT", let chars = node.characters {
            let size = CGFloat(node.fontSize ?? 14)
            let weight: Font.Weight = {
                switch node.fontWeight ?? 400 {
                case ...199: return .ultraLight
                case 200...299: return .thin
                case 300...399: return .light
                case 400...499: return .regular
                case 500...599: return .medium
                case 600...699: return .semibold
                case 700...799: return .bold
                case 800...899: return .heavy
                default: return .black
                }
            }()

            let font: Font
            if let family = node.fontFamily {
                font = .custom(family, size: size).weight(weight)
            } else {
                font = .system(size: size, weight: weight)
            }

            // Text fill color (first solid fill, or black)
            let textColor: Color = node.fills.first?.nsColor.map { Color(nsColor: $0) } ?? .black

            let text = Text(chars).font(font).foregroundColor(textColor)
            let resolvedText = context.resolve(text)
            context.draw(resolvedText, in: rect)
        }

        // Draw children (clip if needed)
        if !node.children.isEmpty {
            if node.clipsContent {
                context.clipToLayer { clippingContext in
                    clippingContext.fill(path, with: .color(.white))
                }
            }
            for child in node.children {
                drawNode(child, in: &context, selectedId: selectedId)
            }
        }

        // Draw strokes
        if let strokeWeight = node.strokeWeight, strokeWeight > 0 {
            for stroke in node.strokes {
                if let nsColor = stroke.nsColor {
                    context.stroke(path, with: .color(Color(nsColor: nsColor)),
                                  lineWidth: CGFloat(strokeWeight))
                }
            }
        }

        // Highlight selected node
        if node.id == selectedId {
            context.stroke(
                Path(rect.insetBy(dx: -1, dy: -1)),
                with: .color(.accentColor),
                lineWidth: 2
            )
        }

        // Reset opacity
        if node.opacity < 1 {
            context.opacity = 1
        }
    }
}

// MARK: - Layer Row (recursive)

struct LayerRow: View {
    let node: FigmaNode
    let depth: Int
    let selectedId: String?
    let onSelect: (FigmaNode) -> Void

    @State private var isExpanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                // Expand/collapse toggle
                if !node.children.isEmpty {
                    Button(action: { isExpanded.toggle() }) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8))
                            .frame(width: 12)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                } else {
                    Spacer().frame(width: 12)
                }

                Image(systemName: node.iconName)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .frame(width: 14)

                Text(node.name)
                    .font(.system(.caption, design: .default))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer()

                if let size = node.sizeLabel {
                    Text(size)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.leading, CGFloat(depth) * 16 + 4)
            .padding(.trailing, 8)
            .padding(.vertical, 3)
            .background(selectedId == node.id ? Color.accentColor.opacity(0.2) : Color.clear)
            .contentShape(Rectangle())
            .onTapGesture { onSelect(node) }

            if isExpanded {
                ForEach(node.children) { child in
                    LayerRow(node: child, depth: depth + 1, selectedId: selectedId, onSelect: onSelect)
                }
            }
        }
    }
}
