import Foundation

/// A named numeric table on a page (`DottieDocument.data`, ADR 0009): column 0 is the lookup key (usually timeline
/// seconds), and the rest are named series that `series(table.col, x)`, `step(table.col, x)` and gauges read.
public struct DataTable: Codable, Equatable, Sendable {
    public var columns: [String]
    /// Sorted by column 0 on decode; each row has `columns.count` finite numbers.
    public var rows: [[Double]]

    public init(columns: [String], rows: [[Double]]) {
        self.columns = columns
        let n = columns.count
        self.rows = n == 0 ? [] : rows
            .filter { $0.count >= n && $0.prefix(n).allSatisfy(\.isFinite) }
            .map { Array($0.prefix(n)) }
            .sorted { $0[0] < $1[0] }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let cols = ((try? c.decodeIfPresent([String].self, forKey: .columns)) ?? nil) ?? []
        let raw = ((try? c.decodeIfPresent([[Double]].self, forKey: .rows)) ?? nil) ?? []
        self.init(columns: cols, rows: raw)
    }

    /// Linearly interpolated value of `column` at key `x` (clamped at ends), or nil when missing.
    public func series(_ column: String, at x: Double) -> Double? {
        guard x.isFinite, let col = columns.firstIndex(of: column), !rows.isEmpty else { return nil }
        if x <= rows[0][0] { return rows[0][col] }
        let last = rows.count - 1
        if x >= rows[last][0] { return rows[last][col] }
        var lo = 0, hi = last
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if rows[mid][0] <= x { lo = mid } else { hi = mid }
        }
        let x0 = rows[lo][0], x1 = rows[hi][0]
        if x1 == x0 { return rows[hi][col] }
        let f = (x - x0) / (x1 - x0)
        return rows[lo][col] + (rows[hi][col] - rows[lo][col]) * f
    }

    /// Step lookup: the value of `column` in the last row with `row[0] <= x` (clamped to the first row).
    public func step(_ column: String, at x: Double) -> Double? {
        guard x.isFinite, let col = columns.firstIndex(of: column), !rows.isEmpty else { return nil }
        if x <= rows[0][0] { return rows[0][col] }
        var lo = 0, hi = rows.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if rows[mid][0] <= x { lo = mid } else { hi = mid - 1 }
        }
        return rows[lo][col]
    }

    /// Parses simple numeric CSV (header row of column names, then numeric rows). Returns nil if empty or invalid.
    public static func parseCSV(_ text: String) -> DataTable? {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard let header = lines.first else { return nil }
        let columns = header.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard columns.count >= 2, columns.allSatisfy({ PageState.isName($0) }) else { return nil }
        var rows: [[Double]] = []
        for line in lines.dropFirst() {
            let parts = line.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == columns.count else { continue }
            let nums = parts.compactMap(Double.init)
            if nums.count == columns.count, nums.allSatisfy(\.isFinite) { rows.append(nums) }
        }
        guard !rows.isEmpty else { return nil }
        return DataTable(columns: columns, rows: rows)
    }

    /// Looks up `"table.column"` in `tables` at `x` (`step: true` for step lookup, false for linear interpolation).
    public static func lookup(_ ref: String, in tables: [String: DataTable]?, at x: Double, step: Bool = false) -> Double? {
        guard let tables, let dot = ref.firstIndex(of: ".") else { return nil }
        let table = String(ref[..<dot]), col = String(ref[ref.index(after: dot)...])
        guard let t = tables[table] else { return nil }
        return step ? t.step(col, at: x) : t.series(col, at: x)
    }
}

/// One transition of an element's autonomous state machine (`ElementStates`, ADR 0009).
public struct StateRule: Codable, Equatable, Sendable {
    /// Required current state name; nil matches any state.
    public var from: String?
    /// State name to transition into.
    public var to: String
    /// Condition (over variables, `time`, `series`, metrics and `state(...)`) that must hold; nil always holds.
    public var when: String?
    /// Seconds the element must have been in its current state before this rule can fire; nil is 0.
    public var after: Double?

    public init(from: String? = nil, to: String, when: String? = nil, after: Double? = nil) {
        self.from = from?.isEmpty == true ? nil : from
        self.to = to
        self.when = when?.isEmpty == true ? nil : when
        self.after = after.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        from = ((try? c.decodeIfPresent(String.self, forKey: .from)) ?? nil).flatMap { $0.isEmpty ? nil : $0 }
        to = ((try? c.decodeIfPresent(String.self, forKey: .to)) ?? nil) ?? ""
        when = ((try? c.decodeIfPresent(String.self, forKey: .when)) ?? nil).flatMap { $0.isEmpty ? nil : $0 }
        after = ((try? c.decodeIfPresent(Double.self, forKey: .after)) ?? nil).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }
}

/// Autonomous per-element state machine (`Element.states`, ADR 0009), stepped deterministically in `web/src/measure.ts`.
public struct ElementStates: Codable, Equatable, Sendable {
    public var initial: String
    public var rules: [StateRule]

    public init(initial: String, rules: [StateRule] = []) {
        self.initial = initial
        self.rules = rules
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        initial = ((try? c.decodeIfPresent(String.self, forKey: .initial)) ?? nil) ?? ""
        rules = ((try? c.decodeIfPresent([StateRule].self, forKey: .rules)) ?? nil) ?? []
    }
}

/// Repeats a prototype element from a page `data` table or a fixed `count` (ADR 0009).
/// Each copy gets a deterministic id, optional row/column/grid layout or expression-driven frame (`x`, `y`, `width`,
/// `height`, `opacity`), `{index}` + row column substitutions in its text, and optional `when` filter (e.g. `t <= time`).
public struct ElementRepeat: Codable, Equatable, Sendable {
    public enum Layout: String, Codable, Sendable, CaseIterable { case row, column, grid }
    public static let maxCopies = 200

    /// Name of a page `data` table (`DottieDocument.data`); nil uses `count`.
    public var data: String?
    /// Number of copies when `data` is nil (clamped to `0...maxCopies`).
    public var count: Int?
    /// Automatic layout when `x`/`y` expressions aren't given (`row`, `column`, `grid`).
    public var layout: Layout?
    /// Gap in points between copies in `row`/`column`/`grid` (nil is 16).
    public var gap: Double?
    /// Columns per row for `grid` layout (nil is 4).
    public var columns: Int?
    /// Expressions over the row's columns, `index`, `time` and page variables overriding each copy's frame.
    public var x: String?
    public var y: String?
    public var width: String?
    public var height: String?
    public var opacity: String?
    /// Per-copy condition (e.g. `t <= time`): a copy is drawn only while it holds.
    public var when: String?

    public init(data: String? = nil, count: Int? = nil, layout: Layout? = nil, gap: Double? = nil, columns: Int? = nil,
                x: String? = nil, y: String? = nil, width: String? = nil, height: String? = nil, opacity: String? = nil,
                when: String? = nil) {
        self.data = data?.isEmpty == true ? nil : data
        self.count = count.map { min(max($0, 0), Self.maxCopies) }
        self.layout = layout
        self.gap = gap.flatMap { $0.isFinite ? $0 : nil }
        self.columns = columns.map { max(1, $0) }
        self.x = x?.isEmpty == true ? nil : x
        self.y = y?.isEmpty == true ? nil : y
        self.width = width?.isEmpty == true ? nil : width
        self.height = height?.isEmpty == true ? nil : height
        self.opacity = opacity?.isEmpty == true ? nil : opacity
        self.when = when?.isEmpty == true ? nil : when
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func nonEmpty(_ k: CodingKeys) -> String? { ((try? c.decodeIfPresent(String.self, forKey: k)) ?? nil).flatMap { $0.isEmpty ? nil : $0 } }
        data = nonEmpty(.data)
        count = ((try? c.decodeIfPresent(Int.self, forKey: .count)) ?? nil).map { min(max($0, 0), Self.maxCopies) }
        layout = (try? c.decodeIfPresent(Layout.self, forKey: .layout)) ?? nil
        gap = ((try? c.decodeIfPresent(Double.self, forKey: .gap)) ?? nil).flatMap { $0.isFinite ? $0 : nil }
        columns = ((try? c.decodeIfPresent(Int.self, forKey: .columns)) ?? nil).map { max(1, $0) }
        x = nonEmpty(.x); y = nonEmpty(.y); width = nonEmpty(.width); height = nonEmpty(.height)
        opacity = nonEmpty(.opacity); when = nonEmpty(.when)
    }
}
