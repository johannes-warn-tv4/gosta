import Foundation
import Compression

// MARK: - Fig-Kiwi Archive

/// Parses Figma's `.fig` binary file format (fig-kiwi archive containing kiwi-encoded schema + data).
struct FigmaFileParser {

    struct FigmaFile {
        let version: UInt32
        let schema: KiwiSchema
        let message: KiwiValue
    }

    static func parse(data: Data) throws -> FigmaFile {
        let reader = BinaryReader(data: data)

        // Header: "fig-kiwi" (8 bytes) + uint32 version
        let prelude = try reader.readBytes(8)
        guard String(bytes: prelude, encoding: .ascii) == "fig-kiwi" else {
            throw FigError.badMagic
        }
        let version = try reader.readUInt32LE()

        // Chunks: (uint32 size, data[size]) pairs
        var chunks: [Data] = []
        while reader.remaining > 4 {
            let size = Int(try reader.readUInt32LE())
            let chunkData = try reader.readData(size)
            chunks.append(chunkData)
        }
        guard chunks.count >= 2 else { throw FigError.missingChunks }

        // Chunk 0: deflate-compressed kiwi schema
        let schemaBytes = try decompressDeflateRaw(chunks[0])
        let schema = try KiwiSchemaParser.parse(data: schemaBytes)

        // Chunk 1: zstd-compressed kiwi message data
        let dataBytes = try decompressZstd(chunks[1])
        let decoder = KiwiDecoder(data: dataBytes, schema: schema)
        let messageDefIndex = schema.definitionIndex(named: "Message")
            ?? schema.definitions.count - 1
        let message = try decoder.readMessage(definitionIndex: messageDefIndex)

        return FigmaFile(version: version, schema: schema, message: message)
    }

    private static func decompressDeflateRaw(_ data: Data) throws -> Data {
        // Apple Compression framework handles raw deflate
        var capacity = data.count * 20
        while capacity < data.count * 100 {
            let dest = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
            defer { dest.deallocate() }
            let size = data.withUnsafeBytes { srcPtr -> Int in
                guard let src = srcPtr.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
                return compression_decode_buffer(dest, capacity, src, data.count, nil, COMPRESSION_ZLIB)
            }
            if size > 0 {
                return Data(bytes: dest, count: size)
            }
            capacity *= 2
        }
        throw FigError.decompressionFailed
    }

    private static func decompressZstd(_ data: Data) throws -> Data {
        // Use zstd command-line tool
        let tempIn = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zst")
        let tempOut = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".dec")
        defer { try? FileManager.default.removeItem(at: tempIn); try? FileManager.default.removeItem(at: tempOut) }

        try data.write(to: tempIn)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/zstd")
        process.arguments = ["-d", tempIn.path, "-o", tempOut.path, "--force"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else { throw FigError.decompressionFailed }
        return try Data(contentsOf: tempOut)
    }
}

enum FigError: Error, CustomStringConvertible {
    case badMagic
    case missingChunks
    case decompressionFailed
    case unexpectedEnd
    case unknownField(Int, String)
    case badString

    var description: String {
        switch self {
        case .badMagic: "Not a fig-kiwi file"
        case .missingChunks: "Expected at least 2 chunks"
        case .decompressionFailed: "Decompression failed"
        case .unexpectedEnd: "Unexpected end of data"
        case .unknownField(let idx, let msg): "Unknown field \(idx) in \(msg)"
        case .badString: "Invalid string"
        }
    }
}

// MARK: - Binary Reader

final class BinaryReader {
    let bytes: [UInt8]
    var offset: Int = 0

    init(data: Data) { self.bytes = Array(data) }

    var remaining: Int { bytes.count - offset }

    func readByte() throws -> UInt8 {
        guard offset < bytes.count else { throw FigError.unexpectedEnd }
        let b = bytes[offset]
        offset += 1
        return b
    }

    func readBytes(_ count: Int) throws -> [UInt8] {
        guard offset + count <= bytes.count else { throw FigError.unexpectedEnd }
        let result = Array(bytes[offset..<offset+count])
        offset += count
        return result
    }

    func readData(_ count: Int) throws -> Data {
        guard offset + count <= bytes.count else { throw FigError.unexpectedEnd }
        let d = Data(bytes[offset..<offset+count])
        offset += count
        return d
    }

    func readUInt32LE() throws -> UInt32 {
        let bytes = try readBytes(4)
        return UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
    }

    func readVarUInt() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            let b = try readByte()
            result |= UInt64(b & 0x7F) << shift
            if b & 0x80 == 0 { break }
            shift += 7
        }
        return result
    }

    func readFloat32() throws -> Float {
        let bytes = try readBytes(4)
        return bytes.withUnsafeBufferPointer { ptr in
            ptr.baseAddress!.withMemoryRebound(to: Float.self, capacity: 1) { $0.pointee }
        }
    }

    func readNullTerminatedString() throws -> String {
        let start = offset
        while offset < bytes.count && bytes[offset] != 0 {
            offset += 1
        }
        guard offset < bytes.count else { throw FigError.unexpectedEnd }
        let strBytes = Array(bytes[start..<offset])
        offset += 1 // skip null terminator
        if let s = String(bytes: strBytes, encoding: .utf8) { return s }
        // Fallback for non-UTF-8 data in some Figma fields
        return String(strBytes.map { Character(UnicodeScalar($0)) })
    }
}

// MARK: - Kiwi Schema

struct KiwiSchema {
    let definitions: [Definition]

    enum DefinitionKind: UInt8 { case enumDef = 0, structDef = 1, messageDef = 2 }

    struct Definition {
        let name: String
        let kind: DefinitionKind
        let fields: [Field]
    }

    struct Field {
        let name: String
        // For enums:
        let enumValue: Int?
        // For struct/message:
        let typeVal: Int?   // zigzag-decoded: negative = builtin, >=0 = schema index
        let isArray: Bool
        let index: Int?     // field tag for messages, order for structs
    }

    func definitionIndex(named name: String) -> Int? {
        definitions.firstIndex { $0.name == name }
    }

    /// Builtin type IDs (zigzag-decoded negative values)
    static let typeBool   = -1
    static let typeByte   = -2
    static let typeInt    = -3
    static let typeUInt   = -4
    static let typeFloat  = -5
    static let typeString = -6
}

struct KiwiSchemaParser {
    static func parse(data: Data) throws -> KiwiSchema {
        let reader = BinaryReader(data: data)
        let numDefs = Int(try reader.readVarUInt())
        var definitions: [KiwiSchema.Definition] = []

        for _ in 0..<numDefs {
            let name = try reader.readNullTerminatedString()
            let kindByte = try reader.readByte()
            guard let kind = KiwiSchema.DefinitionKind(rawValue: kindByte) else {
                throw FigError.unknownField(Int(kindByte), "schema kind")
            }
            let numFields = Int(try reader.readVarUInt())
            var fields: [KiwiSchema.Field] = []

            switch kind {
            case .enumDef:
                for _ in 0..<numFields {
                    let fname = try reader.readNullTerminatedString()
                    // 3-byte big-endian value
                    let b = try reader.readBytes(3)
                    let val = Int(b[0]) << 16 | Int(b[1]) << 8 | Int(b[2])
                    fields.append(.init(name: fname, enumValue: val, typeVal: nil, isArray: false, index: nil))
                }
            case .structDef, .messageDef:
                for _ in 0..<numFields {
                    let fname = try reader.readNullTerminatedString()
                    let rawType = try reader.readVarUInt()
                    let isArrayRaw = try reader.readVarUInt()
                    let index = Int(try reader.readVarUInt())
                    let typeVal = zigzag(rawType)
                    fields.append(.init(name: fname, enumValue: nil, typeVal: typeVal, isArray: isArrayRaw != 0, index: index))
                }
            }

            definitions.append(.init(name: name, kind: kind, fields: fields))
        }

        return KiwiSchema(definitions: definitions)
    }

    private static func zigzag(_ n: UInt64) -> Int {
        Int(Int64(n >> 1) ^ -(Int64(n) & 1))
    }
}

// MARK: - Kiwi Values

/// A decoded kiwi value — enum, struct, message, or primitive.
indirect enum KiwiValue: CustomStringConvertible {
    case bool(Bool)
    case byte(UInt8)
    case int(Int)
    case uint(UInt64)
    case float(Float)
    case string(String)
    case enumCase(String)
    case message([String: KiwiValue])
    case array([KiwiValue])
    case null

    var description: String {
        switch self {
        case .bool(let v): return "\(v)"
        case .byte(let v): return "\(v)"
        case .int(let v): return "\(v)"
        case .uint(let v): return "\(v)"
        case .float(let v): return "\(v)"
        case .string(let v): return "\"\(v)\""
        case .enumCase(let v): return v
        case .message(let fields):
            let inner = fields.sorted(by: { $0.key < $1.key })
                .map { "\($0.key): \($0.value)" }.joined(separator: ", ")
            return "{\(inner)}"
        case .array(let items): return "[\(items.map(\.description).joined(separator: ", "))]"
        case .null: return "null"
        }
    }

    /// Subscript for message fields
    subscript(_ key: String) -> KiwiValue? {
        if case .message(let fields) = self { return fields[key] }
        return nil
    }

    var stringValue: String? { if case .string(let s) = self { return s } else { return nil } }
    var intValue: Int? { if case .int(let v) = self { return v } else { return nil } }
    var uintValue: UInt64? { if case .uint(let v) = self { return v } else { return nil } }
    var floatValue: Float? { if case .float(let v) = self { return v } else { return nil } }
    var boolValue: Bool? { if case .bool(let v) = self { return v } else { return nil } }
    var enumValue: String? { if case .enumCase(let v) = self { return v } else { return nil } }
    var arrayValue: [KiwiValue]? { if case .array(let v) = self { return v } else { return nil } }
    var messageFields: [String: KiwiValue]? { if case .message(let v) = self { return v } else { return nil } }
}

// MARK: - Kiwi Decoder

final class KiwiDecoder {
    let reader: BinaryReader
    let schema: KiwiSchema

    init(data: Data, schema: KiwiSchema) {
        self.reader = BinaryReader(data: data)
        self.schema = schema
    }

    func readValue(typeVal: Int, depth: Int = 0) throws -> KiwiValue {
        switch typeVal {
        case KiwiSchema.typeBool:
            return .bool(try reader.readByte() != 0)
        case KiwiSchema.typeByte:
            return .byte(try reader.readByte())
        case KiwiSchema.typeInt:
            let raw = try reader.readVarUInt()
            let v = Int(Int64(raw >> 1) ^ -(Int64(raw) & 1))
            return .int(v)
        case KiwiSchema.typeUInt:
            return .uint(try reader.readVarUInt())
        case KiwiSchema.typeFloat:
            let v = try reader.readFloat32()
            // Figma uses 0x7f000000 (≈1.7e38) as a sentinel for "unset"
            if v.magnitude > 1e30 { return .null }
            return .float(v)
        case KiwiSchema.typeString:
            return .string(try reader.readNullTerminatedString())
        default:
            guard typeVal >= 0, typeVal < schema.definitions.count else {
                return .null
            }
            let def = schema.definitions[typeVal]
            switch def.kind {
            case .enumDef:
                let val = Int(try reader.readVarUInt())
                let name = def.fields.first(where: { $0.enumValue == val })?.name ?? "enum_\(val)"
                return .enumCase(name)
            case .structDef:
                return try readStruct(definitionIndex: typeVal, depth: depth + 1)
            case .messageDef:
                return try readMessage(definitionIndex: typeVal, depth: depth + 1)
            }
        }
    }

    func readStruct(definitionIndex: Int, depth: Int = 0) throws -> KiwiValue {
        let def = schema.definitions[definitionIndex]
        var fields: [String: KiwiValue] = [:]
        for field in def.fields {
            guard let tv = field.typeVal else { continue }
            if field.isArray {
                let count = Int(try reader.readVarUInt())
                var items: [KiwiValue] = []
                for _ in 0..<count {
                    items.append(try readValue(typeVal: tv, depth: depth))
                }
                fields[field.name] = .array(items)
            } else {
                fields[field.name] = try readValue(typeVal: tv, depth: depth)
            }
        }
        return .message(fields)
    }

    func readMessage(definitionIndex: Int, depth: Int = 0) throws -> KiwiValue {
        let def = schema.definitions[definitionIndex]
        let fieldMap = Dictionary(def.fields.compactMap { f in
            f.index.map { ($0, f) }
        }, uniquingKeysWith: { a, _ in a })

        var result: [String: KiwiValue] = [:]

        if depth > 20 {
            try skipMessage(definitionIndex: definitionIndex)
            return .null
        }

        while true {
            let fi = Int(try reader.readVarUInt())
            if fi == 0 { break }

            guard let field = fieldMap[fi] else {
                // Unknown field — can't skip without knowing type.
                // Scan forward for a 0x00 terminator as recovery.
                while reader.remaining > 0 {
                    if try reader.readByte() == 0 { break }
                }
                break
            }
            guard let tv = field.typeVal else { continue }

            if field.isArray {
                let count = Int(try reader.readVarUInt())
                if tv >= 0, tv < schema.definitions.count,
                   schema.definitions[tv].kind == .messageDef {
                    result[field.name] = .array(
                        try readMessageArray(definitionIndex: tv, count: count, depth: depth)
                    )
                } else {
                    var items: [KiwiValue] = []
                    for _ in 0..<count {
                        items.append(try readValue(typeVal: tv, depth: depth))
                    }
                    result[field.name] = .array(items)
                }
            } else {
                result[field.name] = try readValue(typeVal: tv, depth: depth)
            }
        }

        return .message(result)
    }

    /// Reads an array of messages in Figma's packed format.
    /// Items are concatenated without terminators. Duplicate field indices mark
    /// sub-item boundaries (multiple nodes packed together). Reads until all
    /// data in the stream is consumed.
    func readMessageArray(definitionIndex: Int, count: Int, depth: Int) throws -> [KiwiValue] {
        let def = schema.definitions[definitionIndex]
        let fieldMap = Dictionary(def.fields.compactMap { f in
            f.index.map { ($0, f) }
        }, uniquingKeysWith: { a, _ in a })

        var allItems: [KiwiValue] = []
        var current: [String: KiwiValue] = [:]
        var seenFields: Set<Int> = []

        while reader.remaining > 0 {
            let savedOffset = reader.offset
            let fi = Int(try reader.readVarUInt())

            // fi == 0 at EOF means we're done
            if fi == 0 {
                if !current.isEmpty {
                    allItems.append(.message(current))
                    current = [:]
                    seenFields = []
                }
                // If this was the end-of-stream, stop
                if reader.remaining == 0 { break }
                continue
            }

            if seenFields.contains(fi) {
                // Duplicate field = new sub-item boundary
                allItems.append(.message(current))
                current = [:]
                seenFields = []
                reader.offset = savedOffset
                continue
            }

            guard let field = fieldMap[fi] else {
                // Unknown field — put back and let caller handle
                reader.offset = savedOffset
                break
            }
            guard let tv = field.typeVal else { continue }

            seenFields.insert(fi)

            if field.isArray {
                let arrCount = Int(try reader.readVarUInt())
                if tv >= 0, tv < schema.definitions.count,
                   schema.definitions[tv].kind == .messageDef {
                    current[field.name] = .array(
                        try readMessageArray(definitionIndex: tv, count: arrCount, depth: depth + 1)
                    )
                } else {
                    var arrItems: [KiwiValue] = []
                    for _ in 0..<arrCount {
                        arrItems.append(try readValue(typeVal: tv, depth: depth + 1))
                    }
                    current[field.name] = .array(arrItems)
                }
            } else {
                current[field.name] = try readValue(typeVal: tv, depth: depth + 1)
            }
        }

        if !current.isEmpty {
            allItems.append(.message(current))
        }

        return allItems
    }

    private func skipValue(typeVal: Int) throws {
        switch typeVal {
        case KiwiSchema.typeBool, KiwiSchema.typeByte:
            _ = try reader.readByte()
        case KiwiSchema.typeInt, KiwiSchema.typeUInt:
            _ = try reader.readVarUInt()
        case KiwiSchema.typeFloat:
            _ = try reader.readBytes(4)
        case KiwiSchema.typeString:
            _ = try reader.readNullTerminatedString()
        default:
            guard typeVal >= 0, typeVal < schema.definitions.count else { return }
            let def = schema.definitions[typeVal]
            switch def.kind {
            case .enumDef: _ = try reader.readVarUInt()
            case .structDef:
                for f in def.fields {
                    guard let tv = f.typeVal else { continue }
                    if f.isArray {
                        let c = Int(try reader.readVarUInt())
                        for _ in 0..<c { try skipValue(typeVal: tv) }
                    } else {
                        try skipValue(typeVal: tv)
                    }
                }
            case .messageDef:
                try skipMessage(definitionIndex: typeVal)
            }
        }
    }

    private func skipMessage(definitionIndex: Int) throws {
        let def = schema.definitions[definitionIndex]
        let fieldMap = Dictionary(def.fields.compactMap { f in
            f.index.map { ($0, f) }
        }, uniquingKeysWith: { a, _ in a })

        while true {
            let fi = Int(try reader.readVarUInt())
            if fi == 0 { break }
            guard let field = fieldMap[fi] else {
                throw FigError.unknownField(fi, def.name)
            }
            guard let tv = field.typeVal else { continue }
            if field.isArray {
                let c = Int(try reader.readVarUInt())
                for _ in 0..<c { try skipValue(typeVal: tv) }
            } else {
                try skipValue(typeVal: tv)
            }
        }
    }
}

// MARK: - Conversion to FigmaNode UI Tree

extension FigmaFileParser.FigmaFile {
    /// Parsed flat node with kiwi properties.
    struct ParsedNode {
        let type: String
        let name: String
        let guid: String
        let parentGuid: String
        let properties: [String: KiwiValue]
    }

    /// Extracts all nodes from the parsed file into a flat list.
    func extractParsedNodes() -> [ParsedNode] {
        guard let nodeChanges = message["nodeChanges"]?.arrayValue else { return [] }

        return nodeChanges.compactMap { value -> ParsedNode? in
            guard let fields = value.messageFields else { return nil }
            let type = fields["type"]?.enumValue ?? "?"
            let name = fields["name"]?.stringValue ?? ""

            let guid: String
            if let g = fields["guid"]?.messageFields {
                let s = g["sessionID"]?.uintValue ?? 0
                let l = g["localID"]?.uintValue ?? 0
                guid = "\(s):\(l)"
            } else {
                guid = "?"
            }

            let parentGuid: String
            if let pi = fields["parentIndex"]?.messageFields,
               let pg = pi["guid"]?.messageFields {
                let s = pg["sessionID"]?.uintValue ?? 0
                let l = pg["localID"]?.uintValue ?? 0
                parentGuid = "\(s):\(l)"
            } else {
                parentGuid = "?"
            }

            return ParsedNode(type: type, name: name, guid: guid, parentGuid: parentGuid, properties: fields)
        }
    }

    /// Converts the parsed file into a `FigmaNode` tree suitable for the canvas UI.
    func toFigmaNodeTree() -> FigmaNode? {
        let parsed = extractParsedNodes()
        guard !parsed.isEmpty else { return nil }

        // Build lookup and children map
        let childrenMap = Dictionary(grouping: parsed, by: \.parentGuid)

        func convert(_ node: ParsedNode) -> FigmaNode {
            let p = node.properties

            let size = p["size"]?.messageFields
            let width = size?["x"]?.floatValue.flatMap { $0 > 0 && $0 < 1e6 ? Double($0) : nil }
            let height = size?["y"]?.floatValue.flatMap { $0 > 0 && $0 < 1e6 ? Double($0) : nil }

            let transform = p["transform"]?.messageFields
            let x = transform?["m02"]?.floatValue.flatMap { abs($0) < 1e6 ? Double($0) : nil }
            let y = transform?["m12"]?.floatValue.flatMap { abs($0) < 1e6 ? Double($0) : nil }

            let fills = (p["fills"]?.arrayValue ?? []).compactMap { fill -> FigmaFill? in
                guard let type = fill["type"]?.enumValue else { return nil }
                let visible = fill["visible"]?.boolValue ?? true
                guard visible else { return nil }
                let opacity = fill["opacity"]?.floatValue.map { Double($0) } ?? 1.0
                var color: (r: Double, g: Double, b: Double, a: Double)?
                if let c = fill["color"]?.messageFields {
                    color = (
                        r: c["r"]?.floatValue.map { Double($0) } ?? 0,
                        g: c["g"]?.floatValue.map { Double($0) } ?? 0,
                        b: c["b"]?.floatValue.map { Double($0) } ?? 0,
                        a: c["a"]?.floatValue.map { Double($0) } ?? 1
                    )
                }
                return FigmaFill(type: type, color: color, opacity: opacity)
            }

            let strokes = (p["strokes"]?.arrayValue ?? []).compactMap { stroke -> FigmaFill? in
                guard let type = stroke["type"]?.enumValue else { return nil }
                let opacity = stroke["opacity"]?.floatValue.map { Double($0) } ?? 1.0
                var color: (r: Double, g: Double, b: Double, a: Double)?
                if let c = stroke["color"]?.messageFields {
                    color = (
                        r: c["r"]?.floatValue.map { Double($0) } ?? 0,
                        g: c["g"]?.floatValue.map { Double($0) } ?? 0,
                        b: c["b"]?.floatValue.map { Double($0) } ?? 0,
                        a: c["a"]?.floatValue.map { Double($0) } ?? 1
                    )
                }
                return FigmaFill(type: type, color: color, opacity: opacity)
            }

            let strokeWeight = p["strokeWeight"]?.floatValue.map { Double($0) }
            let cornerRadius = p["cornerRadius"]?.floatValue.map { Double($0) }
            let opacity = p["opacity"]?.floatValue.map { Double($0) } ?? 1.0
            let visible = p["visible"]?.boolValue ?? true

            let characters = p["characters"]?.stringValue
            let fontSize = p["fontSize"]?.floatValue.flatMap { $0 < 1000 ? Double($0) : nil }
            let fontName = p["fontName"]?.messageFields
            let fontFamily = fontName?["family"]?.stringValue
            let fontStyle = fontName?["style"]?.stringValue
            let fontWeight: Int? = {
                guard let style = fontStyle?.lowercased() else { return nil }
                if style.contains("black") { return 900 }
                if style.contains("extrabold") || style.contains("extra bold") { return 800 }
                if style.contains("bold") { return 700 }
                if style.contains("semibold") || style.contains("semi bold") { return 600 }
                if style.contains("medium") { return 500 }
                if style.contains("regular") { return 400 }
                if style.contains("light") { return 300 }
                if style.contains("thin") { return 200 }
                return 400
            }()

            let textAlign = p["textAlignHorizontal"]?.enumValue

            let children = (childrenMap[node.guid] ?? []).map { convert($0) }

            return FigmaNode(
                id: node.guid, name: node.name, type: node.type,
                x: x, y: y, width: width, height: height,
                fills: fills, strokes: strokes,
                strokeWeight: strokeWeight,
                cornerRadius: cornerRadius,
                opacity: opacity, visible: visible,
                children: children,
                characters: characters, fontSize: fontSize,
                fontFamily: fontFamily, fontWeight: fontWeight,
                textAlignHorizontal: textAlign
            )
        }

        // Find the first CANVAS or FRAME node to use as root (skip DOCUMENT)
        let roots = childrenMap["0:0"] ?? parsed.filter { $0.parentGuid == "?" }
        if let document = roots.first(where: { $0.type == "DOCUMENT" }) {
            let docChildren = childrenMap[document.guid] ?? []
            // Return first visible canvas/page
            if let page = docChildren.first(where: { $0.type == "CANVAS" && ($0.properties["visible"]?.boolValue ?? true) }) {
                return convert(page)
            }
            return convert(document)
        }
        return roots.first.map { convert($0) }
    }
}
