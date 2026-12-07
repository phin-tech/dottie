import Foundation

/// A Sendable JSON value used for custom MCP tool schemas, parameter defaults, and arguments.
public enum CustomJSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([CustomJSONValue])
    case object([String: CustomJSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? c.decode(Double.self) {
            self = .number(n)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let a = try? c.decode([CustomJSONValue].self) {
            self = .array(a)
        } else {
            self = .object(try c.decode([String: CustomJSONValue].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n):
            if n.isFinite, n == n.rounded(), abs(n) < 1e15 {
                try c.encode(Int64(n))
            } else {
                try c.encode(n)
            }
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    /// Best-effort string representation for environment variable export.
    public var envString: String? {
        switch self {
        case .null: return nil
        case .bool(let b): return b ? "true" : "false"
        case .number(let n):
            return n.isFinite && n == n.rounded() && abs(n) < 1e15 ? String(Int64(n)) : String(n)
        case .string(let s): return s
        case .array, .object:
            guard let data = try? JSONEncoder().encode(self) else { return nil }
            return String(data: data, encoding: .utf8)
        }
    }
}

/// Whether a custom MCP tool runs inside Dottie's JavaScriptCore engine or as an external executable process.
public enum CustomToolKind: String, Codable, Equatable, Sendable {
    case script
    case executable

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self).lowercased()
        switch raw {
        case "script", "js", "dottie-js", "dottiejs": self = .script
        case "executable", "exec", "shell", "cli", "process": self = .executable
        default:
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Unknown tool kind '\(raw)'"))
        }
    }
}

/// One typed parameter declared by a custom tool script (via header comment or sidecar `.json`).
public struct CustomToolParameter: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Equatable, Sendable {
        case string, number, integer, boolean, array, object
    }

    public var name: String
    public var type: Kind
    public var description: String?
    public var required: Bool?
    public var `default`: CustomJSONValue?
    public var options: [String]?

    public init(name: String, type: Kind = .string, description: String? = nil,
                required: Bool? = nil, default: CustomJSONValue? = nil, options: [String]? = nil) {
        self.name = name
        self.type = type
        self.description = description
        self.required = required
        self.default = `default`
        self.options = options
    }

    enum CodingKeys: String, CodingKey {
        case name, type, description, required, options
        case `default`
        case enumValues = "enum"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        type = try c.decodeIfPresent(Kind.self, forKey: .type) ?? .string
        description = try c.decodeIfPresent(String.self, forKey: .description)
        required = try c.decodeIfPresent(Bool.self, forKey: .required)
        `default` = try c.decodeIfPresent(CustomJSONValue.self, forKey: .default)
        options = try c.decodeIfPresent([String].self, forKey: .options)
            ?? c.decodeIfPresent([String].self, forKey: .enumValues)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(type, forKey: .type)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(required, forKey: .required)
        try c.encodeIfPresent(`default`, forKey: .default)
        try c.encodeIfPresent(options, forKey: .options)
    }
}

/// Optional metadata from a sidecar JSON file or script header comments.
public struct CustomToolMetadata: Codable, Equatable, Sendable {
    public var name: String?
    public var description: String?
    public var kind: CustomToolKind?
    public var timeout: Double?
    public var takesDocument: Bool?
    public var parameters: [CustomToolParameter]?
    public var inputSchema: [String: CustomJSONValue]?

    public init(name: String? = nil, description: String? = nil, kind: CustomToolKind? = nil,
                timeout: Double? = nil, takesDocument: Bool? = nil,
                parameters: [CustomToolParameter]? = nil, inputSchema: [String: CustomJSONValue]? = nil) {
        self.name = name
        self.description = description
        self.kind = kind
        self.timeout = timeout
        self.takesDocument = takesDocument
        self.parameters = parameters
        self.inputSchema = inputSchema
    }
}

/// A discovered script tool in `MCPTools/`, ready to expose over MCP when `error == nil && enabled`.
public struct CustomToolDefinition: Equatable, Sendable, Identifiable {
    /// Stable identifier (the script filename, e.g. `"publish.sh"`), used for `disabled.json`.
    public var id: String
    /// MCP tool name exposed in `tools/list`.
    public var name: String
    public var description: String
    public var kind: CustomToolKind
    public var scriptURL: URL
    public var sidecarURL: URL?
    public var takesDocument: Bool
    public var timeout: Double
    public var parameters: [CustomToolParameter]
    public var rawInputSchema: [String: CustomJSONValue]?
    public var enabled: Bool
    public var error: String?

    public var isAvailable: Bool { enabled && error == nil }

    /// Parameter specs for UI forms (from `parameters`, or derived from `rawInputSchema.properties`),
    /// omitting `path` and `page` which the active document window supplies automatically.
    public var effectiveParameters: [CustomToolParameter] {
        if !parameters.isEmpty {
            return parameters.filter { $0.name != "path" && $0.name != "page" }
        }
        guard let rawInputSchema,
              case .object(let props)? = rawInputSchema["properties"] else {
            return []
        }
        var requiredNames = Set<String>()
        if case .array(let req)? = rawInputSchema["required"] {
            for item in req {
                if case .string(let name) = item { requiredNames.insert(name) }
            }
        }
        return props.keys
            .filter { $0 != "path" && $0 != "page" }
            .sorted()
            .compactMap { key -> CustomToolParameter? in
                guard case .object(let spec) = props[key] else { return nil }
                let rawType: String = {
                    if case .string(let t)? = spec["type"] { return t }
                    return "string"
                }()
                let kind = CustomToolParameter.Kind(rawValue: rawType) ?? .string
                let desc: String? = {
                    if case .string(let d)? = spec["description"] { return d }
                    return nil
                }()
                let options: [String]? = {
                    if case .array(let opts)? = spec["enum"] {
                        let list = opts.compactMap { if case .string(let s) = $0 { return s } else { return nil } }
                        return list.isEmpty ? nil : list
                    }
                    return nil
                }()
                return CustomToolParameter(
                    name: key,
                    type: kind,
                    description: desc,
                    required: requiredNames.contains(key),
                    default: spec["default"],
                    options: options
                )
            }
    }

    /// Builds a JSON Schema `object` suitable for MCP `Tool.inputSchema`.
    public func jsonSchemaObject() -> [String: CustomJSONValue] {
        if let rawInputSchema {
            var schema = rawInputSchema
            if schema["type"] == nil { schema["type"] = .string("object") }
            if takesDocument {
                var props: [String: CustomJSONValue]
                if case .object(let existing)? = schema["properties"] {
                    props = existing
                } else {
                    props = [:]
                }
                if props["path"] == nil { props["path"] = Self.defaultPathProperty }
                if props["page"] == nil { props["page"] = Self.defaultPageProperty }
                schema["properties"] = .object(props)
            }
            return schema
        }

        var props: [String: CustomJSONValue] = [:]
        var required: [CustomJSONValue] = []

        if takesDocument {
            props["path"] = Self.defaultPathProperty
            props["page"] = Self.defaultPageProperty
        }

        for param in parameters where !param.name.isEmpty {
            var p: [String: CustomJSONValue] = ["type": .string(param.type.rawValue)]
            if let desc = param.description, !desc.isEmpty {
                p["description"] = .string(desc)
            }
            if let options = param.options, !options.isEmpty {
                p["enum"] = .array(options.map { .string($0) })
            }
            if let def = param.default {
                p["default"] = def
            }
            props[param.name] = .object(p)
            if param.required == true {
                required.append(.string(param.name))
            }
        }

        var schema: [String: CustomJSONValue] = [
            "type": .string("object"),
            "properties": .object(props),
        ]
        if !required.isEmpty {
            schema["required"] = .array(required)
        }
        return schema
    }

    private static let defaultPathProperty: CustomJSONValue = .object([
        "type": .string("string"),
        "description": .string("Absolute path to a .dottie file, or \"current\" (default) for the frontmost open Dottie window"),
    ])

    private static let defaultPageProperty: CustomJSONValue = .object([
        "type": .string("string"),
        "description": .string("Page (tab) to target, by name or 1-based number; default the first page"),
    ])
}

/// Discovers, validates, and tracks user-supplied script tools in `~/Library/Application Support/Dottie/MCPTools`.
public final class CustomToolRegistry {
    /// `~/Library/Application Support/Dottie/MCPTools`, or `DOTTIE_MCP_TOOLS` when set.
    public static var folder: URL {
        if let dir = ProcessInfo.processInfo.environment["DOTTIE_MCP_TOOLS"], !dir.isEmpty {
            return URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Dottie/MCPTools", isDirectory: true)
    }

    public private(set) var entries: [CustomToolDefinition] = []

    /// Active, valid, enabled tools ready for `dottie-mcp`.
    public var availableTools: [CustomToolDefinition] { entries.filter(\.isAvailable) }

    public init() {}

    /// Scans `directory` for executable and `.js` scripts, parsing optional sidecar JSON or header metadata.
    public func scan(in directory: URL = CustomToolRegistry.folder,
                     disabled: Set<String> = CustomToolRegistry.disabledIDs(),
                     reservedNames: Set<String> = []) {
        entries = []
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        let scripts = contents
            .filter { shouldDiscover($0) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        var seenNames = Set<String>()
        for url in scripts {
            let entry = loadEntry(for: url, in: directory, disabled: disabled,
                                  reservedNames: reservedNames, seenNames: &seenNames)
            entries.append(entry)
        }
    }

    public static func disabledIDs(in directory: URL = CustomToolRegistry.folder) -> Set<String> {
        let file = directory.appendingPathComponent("disabled.json")
        guard let data = try? Data(contentsOf: file),
              let ids = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(ids)
    }

    public static func setDisabled(_ id: String, _ off: Bool, in directory: URL = CustomToolRegistry.folder) throws {
        var ids = disabledIDs(in: directory)
        if off { ids.insert(id) } else { ids.remove(id) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(ids.sorted()).write(to: directory.appendingPathComponent("disabled.json"), options: .atomic)
    }

    /// Creates `directory` and updates `dottie.d.ts` / `tsconfig.json` for `.js` tools inside it.
    public static func prepareFolder(_ directory: URL = CustomToolRegistry.folder) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try DottieScript.writeTypes(to: directory)
    }

    /// File sizes and modification dates for quick change detection across processes.
    public static func fingerprint(of directory: URL = CustomToolRegistry.folder) -> [String] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return items.compactMap { url -> String? in
            let v = try? url.resourceValues(forKeys: Set(keys))
            let perms = (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0
            return "\(url.path) \(v?.fileSize ?? -1) \(v?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0) \(perms)"
        }.sorted()
    }

    // MARK: Discovery & Parsing

    private func shouldDiscover(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        if name.hasPrefix(".") { return false }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue { return false }
        let ext = url.pathExtension.lowercased()
        if ext == "json" || ext == "md" || ext == "txt" { return false }
        if name.hasSuffix(".d.ts") { return false }
        if name.lowercased().hasPrefix("readme") || name.lowercased() == "license" { return false }
        return true
    }

    private func loadEntry(for url: URL, in directory: URL, disabled: Set<String>,
                           reservedNames: Set<String>, seenNames: inout Set<String>) -> CustomToolDefinition {
        let fileName = url.lastPathComponent
        let isEnabled = !disabled.contains(fileName)
        let sidecarURL = findSidecar(for: url, in: directory)
        let sourceText = Self.readPrefixText(of: url)

        var metadata = CustomToolMetadata()
        var parseError: String?

        if let header = sourceText {
            do {
                metadata = try Self.parseHeaderMetadata(from: header)
            } catch {
                parseError = error.localizedDescription
            }
        }

        if let sidecarURL {
            do {
                let data = try Data(contentsOf: sidecarURL)
                let sidecar = try JSONDecoder().decode(CustomToolMetadata.self, from: data)
                metadata = Self.merge(base: metadata, override: sidecar)
            } catch {
                parseError = "Invalid \(sidecarURL.lastPathComponent): \(error.localizedDescription)"
            }
        }

        let kind = metadata.kind ?? Self.inferKind(for: url, headerText: sourceText)
        let defaultName = Self.sanitizeName(url.deletingPathExtension().lastPathComponent)
        let toolName = metadata.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (toolName?.isEmpty == false ? toolName! : defaultName)
        let description = metadata.description?.trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty ?? "Custom \(kind == .script ? "Dottie JS" : "script") tool from \(fileName)"
        let timeout = min(max(metadata.timeout ?? (kind == .script ? DottieScript.defaultTimeLimit : 30), 1), 300)
        let takesDocument = metadata.takesDocument ?? true
        let parameters = metadata.parameters ?? []

        if parseError == nil {
            if !Self.isValidToolName(resolvedName) {
                parseError = "Tool name '\(resolvedName)' must be 1-64 characters matching [A-Za-z0-9_-]"
            } else if reservedNames.contains(resolvedName) {
                parseError = "Tool name '\(resolvedName)' conflicts with a built-in Dottie MCP tool"
            } else if isEnabled, !seenNames.insert(resolvedName).inserted {
                parseError = "Duplicate tool name '\(resolvedName)'"
            } else if kind == .executable, !FileManager.default.isExecutableFile(atPath: url.path) {
                parseError = "Not executable (run chmod +x \(fileName))"
            } else if kind == .script, (try? String(contentsOf: url, encoding: .utf8)) == nil {
                parseError = "Could not read \(fileName) as UTF-8 text"
            }
        }

        return CustomToolDefinition(
            id: fileName,
            name: resolvedName,
            description: description,
            kind: kind,
            scriptURL: url,
            sidecarURL: sidecarURL,
            takesDocument: takesDocument,
            timeout: timeout,
            parameters: parameters,
            rawInputSchema: metadata.inputSchema,
            enabled: isEnabled,
            error: parseError
        )
    }

    private func findSidecar(for scriptURL: URL, in directory: URL) -> URL? {
        let exact = directory.appendingPathComponent(scriptURL.lastPathComponent + ".json")
        if FileManager.default.fileExists(atPath: exact.path) { return exact }
        let stem = scriptURL.deletingPathExtension().lastPathComponent
        guard !stem.isEmpty else { return nil }
        let stemJSON = directory.appendingPathComponent(stem + ".json")
        if FileManager.default.fileExists(atPath: stemJSON.path) { return stemJSON }
        return nil
    }

    private static func inferKind(for url: URL, headerText: String?) -> CustomToolKind {
        if url.pathExtension.lowercased() == "js" {
            let hasShebang = headerText?.hasPrefix("#!") == true
            if hasShebang && FileManager.default.isExecutableFile(atPath: url.path) {
                return .executable
            }
            return .script
        }
        return .executable
    }

    private static func readPrefixText(of url: URL, maxBytes: Int = 16_384) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: maxBytes)) ?? Data()
        return String(data: data, encoding: .utf8)
    }

    private static func merge(base: CustomToolMetadata, override: CustomToolMetadata) -> CustomToolMetadata {
        CustomToolMetadata(
            name: override.name ?? base.name,
            description: override.description ?? base.description,
            kind: override.kind ?? base.kind,
            timeout: override.timeout ?? base.timeout,
            takesDocument: override.takesDocument ?? base.takesDocument,
            parameters: override.parameters ?? base.parameters,
            inputSchema: override.inputSchema ?? base.inputSchema
        )
    }

    static func sanitizeName(_ raw: String) -> String {
        let lowered = raw.lowercased()
        var out = ""
        var prevUnderscore = false
        for ch in lowered {
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_") {
                out.append(ch)
                prevUnderscore = (ch == "_")
            } else if !prevUnderscore {
                out.append("_")
                prevUnderscore = true
            }
        }
        let trimmed = out.trimmingCharacters(in: CharacterSet(charactersIn: "_-"))
        return trimmed.isEmpty ? "custom_tool" : String(trimmed.prefix(64))
    }

    static func isValidToolName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 64 && name.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-")
        }
    }

    /// Parses `# @mcp-*` / `// @mcp-*` comment directives or an embedded `@mcp { ... } @mcp-end` JSON block.
    static func parseHeaderMetadata(from text: String) throws -> CustomToolMetadata {
        let lines = text.components(separatedBy: .newlines).prefix(80)
        var meta = CustomToolMetadata()
        var params: [CustomToolParameter] = []
        var collectingJSON = false
        var jsonLines: [String] = []

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#!") { continue }

            guard let content = stripCommentPrefix(trimmed) else {
                if collectingJSON { jsonLines.append(rawLine) }
                continue
            }

            if collectingJSON {
                if content.hasPrefix("@mcp-end") || trimmed.hasSuffix("*/") {
                    collectingJSON = false
                    if trimmed.hasSuffix("*/"), !content.hasPrefix("@mcp-end") {
                        let cleaned = content.replacingOccurrences(of: "*/", with: "").trimmingCharacters(in: .whitespaces)
                        if !cleaned.isEmpty { jsonLines.append(cleaned) }
                    }
                    let jsonText = jsonLines.joined(separator: "\n")
                    let parsed = try JSONDecoder().decode(CustomToolMetadata.self, from: Data(jsonText.utf8))
                    meta = merge(base: meta, override: parsed)
                    jsonLines = []
                } else {
                    jsonLines.append(content)
                }
                continue
            }

            if content.hasPrefix("@mcp ") || content == "@mcp" {
                let rest = String(content.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                collectingJSON = true
                if !rest.isEmpty { jsonLines.append(rest) }
                continue
            }

            if let value = directiveValue("@mcp-name", in: content) {
                meta.name = value
            } else if let value = directiveValue("@mcp-description", in: content) ?? directiveValue("@mcp-desc", in: content) {
                meta.description = meta.description.map { $0 + " " + value } ?? value
            } else if let value = directiveValue("@mcp-kind", in: content) {
                let data = Data(("\"" + value + "\"").utf8)
                meta.kind = try JSONDecoder().decode(CustomToolKind.self, from: data)
            } else if let value = directiveValue("@mcp-timeout", in: content) {
                guard let seconds = Double(value) else {
                    throw NSError(domain: "CustomTools", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Invalid @mcp-timeout '\(value)'"])
                }
                meta.timeout = seconds
            } else if let value = directiveValue("@mcp-takes-document", in: content)
                        ?? directiveValue("@mcp-document", in: content) {
                switch value.lowercased() {
                case "true", "yes", "1": meta.takesDocument = true
                case "false", "no", "0": meta.takesDocument = false
                default:
                    throw NSError(domain: "CustomTools", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Invalid @mcp-takes-document '\(value)'"])
                }
            } else if let value = directiveValue("@mcp-param", in: content) {
                params.append(try parseParamDirective(value))
            }
        }

        if collectingJSON {
            throw NSError(domain: "CustomTools", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Unterminated @mcp JSON block (missing @mcp-end)"])
        }
        if !params.isEmpty {
            meta.parameters = params
        }
        return meta
    }

    private static func stripCommentPrefix(_ trimmed: String) -> String? {
        for prefix in ["//", "#", "*"] {
            if trimmed.hasPrefix(prefix) {
                return String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        if trimmed.hasPrefix("/*") {
            return String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private static func directiveValue(_ tag: String, in content: String) -> String? {
        guard content.hasPrefix(tag) else { return nil }
        let rest = content.dropFirst(tag.count)
        guard rest.isEmpty || rest.first?.isWhitespace == true || rest.first == ":" else { return nil }
        let dropped = rest.first == ":" ? rest.dropFirst() : rest
        return dropped.trimmingCharacters(in: .whitespaces)
    }

    /// Parses `<name>[:<type>[!][=<default>]] [<description>]`.
    static func parseParamDirective(_ spec: String) throws -> CustomToolParameter {
        let parts = spec.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
        guard let head = parts.first else {
            throw NSError(domain: "CustomTools", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Empty @mcp-param directive"])
        }
        let description = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : nil

        let headStr = String(head)
        let colonSplit = headStr.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let rawName = String(colonSplit[0])
        var required = false
        var name = rawName
        if name.hasSuffix("!") {
            required = true
            name.removeLast()
        }
        guard !name.isEmpty else {
            throw NSError(domain: "CustomTools", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Missing parameter name in '@mcp-param \(spec)'"])
        }

        guard colonSplit.count == 2 else {
            return CustomToolParameter(name: name, type: .string, description: description, required: required)
        }

        var typePart = String(colonSplit[1])
        var defaultStr: String?
        if let eqIdx = typePart.firstIndex(of: "=") {
            defaultStr = String(typePart[typePart.index(after: eqIdx)...])
            typePart = String(typePart[..<eqIdx])
        }
        if typePart.hasSuffix("!") {
            required = true
            typePart.removeLast()
        }

        var kind: CustomToolParameter.Kind = .string
        var options: [String]?
        if typePart.lowercased().hasPrefix("enum(") && typePart.hasSuffix(")") {
            let inner = typePart.dropFirst(5).dropLast()
            options = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            kind = .string
        } else {
            switch typePart.lowercased() {
            case "", "string", "str": kind = .string
            case "number", "float", "double": kind = .number
            case "integer", "int": kind = .integer
            case "boolean", "bool": kind = .boolean
            case "array": kind = .array
            case "object": kind = .object
            default:
                throw NSError(domain: "CustomTools", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Unknown parameter type '\(typePart)' for '\(name)'"])
            }
        }

        let defaultValue = defaultStr.map { parseDefaultValue($0, kind: kind) }
        return CustomToolParameter(name: name, type: kind, description: description,
                                   required: required, default: defaultValue, options: options)
    }

    private static func parseDefaultValue(_ raw: String, kind: CustomToolParameter.Kind) -> CustomJSONValue {
        switch kind {
        case .boolean:
            return .bool(raw.lowercased() == "true" || raw == "1")
        case .number, .integer:
            if let n = Double(raw) { return .number(n) }
            return .string(raw)
        case .array, .object:
            if let data = raw.data(using: .utf8),
               let parsed = try? JSONDecoder().decode(CustomJSONValue.self, from: data) {
                return parsed
            }
            return .string(raw)
        case .string:
            return .string(raw)
        }
    }
}

/// Output of running an external executable custom MCP tool.
public struct CustomToolExecutionResult: Equatable, Sendable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String
    public var timedOut: Bool

    public var succeeded: Bool { !timedOut && exitCode == 0 }

    /// Formats stdout, stderr, exit status, and timeouts consistently for both MCP and ⌘K UI.
    public func formattedOutput(toolName: String, timeout: Double) -> (succeeded: Bool, text: String) {
        if timedOut {
            return (false, "Custom tool '\(toolName)' timed out after \(Int(timeout))s.")
        }
        let out = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let err = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = [out, err.isEmpty ? "" : "stderr:\n\(err)"].filter { !$0.isEmpty }.joined(separator: "\n\n")
        if exitCode != 0 {
            return (false, combined.isEmpty ? "Script exited with status \(exitCode)." : combined)
        }
        return (true, combined.isEmpty ? "Completed (\(toolName))." : combined)
    }
}

/// Executes external script tools with diagram snapshot, CLI path, environment variables, and JSON stdin.
public enum CustomToolRunner {
    private static let maxOutputBytes = 1_048_576

    /// Finds the bundled `dottie-cli` or a local `dottie` binary for executable scripts to invoke via `$DOTTIE_CLI`.
    public static func locateDottieCLI() -> URL? {
        var candidates: [URL] = []
        let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers")
        candidates.append(helpers.appendingPathComponent("dottie-cli"))
        candidates.append(helpers.appendingPathComponent("dottie"))
        if let exePath = CommandLine.arguments.first, !exePath.isEmpty {
            let exeDir = URL(fileURLWithPath: exePath).resolvingSymlinksInPath().deletingLastPathComponent()
            candidates.append(exeDir.appendingPathComponent("dottie"))
            candidates.append(exeDir.appendingPathComponent("dottie-cli"))
        }
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for entry in pathEnv.split(separator: ":") where !entry.isEmpty {
                candidates.append(URL(fileURLWithPath: String(entry), isDirectory: true).appendingPathComponent("dottie"))
            }
        }
        candidates.append(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/dottie"))
        candidates.append(URL(fileURLWithPath: "/opt/homebrew/bin/dottie"))
        candidates.append(URL(fileURLWithPath: "/usr/local/bin/dottie"))
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Runs `tool.scriptURL` asynchronously, passing parameters on stdin (`JSON`) and via `DOTTIE_*` env vars.
    public static func runExecutable(
        _ tool: CustomToolDefinition,
        arguments: [String: CustomJSONValue],
        fileURL: URL? = nil,
        snapshotData: Data? = nil,
        pageName: String? = nil,
        dottieCLI: URL? = locateDottieCLI()
    ) async throws -> CustomToolExecutionResult {
        var snapshotURL: URL?
        if let snapshotData {
            let temp = FileManager.default.temporaryDirectory
                .appendingPathComponent("dottie-mcp-\(UUID().uuidString).dottie")
            try snapshotData.write(to: temp, options: .atomic)
            snapshotURL = temp
        }
        defer {
            if let snapshotURL { try? FileManager.default.removeItem(at: snapshotURL) }
        }

        let params = arguments.filter { $0.key != "path" && $0.key != "page" }
        var env = ProcessInfo.processInfo.environment
        env["DOTTIE_TOOL_NAME"] = tool.name
        if let fileURL { env["DOTTIE_FILE_PATH"] = fileURL.path }
        if let snapshotURL { env["DOTTIE_SNAPSHOT_PATH"] = snapshotURL.path }
        if let pageName, !pageName.isEmpty { env["DOTTIE_PAGE"] = pageName }
        if let dottieCLI { env["DOTTIE_CLI"] = dottieCLI.path }
        if let argsJSON = encodeJSONString(.object(arguments)) { env["DOTTIE_ARGS_JSON"] = argsJSON }
        if let paramsJSON = encodeJSONString(.object(params)) { env["DOTTIE_PARAMS_JSON"] = paramsJSON }

        for (key, value) in params {
            if let str = value.envString {
                env["DOTTIE_PARAM_\(envVarName(key))"] = str
            }
        }

        var payloadObj: [String: CustomJSONValue] = [
            "tool": .string(tool.name),
            "args": .object(arguments),
            "params": .object(params),
        ]
        if let fileURL { payloadObj["filePath"] = .string(fileURL.path) }
        if let snapshotURL { payloadObj["snapshotPath"] = .string(snapshotURL.path) }
        if let pageName, !pageName.isEmpty { payloadObj["page"] = .string(pageName) }
        let stdinData = (try? JSONEncoder().encode(CustomJSONValue.object(payloadObj))) ?? Data("{}".utf8)

        let environment = env
        let scriptURL = tool.scriptURL
        let timeout = tool.timeout
        let processHandle = LockedProcessHandle()

        try Task.checkCancellation()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let process = Process()
                        process.executableURL = scriptURL
                        process.currentDirectoryURL = scriptURL.deletingLastPathComponent()
                        process.environment = environment

                        let stdinPipe = Pipe()
                        let stdoutPipe = Pipe()
                        let stderrPipe = Pipe()
                        process.standardInput = stdinPipe
                        process.standardOutput = stdoutPipe
                        process.standardError = stderrPipe

                        let state = LockedProcessState()
                        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                            let chunk = handle.availableData
                            if chunk.isEmpty {
                                handle.readabilityHandler = nil
                            } else {
                                state.appendStdout(chunk, limit: maxOutputBytes)
                            }
                        }
                        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                            let chunk = handle.availableData
                            if chunk.isEmpty {
                                handle.readabilityHandler = nil
                            } else {
                                state.appendStderr(chunk, limit: maxOutputBytes)
                            }
                        }

                        guard processHandle.prepareToRun() else {
                            continuation.resume(throwing: CancellationError())
                            return
                        }
                        try process.run()
                        processHandle.attach(process)

                        DispatchQueue.global(qos: .userInitiated).async {
                            try? stdinPipe.fileHandleForWriting.write(contentsOf: stdinData)
                            try? stdinPipe.fileHandleForWriting.close()
                        }

                        let timer = DispatchSource.makeTimerSource(queue: .global())
                        timer.schedule(deadline: .now() + timeout)
                        timer.setEventHandler {
                            guard process.isRunning else { return }
                            state.markTimedOut()
                            processHandle.terminate(process)
                        }
                        timer.resume()

                        process.waitUntilExit()
                        timer.cancel()
                        processHandle.clear()

                        stdoutPipe.fileHandleForReading.readabilityHandler = nil
                        stderrPipe.fileHandleForReading.readabilityHandler = nil
                        let remOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                        if !remOut.isEmpty { state.appendStdout(remOut, limit: maxOutputBytes) }
                        let remErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                        if !remErr.isEmpty { state.appendStderr(remErr, limit: maxOutputBytes) }

                        if processHandle.isCancelled {
                            continuation.resume(throwing: CancellationError())
                        } else {
                            continuation.resume(returning: state.snapshotResult(exitCode: process.terminationStatus))
                        }
                    } catch {
                        processHandle.clear()
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            processHandle.cancel()
        }
    }

    private static func encodeJSONString(_ value: CustomJSONValue) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func envVarName(_ raw: String) -> String {
        raw.uppercased().map { ($0.isASCII && ($0.isLetter || $0.isNumber)) ? $0 : "_" }
            .reduce(into: "") { $0.append($1) }
    }
}

private final class LockedProcessHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func prepareToRun() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !cancelled
    }

    func attach(_ p: Process) {
        lock.lock()
        let shouldKill = cancelled
        process = shouldKill ? nil : p
        lock.unlock()
        if shouldKill { terminate(p) }
    }

    func clear() {
        lock.lock()
        process = nil
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let active = process
        process = nil
        lock.unlock()
        if let active { terminate(active) }
    }

    func terminate(_ p: Process) {
        guard p.isRunning else { return }
        p.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        }
    }
}

private final class LockedProcessState: @unchecked Sendable {
    private let lock = NSLock()
    private var stdout = Data()
    private var stderr = Data()
    private var timedOut = false

    func appendStdout(_ data: Data, limit: Int) {
        lock.lock()
        defer { lock.unlock() }
        if stdout.count < limit {
            stdout.append(data.prefix(limit - stdout.count))
        }
    }

    func appendStderr(_ data: Data, limit: Int) {
        lock.lock()
        defer { lock.unlock() }
        if stderr.count < limit {
            stderr.append(data.prefix(limit - stderr.count))
        }
    }

    func markTimedOut() {
        lock.lock()
        timedOut = true
        lock.unlock()
    }

    func snapshotResult(exitCode: Int32) -> CustomToolExecutionResult {
        lock.lock()
        defer { lock.unlock() }
        return CustomToolExecutionResult(
            exitCode: exitCode,
            stdout: String(decoding: stdout, as: UTF8.self),
            stderr: String(decoding: stderr, as: UTF8.self),
            timedOut: timedOut
        )
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
