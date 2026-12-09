import Foundation

/// One problem the TypeScript compiler found in a script.
public struct TypeDiagnostic: Sendable, Equatable, CustomStringConvertible {
    public var line: Int
    public var column: Int
    /// The TS error number, e.g. 2561.
    public var code: Int
    /// tsc's text; an overload error runs over several lines.
    public var message: String
    public var description: String { "line \(line), column \(column): \(message) (TS\(code))" }

    /// What kind of problem it is, so a summary can lead with the mistakes in dottie calls.
    public enum Category: Int, CaseIterable, Sendable {
        case unknownOption, wrongValue, unknownCall, other
        var label: String {
            switch self {
            case .unknownOption: "unknown option"
            case .wrongValue: "wrong value"
            case .unknownCall: "unknown call or property"
            case .other: "other"
            }
        }
    }

    public var category: Category {
        switch code {
        case 2353, 2561: .unknownOption
        case 2322, 2345, 2769, 2820, 2554, 2555: .wrongValue
        case 2339, 2551: .unknownCall
        default: .other
        }
    }

    /// A value from a list of mixed pairs: JavaScript types `[[c, 0], [d, 1]]` as (Element | number)[][].
    var isMixedList: Bool {
        code == 2345 && (message.contains("'number | Element'") || message.contains("'Element | number'"))
    }
}

/// What checking a script against `dottie.d.ts` found. `compiler` is tsc's version line, like "Version 7.0.2".
public struct TypeCheck: Sendable, Equatable {
    public var compiler: String
    public var diagnostics: [TypeDiagnostic]
}

/// Types for scripts: `dottie.d.ts` and a `tsconfig.json` that checks plain `.js` scripts against it, for an
/// editor or `tsc -p .`, and a check of one script with the user's own TypeScript compiler. Dottie doesn't
/// ship TypeScript (Settings ▸ Scripting can download it); with none, scripts run unchecked.
extension DottieScript {
    /// Suggested when a script fails and no compiler was found.
    public static let typeScriptHint = "Download TypeScript in Dottie's Settings ▸ Scripting (or install it: npm install -g "
        + "typescript, or brew install typescript) and run_script also checks scripts against dottie.d.ts, catching "
        + "misspelled options and values."

    /// For a folder of scripts: each `.js` file is its own module (so two scripts can both declare `const a`),
    /// checked with no DOM. modules/ is left out: libraries are `any`. ES2023 is what JavaScriptCore has on
    /// macOS 14, the oldest Dottie runs on. `strict` is off on purpose: TypeScript 7 turns it on by default, and for
    /// plain JavaScript that buries a misspelled option under implicit-any and possibly-undefined noise.
    public static let typeScriptConfig = """
    {
      "compilerOptions": {
        "target": "es2023",
        "strict": false,
        "lib": ["es2023"],
        "types": [],
        "allowJs": true,
        "checkJs": true,
        "noEmit": true,
        "moduleDetection": "force"
      },
      "include": ["*.js", "dottie.d.ts"]
    }

    """

    /// Writes `dottie.d.ts` (always, so it matches this version) and `tsconfig.json` (only if there is none,
    /// so one the user changed is kept) into `directory`. Returns the files it wrote.
    @discardableResult
    public static func writeTypes(to directory: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let types = directory.appendingPathComponent("dottie.d.ts")
        try Data(typeDefinitions.utf8).write(to: types, options: .atomic)
        let config = directory.appendingPathComponent("tsconfig.json")
        guard !FileManager.default.fileExists(atPath: config.path) else { return [types] }
        try Data(typeScriptConfig.utf8).write(to: config, options: .atomic)
        return [types, config]
    }

    // MARK: Checking

    /// Checks `source` with the TypeScript `findTypeScript` finds, as lines for a script's output: nil when
    /// there is no compiler, empty when the script checks cleanly. Problems are warnings; the script still runs.
    public static func typeCheckSummary(_ source: String) -> [String]? {
        guard let tsc = findTypeScript() else { return nil }
        do {
            let check = try typeCheck(source, compiler: tsc.url, version: tsc.version)
            let n = check.diagnostics.count
            guard n > 0 else { return [] }
            let version = check.compiler.replacingOccurrences(of: "Version ", with: "")
            // The ones that name a mistake in a dottie call come first, then the rest, each in line order.
            let sorted = check.diagnostics.enumerated().sorted {
                ($0.element.category.rawValue, $0.offset) < ($1.element.category.rawValue, $1.offset)
            }.map(\.element)
            var counts: [String] = []
            for c in TypeDiagnostic.Category.allCases {
                let k = sorted.filter { $0.category == c }.count
                if k > 0 { counts.append("\(k) \(c.label)") }
            }
            var lines = ["Type check (TypeScript \(version)): \(n) problem\(n == 1 ? "" : "s") (\(counts.joined(separator: ", "))), "
                + "see dottie.d.ts"]
            lines += sorted.map { "  " + $0.description.replacingOccurrences(of: "\n", with: "\n  ") }
            if sorted.contains(where: \.isMixedList) {
                lines.append("  A list like [[connector, 0], [connector, 1.5]] is typed as a list of (Element | number) lists. "
                    + "Mark it as pairs to check it: /** @type {[Element, number][]} */ const pairs = [...];")
            }
            return lines
        } catch {
            return ["Type check skipped: \((error as? OpsError)?.description ?? "\(error)")"]
        }
    }

    /// A `tsc` that is TypeScript's (its `--version` says "Version …"), with that line. DOTTIE_TSC names one
    /// explicitly; then comes the one Settings ▸ Scripting downloads (`TypeScriptDownload`), then PATH, then the
    /// places npm, Homebrew and bun install to, since an app launched from the Finder has a short PATH.
    public static func findTypeScript(environment: [String: String] = ProcessInfo.processInfo.environment,
                                      downloaded: URL = TypeScriptDownload.compiler()) -> (url: URL, version: String)? {
        var candidates: [URL] = []
        if let explicit = environment["DOTTIE_TSC"], !explicit.isEmpty { candidates.append(URL(fileURLWithPath: explicit)) }
        candidates.append(downloaded)
        for dir in searchPath(environment) { candidates.append(URL(fileURLWithPath: dir).appendingPathComponent("tsc")) }
        var seen = Set<String>()
        for url in candidates where seen.insert(url.path).inserted && FileManager.default.isExecutableFile(atPath: url.path) {
            if let version = compilerVersion(url, environment: environment) { return (url, version) }
        }
        return nil
    }

    /// Checks `source` as a script against `dottie.d.ts`. Top-level `return` (which scripts may use) is not
    /// reported. Throws if the compiler can't be run or prints something that isn't a diagnostic.
    public static func typeCheck(_ source: String, compiler: URL, version: String,
                                 environment: [String: String] = ProcessInfo.processInfo.environment,
                                 timeLimit: TimeInterval = 10) throws -> TypeCheck {
        var dir = FileManager.default.temporaryDirectory.appendingPathComponent("dottie-check-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // tsc prints paths relative to its working directory; /var is a link to /private/var.
        dir = dir.resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(typeDefinitions.utf8).write(to: dir.appendingPathComponent("dottie.d.ts"))
        try Data(source.utf8).write(to: dir.appendingPathComponent("script.js"))
        let config = typeScriptConfig.replacingOccurrences(of: #""include": ["*.js", "dottie.d.ts"]"#,
                                                           with: #""files": ["dottie.d.ts", "script.js"]"#)
        try Data(config.utf8).write(to: dir.appendingPathComponent("tsconfig.json"))

        let (status, output) = try runCompiler(compiler, ["-p", ".", "--pretty", "false"], in: dir,
                                               environment: environment, timeLimit: timeLimit)
        let diagnostics = parseDiagnostics(output, file: "script.js")
        if status != 0, diagnostics == nil {
            throw OpsError.invalid("tsc failed: " + String(output.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500)))
        }
        return TypeCheck(compiler: version, diagnostics: (diagnostics ?? []).filter { $0.code != 1108 })
    }

    /// tsc's `--pretty false` lines for `file`, or nil if the output has lines that are neither a diagnostic
    /// for it nor a continuation of one (a broken install, or an error in the config).
    static func parseDiagnostics(_ output: String, file: String) -> [TypeDiagnostic]? {
        let pattern = try! NSRegularExpression(pattern: #"^(.+)\((\d+),(\d+)\): error TS(\d+): (.*)$"#)
        var out: [TypeDiagnostic] = []
        var lastWasOurs = false
        for line in output.split(separator: "\n", omittingEmptySubsequences: true).map(String.init) {
            let ns = line as NSString
            if let m = pattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                lastWasOurs = (ns.substring(with: m.range(at: 1)) as NSString).lastPathComponent == file
                guard lastWasOurs else { continue }
                out.append(TypeDiagnostic(line: Int(ns.substring(with: m.range(at: 2)))!, column: Int(ns.substring(with: m.range(at: 3)))!,
                                          code: Int(ns.substring(with: m.range(at: 4)))!, message: ns.substring(with: m.range(at: 5))))
            } else if line.hasPrefix(" ") {
                if lastWasOurs { out[out.count - 1].message += "\n" + line }
            } else {
                return nil
            }
        }
        return out
    }

    private static func searchPath(_ environment: [String: String]) -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return (environment["PATH"] ?? "").split(separator: ":").map(String.init)
            + ["/opt/homebrew/bin", "/usr/local/bin", home + "/.bun/bin", home + "/.npm-global/bin",
               home + "/.volta/bin", home + "/.local/bin"]
    }

    /// Versions already asked for, by path and modification date, so a long-running MCP server asks once.
    nonisolated(unsafe) private static var knownVersions: [String: String] = [:]
    private static let knownVersionsLock = NSLock()

    private static func compilerVersion(_ url: URL, environment: [String: String]) -> String? {
        let modified = (try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)[.modificationDate]) as? Date
        let key = url.path + "@" + String(modified?.timeIntervalSince1970 ?? 0)
        if let known = knownVersionsLock.withLock({ knownVersions[key] }) { return known }
        guard let (status, output) = try? runCompiler(url, ["--version"], in: nil, environment: environment, timeLimit: 5),
              status == 0 else { return nil }
        let line = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("Version ") else { return nil }
        knownVersionsLock.withLock { knownVersions[key] = line }
        return line
    }

    /// Runs tsc with its own folder first on PATH, so an npm install's `#!/usr/bin/env node` finds the node
    /// it was installed with. Output goes to a file, so a long report can't fill a pipe and stall.
    private static func runCompiler(_ url: URL, _ arguments: [String], in dir: URL?, environment: [String: String],
                                    timeLimit: TimeInterval) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = url
        process.arguments = arguments
        var env = environment
        env["PATH"] = ([url.deletingLastPathComponent().path] + searchPath(environment)).joined(separator: ":")
        process.environment = env
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("dottie-tsc-\(UUID().uuidString).txt")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: log) }
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        process.standardOutput = handle
        process.standardError = handle
        process.standardInput = FileHandle.nullDevice
        if let dir { process.currentDirectoryURL = dir }
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        if done.wait(timeout: .now() + timeLimit) == .timedOut {
            process.terminate()
            done.wait()
            throw OpsError.invalid("tsc took longer than \(Int(timeLimit)) seconds")
        }
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        return (process.terminationStatus, text)
    }

    /// `dottie.d.ts`: the `dottie` object, `console` and `require`, as TypeScript declarations. ScriptTypesTests
    /// keeps it in step with the prelude and the model's enums.
    public static let typeDefinitions = #"""
    // Types for Dottie scripts: the `dottie` object, `console` and `require`. Scripts are plain JavaScript;
    // with this file next to them and a jsconfig.json that sets checkJs, editors and `tsc -p .` check them.
    // A top-level `return` (Dottie returns its value) is reported as error TS1108; run_script's check leaves
    // it out, and the last expression's value is returned too, so a script can end with that instead.

    declare namespace Dottie {
        /** An element id, or any element object a `dottie` call returned. */
        type Ref = string | { id: string };

        type ElementKind = "rectangle" | "ellipse" | "diamond" | "text" | "connector" | "freehand" | "path" | "note" | "image" | "symbol";
        type ShapeKind = "rectangle" | "ellipse" | "diamond" | "text" | "note";
        type FillStyle = "solid" | "hachure" | "crossHatch" | "grid";
        type Dash = "solid" | "dashed" | "dotted";
        type Arrowhead = "none" | "arrow" | "triangle" | "dot" | "bar";
        type FontWeight = "regular" | "medium" | "semibold" | "bold";
        type ShadowStyle = "none" | "subtle" | "card" | "lifted";
        type TextAlign = "left" | "center" | "right";
        type StylePreset = "modern" | "clean" | "sketchy";
        type Routing = "straight" | "curved" | "elbow";
        /** A side of a shape, where a connector can be pinned to its midpoint. */
        type Port = "top" | "right" | "bottom" | "left";
        type Direction = "TB" | "LR";
        /** Towards the next key. spring, bounce and elastic overshoot and settle; hold jumps at the next key. */
        type Ease = "linear" | "easeIn" | "easeOut" | "easeInOut" | "hold" | "spring" | "bounce" | "elastic";
        /** Enter: popIn…fadeIn. Exit: popOut…fadeOut. Emphasis: pulse, wiggle. Arrows take drawIn, fadeIn, fadeOut. */
        type TransitionName =
            | "popIn" | "growIn" | "wipeIn" | "dropIn" | "slideIn" | "drawIn" | "fadeIn"
            | "popOut" | "shrinkOut" | "wipeOut" | "fadeOut"
            | "pulse" | "wiggle";
        /** A hex color like "#ffcc00", or "#ffcc0080" with alpha, or a color of the page's palette by name ("accent",
         * "muted", "danger", "warning", "success", "info", or one of the page's own). A shape's fill, stroke or text
         * color given by name stays that palette color when the palette changes. */
        type Color = string;
        /** The page's theme and palette (`dottie.theme`). */
        interface ThemeInfo {
            /** A built-in's id, "custom" for the page's own, or "" for none. */
            theme: string;
            name?: string;
            background?: string;
            ink?: string;
            /** Optional look preset ("modern" | "clean" | "sketchy") applied to the page. */
            preset?: StylePreset;
            /** Element ids to scope `preset` to (omit for the whole page). */
            ids?: string[];
            palette: Record<string, string>;
        }
        interface ContainerOptions {
            title?: string;
            children?: Ref | Ref[];
            /** A container it goes in. */
            parent?: Ref;
            lanes?: "rows" | "columns";
            x?: number;
            y?: number;
            width?: number;
            height?: number;
            fill?: Color;
            stroke?: Color;
            sketchy?: boolean;
        }
        interface ThemeOptions {
            /** A built-in to use, "" for none, or where the page's own theme starts from when the others are given. */
            theme?: string;
            name?: string;
            background?: string;
            ink?: string;
            /** Optional look preset ("modern" | "clean" | "sketchy") applied to the page. */
            preset?: StylePreset;
            /** Element ids to scope `preset` to (omit for the whole page). */
            ids?: string[];
            /** Palette colors to set or add, name to hex; any of these makes the theme the page's own. */
            palette?: Record<string, string>;
        }
        /** How a symbol's copy plays its animation: over and over, once, standing still on its poster frame, or resting
         * at the start until clicked (in <dottie-player>). A button's copies ignore it. */
        type Playback = "loop" | "once" | "still" | "click";

        /** What clicking a shape does when the drawing plays on the web (HTML export, <dottie-player>). */
        interface Click {
            /** A scene's name (what dottie.scene returns): jump there and play on to the next one. */
            scene?: string;
            /** An http, https or mailto link, opened in a new tab. */
            url?: string;
            /** Page variables to give these values, without stopping or moving the animation. */
            /** Page variables to give values: true or false, a number, or an expression worked out from the state
             * before the click, like "count + 1" or "(stage + 1) % 3". */
            set?: Record<string, boolean | number | string>;
            /** Page variables to flip, after set. */
            toggle?: string | string[];
            /** A handler in the page's logic (dottie.logic) to run; where logic may not run, set and toggle stand in. */
            run?: string;
        }

        /** A condition on page variables, like "down", "east && !west" or "count >= 3 && stage % 2 == 0": names,
         * numbers, true and false, ! and -, * / %, + -, < <= > >= == !=, && and ||, parentheses, the functions min, max,
         * abs, floor, ceil, round and clamp, and metrics like load(workers) (in overrides). The element, and the
         * connectors attached to it, is drawn only while it holds. */
        type Condition = string;

        /** A change to an element while `when` holds; a field left out keeps the element's own. */
        interface Override {
            when: Condition;
            stroke?: Color;
            fill?: Color;
            textColor?: Color;
            /** Multiplies the element's opacity, 0...1. */
            opacity?: number;
            strokeWidth?: number;
            dash?: "solid" | "dashed" | "dotted";
            /** Replaces its text or label. */
            text?: string;
            /** For a packet (anything following connectors): connector id to the connector it takes instead, or
             * [from, to] pairs. */
            reroute?: Record<string, Ref> | [Ref, Ref][];
            /** Still drawn, but carries no flow traffic (dottie.flow): flows go round it. */
            offline?: boolean;
            /** A connector's cost for flow traffic meanwhile: a degraded link. */
            cost?: number;
            /** Its capacity and delay meanwhile: half the workers down, a slow step. */
            capacity?: number;
            delay?: number;
        }

        type Metric = "throughput" | "load" | "delay" | "backlog" | "depth" | "inFlight" | "transit" | "backup";
        type GaugeStyle = "number" | "bar" | "dial" | "slots" | "line" | "area";
        type FlowStyle = "packets" | "crowd";
        interface DataTableInput { columns: string[]; rows: number[][] }
        interface StateRule { from?: string; to: string; when?: Condition; after?: number }
        interface ElementStates { initial: string; rules: StateRule[] }
        interface ElementRepeat {
            data?: string; count?: number; layout?: "row" | "column" | "grid"; gap?: number; columns?: number;
            x?: string; y?: string; width?: string; height?: string; opacity?: string; when?: Condition;
        }

        /** The page's metrics in one frame (dottie.metrics): by element id and flow id. */
        interface Metrics {
            elements: Record<string, { throughput: number; load?: number; delay: number; backlog: number; depth: number; inFlight: number }>;
            flows: Record<string, { volume: number; placed: number; backlog: number; backup: number; transit?: number }>;
        }

        /** A flow as dottie.flow and dottie.flows return it, defaults filled in. */
        interface FlowInfo {
            id: string;
            from: string;
            to: string[];
            every: number;
            speed: number;
            size: number;
            color?: Color;
            when?: Condition;
            spread?: boolean;
            volume?: number;
            overrides?: { when: Condition; volume?: number }[];
        }

        /** One variable described at once (dottie.defineState): what changes while it is true, and which clicks change it. */
        interface StateSpec {
            /** Its starting value; default false. */
            initial?: boolean;
            /** Drawn only while it is false; connectors attached go with them. */
            hide?: Ref | Ref[];
            /** Drawn only while it is true. */
            show?: Ref | Ref[];
            /** Faded to dimOpacity (default 0.3) while it is true. */
            dim?: Ref | Ref[];
            /** Down while it is true: faded like dim, and carrying no flow traffic, so flows go round them. */
            down?: Ref | Ref[];
            dimOpacity?: number;
            /** Other changes while it is true: element id to look, or [element, look] pairs. */
            restyle?: Record<string, Omit<Override, "when" | "reroute">> | [Ref, Omit<Override, "when" | "reroute">][];
            /** While it is true, everything following the first connector follows the second: packets detour. */
            reroute?: Record<string, Ref> | [Ref, Ref][];
            /** Clicking these flips it, turns it on, turns it off. */
            toggledBy?: Ref | Ref[];
            turnedOnBy?: Ref | Ref[];
            turnedOffBy?: Ref | Ref[];
        }

        /** How a clickable shape looks under the pointer. */
        interface Hover {
            stroke?: Color;
            fill?: Color;
            /** 0-1. */
            opacity?: number;
        }

        interface Rect { x: number; y: number; width: number; height: number }
        interface Point { x: number; y: number }

        /** An element as calls return it. Units are canvas points, y down. */
        interface Element extends Rect {
            id: string;
            kind: ElementKind;
            /** The container it is in. */
            parent?: string;
            /** It is a container (dottie.container); `lanes` when it is a swimlane. */
            container?: boolean;
            lanes?: "rows" | "columns";
            /** Which of its colors are palette colors, by name. */
            named?: { fill?: string; stroke?: string; textColor?: string };
            stroke: Color;
            sketchy: boolean;
            strokeWidth: number;
            text?: string;
            /** With text: its size in points. */
            fontSize?: number;
            /** A shape's or connector's label color; absent follows `stroke`. */
            textColor?: Color;
            /** Absent for Helvetica Neue. */
            font?: string;
            /** Absent when the element has no fill. */
            fill?: Color;
            fillStyle?: FillStyle;
            gridSize?: number;
            dash?: Dash;
            /** Degrees. */
            rotation?: number;
            /** Id shared by grouped elements. */
            group?: string;
            /** The shape this one jumps to when its link badge is clicked. */
            link?: string;
            /** Where its link badge goes outside the drawing: a web address, or another drawing ("next.dottie#Login"). */
            url?: string;
            anchor?: string;
            layer?: string;
            routing?: Routing;
            /** Connectors: the bends the line runs through, and whether it hops the lines beneath it. */
            waypoints?: Point[];
            hops?: boolean;
            /** Elbow connectors: whether the line goes round the shapes in its way. */
            avoid?: boolean;
            /** Connectors: what a flow's traffic pays to take it, when not 1. */
            cost?: number;
            /** The most flow volume it carries, and a shape's delay in seconds (ADR 0003). */
            capacity?: number;
            delay?: number;
            queue?: boolean;
            /** A gauge: the metric it shows and of what. */
            gauge?: { metric: Metric; of: string; style: GaugeStyle; max?: number; warn?: number; alarm?: number; label?: string };
            /** Connectors: the shape at each end, when attached. */
            from?: string;
            to?: string;
            click?: Click;
            hover?: Hover;
            when?: Condition;
            /** A symbol's copy: the symbol's id, how it plays, and seconds into it at the page's start. */
            symbol?: string;
            playback?: Playback;
            offset?: number;
            /** A symbol's copy: its values for the symbol's params. */
            args?: Record<string, string>;
        }

        /** Look fields any shape or connector takes. */
        interface Look {
            fillStyle?: FillStyle;
            dash?: Dash;
            /** Cell size of a grid fill, 8-400. */
            gridSize?: number;
            /** 0.5-24. */
            strokeWidth?: number;
            /** How far sketchy lines bow, 0-3. */
            bowing?: number;
            /** Degrees. */
            rotation?: number;
            /** Connectors only. */
            startHead?: Arrowhead;
            /** Connectors only. */
            endHead?: Arrowhead;
            /** Connectors only: optional arrowhead drawn along the connector body. */
            midHead?: Arrowhead;
            /** Connectors only: arc-length fraction (0.05-0.95) where midHead sits; default 0.5. */
            midHeadPosition?: number;
            /** Corner radius in points for rectangles and elbow connector bends (0-200). */
            cornerRadius?: number;
            /** Text and label font weight. */
            fontWeight?: FontWeight;
            /** Text and label italic style. */
            italic?: boolean;
            /** Soft elevation shadow for shapes. */
            shadow?: ShadowStyle;
            /** When true, text and labels parse **bold**, *italic*, and [text](color) inline. */
            richText?: boolean;
            /** Extra tracking between characters in points (-4 to 24). */
            letterSpacing?: number;
            /** Horizontal alignment for text boxes and shape labels. */
            textAlign?: TextAlign;
            /** Connectors only: canvas points the line bends through, start to end; [] removes them. */
            waypoints?: Point[];
            /** Connectors only: a small hop where the line crosses a connector drawn beneath it. */
            hops?: boolean;
            /** Elbow connectors only: go round the shapes in the way instead of through them. dottie.connect turns it
             * on for elbows (dottie.build's edges are routed by its layout); false keeps the plain Z or L. */
            avoid?: boolean;
            /** Connectors only: what a flow's traffic pays to take this line, default 1; flows take the cheapest route. */
            cost?: number;
            /** The most flow volume it carries (a worker pool's throughput, a lane's); what doesn't fit takes the next
             * cheapest route or waits as backlog. null removes it (on update). */
            capacity?: number | null;
            /** Shapes only: seconds flow traffic stays inside when passing through. null removes it (on update). */
            delay?: number | null;
            /** Shapes only: a queue, where traffic that can't go on waits (the nearest one before whatever is full). */
            queue?: boolean;
            /** Caveat, Patrick Hand or Architects Daughter (handwriting, embedded in exports), an installed font
             * (named in exports, not embedded), or "" for Helvetica Neue. */
            font?: string;
            /** Text size in points, 4-200. */
            fontSize?: number;
            /** A shape's or connector's label color; "" follows the stroke again. Setting `stroke` with update
             * recolors the label too, as in Excalidraw. */
            textColor?: Color;
        }

        /** A shape an installed extension generates from parameters. */
        interface ExtensionShapeOptions extends ShapeOptions {
            /** The extension's id and the shape it provides. */
            extension: { id: string; shape: string };
            /** Values for the shape's parameters; ones left out take their defaults. */
            params?: Record<string, number | boolean | string>;
        }
        interface ShapeOptions extends Look {
            x?: number;
            y?: number;
            /** Give both width and height, or neither for a size that fits the text. */
            width?: number;
            height?: number;
            /** A note's text is GitHub Flavored Markdown. */
            text?: string;
            fill?: Color;
            stroke?: Color;
            /** true: hand-drawn, false: clean. */
            sketchy?: boolean;
            /** A hidden label for finding and linking to the element; never drawn. */
            anchor?: string;
            /** Drawn only while this holds. */
            when?: Condition;
            /** The container it goes in. */
            parent?: Ref;
        }

        interface ConnectOptions extends Look {
            routing?: Routing;
            /** Default true. */
            arrow?: boolean;
            label?: string;
            /** The line's color; its label follows it unless textColor is set. */
            stroke?: Color;
            sketchy?: boolean;
            /** Pins the start: a side, or the index of one of an extension shape's connection points. Default: follows the edge. */
            fromPort?: Port | number;
            /** Pins the end, like fromPort. */
            toPort?: Port | number;
            /** Drawn only while this holds (and while both its shapes are). */
            when?: Condition;
        }

        interface Changes extends Look {
            /** Puts it in a container, or takes it out with null. */
            parent?: Ref | null;
            text?: string;
            x?: number;
            y?: number;
            width?: number;
            height?: number;
            fill?: Color;
            stroke?: Color;
            sketchy?: boolean;
            routing?: Routing;
            /** Another shape, on this page or another (see dottie.pages()); null removes the link. */
            link?: Ref | null;
            /** An http, https or mailto link, or another drawing as a path relative to this one, with an optional
             * "#anchor" (or page name) to open it at; null removes it. Setting it clears `link`, and the other way round. */
            url?: string | null;
            /** "" removes it. */
            anchor?: string;
            /** What clicking it does on the web; null removes it. */
            click?: Click | null;
            /** Drawn only while this holds; "" or null removes it. */
            when?: Condition | null;
            /** Changes while conditions hold, in order, replacing the ones it had; null removes them. */
            overrides?: Override[] | null;
            /** Its look under the pointer when clickable; null removes it. Not for a symbol's copies: draw a button's over state. */
            hover?: Hover | null;
            /** A symbol's copy only. */
            playback?: Playback;
            /** A symbol's copy only: seconds into the symbol's animation at the page's start. */
            offset?: number;
            /** A symbol's copy only: its values for the symbol's params, replacing the ones it had. */
            args?: Record<string, string | number> | null;
        }

        interface BuildNode {
            /** Your name for the node, used by edges and in the returned map. */
            key: string;
            text?: string;
            kind?: ShapeKind;
            fill?: Color;
            width?: number;
            height?: number;
        }

        /** Look fields (dash, strokeWidth, endHead, …) style the connector as it is made. */
        interface BuildEdge extends Look {
            /** Node keys. */
            from: string;
            to: string;
            routing?: Routing;
            arrow?: boolean;
            label?: string;
        }

        interface StencilInfo { library: string; name: string; tags: string[]; width: number; height: number }

        interface PageInfo {
            id: string;
            name: string;
            /** The page the script edits. */
            current: boolean;
            shapes: { id: string; kind: ElementKind; text?: string; anchor?: string }[];
        }

        interface TimelineOptions {
            /** 1-60. */
            fps?: number;
            /** Seconds. */
            duration?: number;
            /** Reseed sketchy lines every n frames; 0 turns it off. */
            boil?: number;
            /** Boil a shape only while it moves. */
            settle?: boolean;
            /** The second exports and previews show; null for the end. */
            poster?: number | null;
        }

        interface TimelineInfo { fps: number; duration: number; boil: number; settle: boolean; frames: number; poster?: number }

        /** Each property tweens between the keys that set it. */
        interface KeyProps {
            x?: number;
            y?: number;
            width?: number;
            height?: number;
            /** Degrees. */
            rotation?: number;
            strokeWidth?: number;
            stroke?: Color;
            fill?: Color;
            /** Switches at the key: a lone visible: true key is where the element appears. */
            visible?: boolean;
            /** 0-1: draws the stroke on; fill and text follow once it is complete. */
            reveal?: number;
            /** 0-1. */
            opacity?: number;
            ease?: Ease;
        }

        type LayoutMode = "layered" | "tidy" | "grid" | "row" | "column" | "comparison" | "radial";
        type CritiqueProfile = "general" | "flowchart" | "architecture";
        type FixAction = "fit_text" | "deoverlap" | "increase_spacing" | "avoid_obstacles" | "enable_hops" | "snap_align" | "rebind" | "reconcile_containers" | "fix_contrast";
        type ArrangeOp = "align_left" | "align_center_x" | "align_right" | "align_top" | "align_center_y" | "align_bottom" | "distribute_horizontal" | "distribute_vertical" | "match_width" | "match_height" | "match_size" | "fit_text" | "reroute";

        interface CritiqueFinding {
            id: string;
            kind: string;
            severity: "error" | "warning" | "suggestion";
            message: string;
            elements: string[];
            region: Rect;
            measured?: number;
            recommended?: number;
            fix?: FixAction;
        }

        interface CritiqueSummary {
            errors: number;
            warnings: number;
            suggestions: number;
            fixable: number;
            elementCount: number;
            connectorCount: number;
        }

        interface CritiqueReport {
            profile: CritiqueProfile;
            summary: CritiqueSummary;
            findings: CritiqueFinding[];
            stateWarnings: string[];
        }

        interface FixLayoutResult {
            applied: string[];
            changedElements: string[];
            before: CritiqueSummary;
            after: CritiqueSummary;
            remaining: CritiqueFinding[];
        }

        interface API {
            /** Every element on the page, optionally filtered (text and anchor match case-insensitive substrings). */
            elements(filter?: { kind?: ElementKind; text?: string; anchor?: string }): Element[];
            get(id: Ref): Element;
            /** Ids selected in the app; empty when an agent runs the script. */
            readonly selection: string[];
            /** Arguments passed when running as a custom MCP tool script; `{}` otherwise. */
            readonly params: Record<string, unknown>;
            /** Every page in order. The script edits only the current one. */
            pages(): PageInfo[];
            /** The extent of all content. */
            bounds(): Rect;
            stencils(filter?: { query?: string; library?: string }): StencilInfo[];

            shape(options: ShapeOptions & { kind: ShapeKind }): Element;
            shape(options: ExtensionShapeOptions): Element;
            rect(options: ShapeOptions): Element;
            ellipse(options: ShapeOptions): Element;
            diamond(options: ShapeOptions): Element;
            text(options: ShapeOptions): Element;
            /** A sticky note: Markdown text from the top left; the fill defaults to yellow. */
            note(options: ShapeOptions): Element;
            connect(from: Ref, to: Ref, options?: ConnectOptions): Element;
            /** Places a stencil item with its top-left corner at x, y; its elements are grouped. */
            stencil(options: { name: string; x?: number; y?: number; library?: string; scale?: number; keepOriginalColors?: boolean; sketchy?: boolean }): { ids: string[]; width: number; height: number };
            /** Lays nodes out below existing content and connects them. Returns node key → element id. */
            /** Lays nodes and edges out below what's there; returns node key (and cluster key) to element id. Clusters
             * are containers the nodes are laid out in, each as one block. */
            build(options: { nodes: BuildNode[]; edges?: BuildEdge[]; direction?: Direction; sketchy?: boolean; font?: string;
                clusters?: { key: string; title?: string; nodes?: string[]; parent?: string; lanes?: "rows" | "columns" }[] }): Record<string, string>;

            update(id: Ref, changes: Changes): Element;
            /** Deletes and returns how many; connectors on a deleted shape stay as free arrows. */
            remove(ids: Ref | Ref[]): number;
            /** Re-arranges shapes using layered (container-aware), tidy, grid, row, column, comparison, or radial layout. */
            layout(options?: { mode?: LayoutMode; direction?: Direction; rankGap?: number; nodeGap?: number; ids?: Ref[]; containerId?: Ref; columns?: number; fitText?: boolean }): void;
            /** Deterministic preflight critique of layout, typography, routing, contrast, and container hygiene. */
            checkLayout(options?: { profile?: CritiqueProfile; limit?: number }): CritiqueReport;
            /** Deterministically fixes selected findings or fix categories with minimal displacement. */
            fixLayout(options?: { profile?: CritiqueProfile; findings?: string[]; fixes?: FixAction[] }): FixLayoutResult;
            /** Surgical layout polish: align, distribute, match size, fit text, or reroute connectors. Returns updated ids. */
            arrange(op: ArrangeOp, ids?: Ref[], options?: { gap?: number }): string[];

            /** Sets the current page's timeline and returns it. */
            timeline(options?: TimelineOptions): TimelineInfo;
            /** A keyframe at t seconds. Connectors follow their shapes; key only their visible, reveal and opacity. */
            key(id: Ref, t: number, props: KeyProps): void;
            /** Starts each element stagger seconds (default 0.15) after the last; returns how many it animated. */
            transition(ids: Ref[], name: TransitionName, t: number, options?: { duration?: number; stagger?: number }): number;
            /** Canned keys from t. repeat: true plays it forever, a number that many times in all. */
            transition(id: Ref, name: TransitionName, t: number, options?: { duration?: number; repeat?: boolean | number }): void;
            /** Keep it boiling while still (true), never boil it (false), or follow the timeline (null). */
            boil(id: Ref, on: boolean | null): void;
            /** Turns shapes, the arrows between them and their keys into a symbol, put back as one copy where they were.
             * Its animation is as long as the page timeline when made. params: names copies fill in, with defaults;
             * {{name}} in the symbol's text shows each copy's value. */
            symbol(ids: Ref | Ref[], options?: { name?: string; button?: boolean; params?: Record<string, string | number> }): { symbol: string; instance: Element };
            /** Another copy of a symbol (its id or name), its top-left at x, y; one of width or height keeps its shape. */
            place(symbol: string | { symbol: string } | { id: string }, options: { x?: number; y?: number; width?: number; height?: number; playback?: Playback; offset?: number; args?: Record<string, string | number> }): Element;
            /** The page's symbols. */
            symbols(): { id: string; name: string; width: number; height: number; duration: number; instances: number; params?: Record<string, string> }[];
            /** Replaces a symbol's copy with plain copies of its shapes; returns their ids. */
            breakApart(id: Ref): string[];
            /** Keynote-style Magic Move into another page (its name, number or id) from t (default the end). */
            magicMove(page: string | number | { id: string }, options?: { t?: number; duration?: number; ease?: Ease }): { moved: number; entering: number; leaving: number };
            /** Marching ants at speed points per second (default 40, negative runs backwards); null stops them. */
            march(id: Ref, speed?: { speed?: number } | number | null): void;
            /** Plays the element's keys from start to end again, count times in all (default forever). */
            repeat(id: Ref, start: number, end: number, count?: number): void;
            /** Where exports look from t on: a rectangle, an element, or elements to frame (padding default 40). */
            camera(t: number, view: Rect | Ref | Ref[], options?: { ease?: Ease; padding?: number }): Rect;
            /** Removes the camera. */
            camera(t: null): void;
            /** A scene marker: the HTML player stops at each, unless loop makes it a looping scene that plays round
             * until something leaves it. Optional `caption` ({caption} in text) and `focus` (dim everything else). */
            scene(t: number, name?: string, options?: { loop?: boolean; caption?: string; focus?: Ref | Ref[] }): string;
            scene(t: number, options: { loop?: boolean; caption?: string; focus?: Ref | Ref[] }): string;
            /** Attaches a named numeric data table ({columns, rows} or CSV string) to the page, read by series(table.col),
             * step(table.col) and gauges (ADR 0009); null removes it; no args returns the page's tables. */
            data(): Record<string, DataTableInput>;
            data(name: string, table: DataTableInput | string | null): { columns: string[]; rows: number } | null;
            /** Sets an element's autonomous state machine (ADR 0009), read by state(name), state(target, name) and {state};
             * null removes it. */
            states(target: Ref, spec: ElementStates | null): Element | null;
            /** Repeats a prototype shape from a page data table or fixed count (ADR 0009), arranged in row/column/grid
             * or by expressions over row columns, `index` and `time`; null removes it. */
            repeatShape(target: Ref, spec: ElementRepeat | null): Element | null;
            /** Makes a scene (named by its name or its time) loop, or with false stop as usual. */
            loopScene(scene: string | number, loop?: boolean): void;
            /** A page variable and its starting value (default false); null removes it. Returns every variable. */
            variable(name: string, value?: boolean | number | null): Record<string, boolean | number>;
            /** The page's variables and their starting values. */
            variables(): Record<string, boolean | number>;
            /** The page's theme and palette; with options, sets them first. Changing a palette color recolors every
             * shape whose color was given by that name. */
            theme(options?: ThemeOptions): ThemeInfo;
            /** The page's click logic (ADR 0007), and the handlers it defines; with source, sets it first ("" or null
             * removes it). A handler gets (state, click) and returns new variable values; clicks name it with
             * click: {run}. It runs only on clicks, sealed (no page, network, timers, clock or randomness), and only
             * where allowed; elsewhere a click does its own set and toggle. */
            logic(source?: string | null): { logic: string; handlers: string[] };
            /** A container: a titled box holding `children` (shapes or other containers), which fits round them and
             * moves them when it moves; connectors bind to it like any shape. With `lanes` it is a swimlane, whose
             * children should be containers (its lanes), stacked as rows or columns. Without children, give x, y,
             * width and height, and it keeps that size. */
            container(options?: ContainerOptions): Element;
            /** Writes one variable's whole story: its starting value, the conditions on what it hides and shows, overrides
             * on what it dims, restyles and reroutes, and the clicks that change it. Running it again changes nothing
             * more. Returns a summary. */
            defineState(name: string, spec: StateSpec): string;
            /** Traffic from a shape to the first of `to` (preferred first) it can reach over the connectors drawn, routed
             * afresh each frame, so a state that hides a shape or connector sends it round. Gives the page a timeline if
             * it has none and rounds `every` so it loops. With `id`, changes that flow. */
            flow(from: Ref, to: Ref | Ref[], options?: { every?: number; speed?: number; color?: Color; size?: number; when?: Condition;
                /** While the first destination is down, deal packets across every other one that can be reached. */
                spread?: boolean;
                /** How much it carries, in the page's own unit (default 1); the biggest flow draws a packet every `every`.
                 * A string is an expression of variables and `time` (the timeline's seconds), worked out each frame: a
                 * ramp like "clamp((time - 15) * 180, 0, 3400)". */
                volume?: number | string;
                /** Its volume, or destinations, while a condition on variables (or `time`) holds, the last that holds
                 * winning: a spike, or a router sending it elsewhere. Its queue drains to where it goes now. */
                overrides?: { when: Condition; volume?: number | string; to?: Ref | Ref[] }[];
                /** How traffic is drawn: "packets" (default) or "crowd" (dense jittered marks batched into one path). */
                style?: FlowStyle;
                /** Lateral ribbon spread in points for "crowd" flows (default 18). */
                width?: number;
                id?: Ref }): FlowInfo;
            /** A gauge showing a metric of an element or flow — or a data series (`{series: "table.col"}`) — as a
             * number, bar, dial, slots, line or area chart (ADRs 0003, 0009). */
            gauge(target: Ref, options: { metric: Metric; x?: number; y?: number; near?: "right" | "left" | "above" | "below"; width?: number; height?: number; style?: GaugeStyle;
                max?: number; warn?: number; alarm?: number; label?: string }): Element;
            gauge(options: { series: string; x?: number; y?: number; width?: number; height?: number; style?: GaugeStyle;
                max?: number; warn?: number; alarm?: number; label?: string }): Element;
            /** Each element turns `color` (default red) while its own `metric` (default load) is at or past `at` (default 1).
             * Returns the condition it wrote. */
            alarm(elements: Ref | Ref[], options?: { metric?: Metric; at?: number; color?: Color }): string;
            /** A labelled dashed frame behind the elements: a region, an account, a VPC. */
            group(elements: Ref | Ref[], options: { label: string; padding?: number; color?: Color }): { frame: Element; label: Element };
            /** Adds an override, keeping the element's others: merged into the one with the same `when`, else appended.
             * (`update` with `overrides` replaces the list.) */
            addOverride(target: Ref, override: Override): Element;
            /** The page's metrics at a time (default 0) and state (default the starting values). */
            metrics(options?: { at?: number; state?: Record<string, boolean | number>; since?: number }): Metrics;
            /** The page's flows. */
            flows(): FlowInfo[];
            /** Removes a flow; returns whether there was one. */
            removeFlow(flow: Ref): boolean;
            /** A clean button whose click (on the web) flips `toggles` or sets `sets`; it looks pressed (filled, and
             * `onText` as its label) while on. Variables it names are added, starting false. */
            button(options: { text: string; x?: number; y?: number; after?: Ref; width?: number; height?: number; toggles?: string;
                sets?: Record<string, boolean | number | string>; onText?: string; color?: Color }): Element;
            /** Buttons of which exactly one is on: one variable per option (`<name>_<option>`), each click setting its own
             * true and the others false. `initial` (default the first) starts on. Each button comes with its variable. */
            choice(name: string, options: string[], o?: { x?: number; y?: number; after?: Ref; direction?: "row" | "column";
                initial?: string; color?: Color }): (Element & { variable: string })[];
            /** A button that sets every variable back to its starting value; with `id`, updates that button instead
             * (run it again after adding variables). */
            resetButton(o?: { x?: number; y?: number; after?: Ref; text?: string; id?: Ref; color?: Color }): Element;
            /** One row per flow: a swatch in its color and a label; clicking it hides or shows the flow (variable
             * `show_<n>`, starting true, joined onto its when). `labels`: flow to text. */
            legend(o?: { x?: number; y?: number; labels?: Record<string, string> | [Ref, string][] }): { swatch: Element; label: Element }[];
            /** Renames a scene (named by its name or its time); clicks that play it follow the new name. */
            renameScene(scene: string | number, name: string): void;
            /** Moves a scene (named by its name or its time) to t seconds. */
            moveScene(scene: string | number, t: number): void;
            /** Removes a scene (named by its name or its time). */
            removeScene(scene: string | number): void;
            /** The element's center travels along path (a connector's route or a shape's outline) from t. */
            follow(id: Ref, path: Ref, t: number, options?: { duration?: number; ease?: Ease; reverse?: boolean; orient?: boolean; laps?: number }): void;
            /** A dot, or a pill with a label, that runs along the connector; returns it. */
            packet(connector: Ref, t: number, options?: { duration?: number; color?: Color; size?: number; label?: string; when?: Condition }): Element;
            /** Reveals every shape in connector order. */
            animateBuild(options?: { transition?: TransitionName; start?: number; stagger?: number; packets?: boolean; drawArrows?: boolean; travel?: number }): void;
        }
    }

    /** Edits the document the script runs on. Edits apply only if the script finishes without throwing. */
    declare const dottie: Dottie.API;

    declare const console: {
        log(...values: unknown[]): void;
        info(...values: unknown[]): void;
        warn(...values: unknown[]): void;
        error(...values: unknown[]): void;
    };

    /** Loads a CommonJS module from the modules folder, or a bundled one (lodash, d3-array, d3-color, d3-hierarchy, dagre, dayjs). */
    declare function require(name: string): any;
    /** Modules have no types: whatever require() returns is `any`. */
    declare module "*";

    /** Accepted so libraries load, but timers never fire: scripts are synchronous. */
    declare function setTimeout(callback: (...args: any[]) => void, ms?: number, ...args: any[]): number;
    declare function setInterval(callback: (...args: any[]) => void, ms?: number, ...args: any[]): number;
    declare function clearTimeout(id?: number): void;
    declare function clearInterval(id?: number): void;
    declare const performance: { now(): number };

    """#
}
