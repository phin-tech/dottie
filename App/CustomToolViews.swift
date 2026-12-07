import SwiftUI
import AppKit
import DottieKit

/// App-wide registry for user-supplied MCP tool scripts (`~/Library/Application Support/Dottie/MCPTools`),
/// shared by Settings ▸ MCP and the ⌘K Command Palette.
@MainActor
final class CustomToolHost: ObservableObject {
    static let shared = CustomToolHost()

    @Published private(set) var entries: [CustomToolDefinition] = []
    @Published private(set) var storeError: String?

    var availableTools: [CustomToolDefinition] { entries.filter(\.isAvailable) }

    private let registry = CustomToolRegistry()
    private var lastFingerprint: [String]?

    private init() {}

    /// Rescans only when the MCPTools directory contents or permissions changed.
    func reloadIfNeeded() {
        let fp = CustomToolRegistry.fingerprint()
        guard fp != lastFingerprint else { return }
        reload()
    }

    func reload() {
        storeError = nil
        lastFingerprint = CustomToolRegistry.fingerprint()
        registry.scan()
        entries = registry.entries
    }

    func setEnabled(_ id: String, _ on: Bool) {
        do {
            try CustomToolRegistry.setDisabled(id, !on)
            storeError = nil
        } catch {
            storeError = error.localizedDescription
        }
        reload()
    }

    func openFolder() {
        do {
            try CustomToolRegistry.prepareFolder()
            storeError = nil
        } catch {
            storeError = error.localizedDescription
        }
        NSWorkspace.shared.open(CustomToolRegistry.folder)
        reload()
    }
}

struct CustomToolRunOutput: Equatable, Sendable {
    var succeeded: Bool
    var text: String
}

/// Runs a `CustomToolDefinition` from the app UI (⌘K) against the active window's document.
enum AppCustomToolRunner {
    @MainActor
    static func run(
        _ tool: CustomToolDefinition,
        params: [String: CustomJSONValue],
        document: DrawingDocument,
        fileURL: URL?,
        selection: Set<UUID>,
        undoManager: UndoManager?
    ) async -> CustomToolRunOutput {
        switch tool.kind {
        case .script:
            let source: String
            do {
                source = try String(contentsOf: tool.scriptURL, encoding: .utf8)
            } catch {
                return CustomToolRunOutput(succeeded: false, text: "Could not read \(tool.id): \(error.localizedDescription)")
            }
            let paramsData = try? JSONEncoder().encode(CustomJSONValue.object(params))
            let paramsJSON = paramsData.flatMap { String(data: $0, encoding: .utf8) }
            let original = document.model
            let file = document.file
            let ids = Array(selection)

            let (edited, result) = await Task.detached(priority: .userInitiated) {
                var working = original
                let r = DottieScript.run(
                    source,
                    on: &working,
                    in: file,
                    selection: ids,
                    paramsJSON: paramsJSON,
                    timeLimit: tool.timeout
                )
                return (working, r)
            }.value

            if result.succeeded, edited != original {
                document.commit(edited, actionName: tool.name, undoManager: undoManager)
            }
            var lines = result.logs
            if let error = result.error {
                lines.append("Script error: \(error)")
                lines.append("Nothing was changed.")
                return CustomToolRunOutput(succeeded: false, text: lines.joined(separator: "\n"))
            }
            if let value = result.value { lines.append("→ \(value)") }
            lines.append(edited == original ? "No changes." : "Applied (\(result.operations) calls); undo with ⌘Z.")
            return CustomToolRunOutput(succeeded: true, text: lines.joined(separator: "\n"))

        case .executable:
            var args = params
            let pageName = document.page.name
            var snapshotData: Data?
            if tool.takesDocument {
                if args["path"] == nil { args["path"] = .string(fileURL?.path ?? "current") }
                if args["page"] == nil { args["page"] = .string(pageName) }
                snapshotData = try? document.file.encoded()
            }

            do {
                let res = try await CustomToolRunner.runExecutable(
                    tool,
                    arguments: args,
                    fileURL: fileURL,
                    snapshotData: snapshotData,
                    pageName: tool.takesDocument ? pageName : nil
                )
                if res.timedOut {
                    return CustomToolRunOutput(succeeded: false, text: "Timed out after \(Int(tool.timeout))s.")
                }
                let out = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                let err = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                let combined = [out, err.isEmpty ? "" : "stderr:\n\(err)"].filter { !$0.isEmpty }.joined(separator: "\n\n")
                if res.exitCode != 0 {
                    return CustomToolRunOutput(
                        succeeded: false,
                        text: combined.isEmpty ? "Exited with status \(res.exitCode)." : combined
                    )
                }
                return CustomToolRunOutput(succeeded: true, text: combined.isEmpty ? "Completed (\(tool.name))." : combined)
            } catch {
                return CustomToolRunOutput(succeeded: false, text: error.localizedDescription)
            }
        }
    }
}

/// Sheet presenting a custom MCP tool's parameter inputs (when declared) and execution output.
struct CustomToolSheet: View {
    let tool: CustomToolDefinition
    let runTool: ([String: CustomJSONValue]) async -> CustomToolRunOutput

    @Environment(\.dismiss) private var dismiss
    @State private var inputs: [String: ParamInput]
    @State private var running = false
    @State private var output: CustomToolRunOutput?
    @State private var validationError: String?
    @State private var copiedOutput = false
    @State private var runTask: Task<Void, Never>?

    private var params: [CustomToolParameter] { tool.effectiveParameters }

    init(tool: CustomToolDefinition, runTool: @escaping ([String: CustomJSONValue]) async -> CustomToolRunOutput) {
        self.tool = tool
        self.runTool = runTool
        var initial: [String: ParamInput] = [:]
        for p in tool.effectiveParameters {
            initial[p.name] = ParamInput.initial(for: p)
        }
        _inputs = State(initialValue: initial)
    }

    private var missingRequired: Bool {
        params.contains { param in
            guard param.required == true else { return false }
            let val = inputs[param.name] ?? .initial(for: param)
            return val.isEmptyRequired(for: param)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(tool.name)
                    .font(.headline.monospaced())
                Text(tool.kind == .script ? "JS" : "Shell")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                Spacer()
            }

            if !tool.description.isEmpty {
                Text(tool.description)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !params.isEmpty {
                Form {
                    ForEach(params, id: \.name) { param in
                        CustomToolParameterRow(param: param, input: binding(for: param))
                    }
                }
                .formStyle(.grouped)
                .fixedSize(horizontal: false, vertical: true)
            }

            if running {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Running \(tool.name)…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            if let validationError {
                Text(validationError)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            if let output {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label(
                            output.succeeded ? "Output" : "Failed",
                            systemImage: output.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(output.succeeded ? Color.green : Color.red)
                        Spacer()
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(output.text, forType: .string)
                            copiedOutput = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copiedOutput = false }
                        } label: {
                            Label(copiedOutput ? "Copied" : "Copy", systemImage: copiedOutput ? "checkmark" : "doc.on.doc")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                    }
                    ScrollView {
                        Text(output.text)
                            .font(.caption.monospaced())
                            .foregroundStyle(output.succeeded ? Color.primary : Color.red)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .frame(minHeight: 72, maxHeight: 180)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                }
            }

            HStack {
                Spacer()
                if output != nil && params.isEmpty {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                    Button("Run Again") { execute() }
                        .disabled(running)
                } else {
                    Button(output == nil ? "Cancel" : "Done") {
                        runTask?.cancel()
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)

                    Button(output == nil ? "Run" : "Run Again") { execute() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .disabled(running || missingRequired)
                }
            }
        }
        .padding(16)
        .frame(width: 460)
        .onAppear {
            if params.isEmpty && output == nil && !running {
                execute()
            }
        }
        .onDisappear {
            runTask?.cancel()
            runTask = nil
        }
    }

    private func binding(for param: CustomToolParameter) -> Binding<ParamInput> {
        Binding(
            get: { inputs[param.name] ?? .initial(for: param) },
            set: { inputs[param.name] = $0 }
        )
    }

    private func execute() {
        validationError = nil
        var encoded: [String: CustomJSONValue] = [:]
        for param in params {
            let input = inputs[param.name] ?? .initial(for: param)
            do {
                if let val = try input.jsonValue(for: param) {
                    encoded[param.name] = val
                }
            } catch {
                validationError = error.localizedDescription
                return
            }
        }

        running = true
        runTask?.cancel()
        runTask = Task {
            let res = await runTool(encoded)
            guard !Task.isCancelled else { return }
            output = res
            running = false
        }
    }
}

private enum ParamInput: Equatable {
    case text(String)
    case bool(Bool)
    case numberText(String)

    static func initial(for param: CustomToolParameter) -> ParamInput {
        switch param.type {
        case .boolean:
            if case .bool(let b)? = param.default { return .bool(b) }
            return .bool(false)
        case .number, .integer:
            if let def = param.default?.envString { return .numberText(def) }
            return .numberText("")
        case .array:
            if let def = param.default?.envString { return .text(def) }
            return .text(param.required == true ? "[]" : "")
        case .object:
            if let def = param.default?.envString { return .text(def) }
            return .text(param.required == true ? "{}" : "")
        case .string:
            if let options = param.options, !options.isEmpty {
                if case .string(let s)? = param.default, options.contains(s) { return .text(s) }
                return .text(param.required == true ? options[0] : "")
            }
            if case .string(let s)? = param.default { return .text(s) }
            return .text(param.default?.envString ?? "")
        }
    }

    func isEmptyRequired(for param: CustomToolParameter) -> Bool {
        switch self {
        case .bool: return false
        case .text(let s), .numberText(let s):
            return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    func jsonValue(for param: CustomToolParameter) throws -> CustomJSONValue? {
        switch self {
        case .bool(let b):
            return .bool(b)
        case .numberText(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                if param.required == true {
                    throw ParamError(message: "\(param.name) is required.")
                }
                return nil
            }
            guard let n = Double(trimmed), n.isFinite else {
                throw ParamError(message: "\(param.name) must be a valid number.")
            }
            if param.type == .integer && n != n.rounded() {
                throw ParamError(message: "\(param.name) must be a whole number.")
            }
            return .number(n)
        case .text(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if param.type == .array || param.type == .object {
                if trimmed.isEmpty {
                    if param.required == true {
                        throw ParamError(message: "\(param.name) is required.")
                    }
                    return nil
                }
                guard let data = trimmed.data(using: .utf8),
                      let parsed = try? JSONDecoder().decode(CustomJSONValue.self, from: data) else {
                    throw ParamError(message: "\(param.name) must be valid JSON.")
                }
                return parsed
            }
            if trimmed.isEmpty {
                if param.required == true {
                    throw ParamError(message: "\(param.name) is required.")
                }
                return nil
            }
            return .string(raw)
        }
    }

    struct ParamError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
}

private struct CustomToolParameterRow: View {
    let param: CustomToolParameter
    @Binding var input: ParamInput

    private var labelText: String {
        param.required == true ? "\(param.name) *" : param.name
    }

    private var textBinding: Binding<String> {
        Binding(
            get: { if case .text(let s) = input { return s }; return "" },
            set: { input = .text($0) }
        )
    }

    private var numberBinding: Binding<String> {
        Binding(
            get: { if case .numberText(let s) = input { return s }; return "" },
            set: { input = .numberText($0) }
        )
    }

    private var boolBinding: Binding<Bool> {
        Binding(
            get: { if case .bool(let b) = input { return b }; return false },
            set: { input = .bool($0) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch param.type {
            case .boolean:
                Toggle(labelText, isOn: boolBinding)
            case .number, .integer:
                LabeledContent(labelText) {
                    TextField(param.type == .integer ? "0" : "0.0", text: numberBinding)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 110)
                }
            case .array, .object:
                Text(labelText).font(.callout)
                TextEditor(text: textBinding)
                    .font(.caption.monospaced())
                    .frame(height: 64)
                    .padding(4)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            case .string:
                if let options = param.options, !options.isEmpty {
                    Picker(labelText, selection: textBinding) {
                        if param.required != true {
                            Text("Default").tag("")
                        }
                        ForEach(options, id: \.self) { option in
                            Text(option).tag(option)
                        }
                    }
                } else {
                    LabeledContent(labelText) {
                        TextField(param.required == true ? "Required" : "Optional", text: textBinding)
                            .multilineTextAlignment(.trailing)
                    }
                }
            }
            if let desc = param.description, !desc.isEmpty {
                Text(desc)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}
