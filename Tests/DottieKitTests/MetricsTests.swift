import XCTest
@testable import DottieKit

/// Volume, capacity, delay, metrics, conditions on metrics and gauges (ADR 0003), on a queue in front of workers.
final class MetricsTests: XCTestCase {
    /// api → queue → workers, and queue → spare.
    private func page() -> (DottieDocument, api: UUID, queue: UUID, workers: UUID, spare: UUID) {
        var doc = DottieDocument()
        let layer = doc.layers[0].id
        func box(_ x: Double, _ y: Double, _ t: String) -> Element {
            var e = Element(kind: .rectangle, frame: CGRect(x: x, y: y, width: 80, height: 50), layerID: layer, text: t)
            e.anchor = t
            return e
        }
        let api = box(0, 100, "api"), queue = box(200, 100, "queue"), workers = box(400, 0, "workers"), spare = box(400, 200, "spare")
        func line(_ a: Element, _ b: Element) -> Element {
            Element(kind: .connector, frame: .zero, layerID: layer, connector: ConnectorData(start: .bound(a.id), end: .bound(b.id)))
        }
        doc.elements = [api, queue, workers, spare, line(api, queue), line(queue, workers), line(queue, spare)]
        return (doc, api.id, queue.id, workers.id, spare.id)
    }

    private func set(_ doc: inout DottieDocument, _ id: UUID, _ change: (inout Element) -> Void) {
        change(&doc.elements[doc.elements.firstIndex { $0.id == id }!])
    }

    func testWhatDoesNotFitIsBacklogInFrontOfTheBottleneck() throws {
        var (doc, api, queue, workers, _) = page()
        set(&doc, workers) { $0.capacity = 2 }
        let flow = try DiagramOps.addFlow(&doc, from: api, to: [workers], volume: 3)
        let m = doc.metrics(at: 1)
        XCTAssertEqual(m.flows[flow.id]?.placed, 2)
        XCTAssertEqual(m.flows[flow.id]?.backlog, 1)
        XCTAssertEqual(m.elements[queue]?.backlog, 1, "it waits in the queue, in front of the full workers")
        XCTAssertEqual(m.elements[workers]?.load, 1)
        XCTAssertEqual(m.elements[api]?.throughput, 3)   // the 1 that waits still comes through the API to the queue
        // Backlog piles above the queue.
        let frame = doc.posed(at: 1)
        let piled = frame.elements.filter { $0.kind == .ellipse && $0.frame.maxY < 100 && $0.frame.minX >= 200 && $0.frame.maxX < 290 }
        XCTAssertEqual(piled.count, 1)   // a third of a packet every 0.5s, for 1s
        // It grows while the state holds, and depth counts what has piled up.
        let later = doc.posed(at: 1, state: .initial, since: 4).elements.filter { $0.kind == .ellipse && $0.frame.maxY < 100 && $0.frame.minX >= 200 && $0.frame.maxX < 290 }
        XCTAssertEqual(later.count, 3)
        XCTAssertEqual(try XCTUnwrap(doc.metrics(at: 1, since: 4).elements[queue]?.depth), 4, accuracy: 1e-9)
    }

    func testAQueueDrainsAtTheRoomLeftOnceTheSpikeEnds() throws {
        var (doc, api, queue, workers, _) = page()
        set(&doc, workers) { $0.capacity = 2 }
        try DiagramOps.addFlow(&doc, from: api, to: [workers], volume: 1)
        let spike = try DiagramOps.addFlow(&doc, from: api, to: [workers], when: "spike", volume: 2)
        try doc.setVariable("spike", to: false)
        // In the spike, 1 a second more than the workers take piles up in the queue: 4 after 4s.
        let during = doc.metrics(at: 1, state: .values(["spike": true]), since: 4)
        XCTAssertEqual(try XCTUnwrap(during.carry[DottieDocument.queueKey(shape: queue, flow: spike.id)]), 4, accuracy: 1e-9)
        // After it, the workers have 1 a second of room, so the queue drains at 1 a second, keeping them busy.
        let after = doc.metrics(at: 1, state: .values(["spike": false]), since: 2, carried: during.carry)
        XCTAssertEqual(try XCTUnwrap(after.elements[queue]?.depth), 2, accuracy: 1e-9)
        XCTAssertEqual(after.elements[workers]?.load, 1)
        let empty = doc.metrics(at: 1, state: .values(["spike": false]), since: 5, carried: during.carry)
        XCTAssertEqual(empty.elements[queue]?.depth, 0)
        XCTAssertEqual(empty.elements[workers]?.load, 0.5)
        // The drained messages leave as packets of the spike's flow, though it no longer runs.
        let prefix = String(spike.id.uuidString.prefix(24))
        let drained = doc.posed(at: 1, state: .values(["spike": false]), since: 2, carried: during.carry).elements
            .filter { $0.id.uuidString.hasPrefix(prefix) }
        XCTAssertGreaterThan(drained.count, 2)
        // A simulation carries the queue across the click itself.
        var sim = try Simulation(doc)
        _ = try? sim.click(workers.uuidString)   // no click there: nothing changes
        XCTAssertTrue(sim.carried.isEmpty)
    }

    func testAQueueDrainsThroughTheOverflowToo() throws {
        var (doc, api, queue, workers, spare) = page()
        set(&doc, workers) { $0.capacity = 2 }
        set(&doc, spare) { $0.capacity = 3 }
        try DiagramOps.addFlow(&doc, from: api, to: [workers, spare], volume: 1)
        let spike = try DiagramOps.addFlow(&doc, from: api, to: [workers, spare], when: "spike", volume: 9)
        try doc.setVariable("spike", to: false)
        // After the spike, 8 queued drains at the workers' spare 1 plus the overflow's 3: 4 a second.
        let carried = [DottieDocument.queueKey(shape: queue, flow: spike.id): 8.0]
        let m = doc.metrics(at: 1, state: .initial, since: 1, carried: carried)
        XCTAssertEqual(try XCTUnwrap(m.elements[queue]?.depth), 4, accuracy: 1e-9)
        XCTAssertEqual(m.elements[workers]?.load, 1)
        XCTAssertEqual(m.elements[spare]?.load, 1)
        XCTAssertEqual(doc.metrics(at: 1, state: .initial, since: 2, carried: carried).elements[queue]?.depth, 0)
    }

    func testOverflowTakesTheNextRouteAndPageOrderIsPriority() throws {
        var (doc, api, _, workers, spare) = page()
        set(&doc, workers) { $0.capacity = 2 }
        let first = try DiagramOps.addFlow(&doc, from: api, to: [workers, spare], volume: 3)
        let second = try DiagramOps.addFlow(&doc, from: api, to: [workers], volume: 1)
        let m = doc.metrics(at: 1)
        XCTAssertEqual(m.elements[workers]?.throughput, 2)
        XCTAssertEqual(m.elements[spare]?.throughput, 1)
        XCTAssertEqual(try XCTUnwrap(m.flows[first.id]?.backup), 1.0 / 3, accuracy: 1e-12)
        // The first flow filled the workers, so the second waits.
        XCTAssertEqual(m.flows[second.id]?.backlog, 1)
    }

    /// simulate's routes step: each flow's ways, with the connectors, share and cost, and why one goes nowhere.
    func testRoutesSayWhichConnectorsEachFlowTakes() throws {
        var (doc, api, queue, workers, spare) = page()
        set(&doc, workers) { $0.capacity = 2 }
        let toQueue = doc.elements[4].id, toWorkers = doc.elements[5].id, toSpare = doc.elements[6].id
        set(&doc, toSpare) { $0.connector?.cost = 3 }
        let first = try DiagramOps.addFlow(&doc, from: api, to: [workers, spare], volume: 3)
        let back = try DiagramOps.addFlow(&doc, from: workers, to: [api])
        let gated = try DiagramOps.addFlow(&doc, from: api, to: [spare], when: "later")
        let m = doc.posedWithMetrics(at: 1, routes: true).metrics
        XCTAssertEqual(m.routes[first.id], [
            FlowRoute(goal: workers, hops: [(toQueue, false), (toWorkers, false)], amount: 2, waits: false, cost: 2),
            FlowRoute(goal: spare, hops: [(toQueue, false), (toSpare, false)], amount: 1, waits: false, cost: 4),
        ])
        XCTAssertEqual(m.routes[back.id], [], "no connector carries traffic back")
        XCTAssertNil(m.routes[gated.id])
        XCTAssertTrue(doc.metrics(at: 1).routes.isEmpty, "only worked out when asked for")
        _ = queue

        let lines = DiagramOps.describeRoutes(doc, at: 1)
        XCTAssertEqual(lines.count, 5, lines.joined(separator: "\n"))
        XCTAssertTrue(lines[0].hasSuffix("\"api\" → \"workers\" or \"spare\": 2 ways"), lines[0])
        XCTAssertTrue(lines[1].hasPrefix("  to \"workers\": 2 (67%), cost 2, via \"api\" → \"queue\" ["), lines[1])
        XCTAssertTrue(lines[3].hasSuffix(": reaches none of its destinations"), lines[3])
        XCTAssertTrue(lines[4].hasSuffix(": not running (its when doesn't hold)"), lines[4])
    }

    func testDelayHoldsPacketsAndAddsToTransit() throws {
        var (doc, api, queue, workers, _) = page()
        try DiagramOps.addFlow(&doc, from: api, to: [workers], every: 0.5, speed: 100)
        let quick = try XCTUnwrap(doc.metrics(at: 1).flows.values.first?.transit)
        set(&doc, queue) { $0.delay = 2 }
        let slow = try XCTUnwrap(doc.metrics(at: 1).flows.values.first?.transit)
        XCTAssertEqual(slow - quick, 2, accuracy: 1e-9)
        XCTAssertEqual(doc.metrics(at: 1).elements[queue]?.delay, 2)
        // A delay of 2s with a packet every 0.5s: no packet is ever drawn inside the queue.
        let box = try XCTUnwrap(doc.elements.first { $0.id == queue }).frame.insetBy(dx: 2, dy: 2)
        for t in stride(from: 0.0, through: 4, by: 0.1) {
            XCTAssertFalse(doc.posed(at: t).elements.contains { $0.kind == .ellipse && box.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) })
        }
    }

    func testVolumeSetsHowManyPacketsAFlowDraws() throws {
        var (doc, api, _, workers, spare) = page()
        let small = try DiagramOps.addFlow(&doc, from: api, to: [workers], every: 0.4, volume: 1)
        let big = try DiagramOps.addFlow(&doc, from: api, to: [spare], every: 0.4, volume: 3)
        let frame = doc.posed(at: 2)
        func count(_ f: Flow) -> Int { frame.elements.filter { $0.id.uuidString.hasPrefix(f.id.uuidString.prefix(24)) }.count }
        XCTAssertGreaterThan(count(big), 2 * count(small))
    }

    func testConditionsCompareMetricsButOnlyChangeLooks() throws {
        var (doc, api, _, workers, _) = page()
        set(&doc, workers) { e in
            e.capacity = 2
            e.overrides = [StateOverride(when: "load(workers) >= 1", stroke: RGBA(r: 1, g: 0, b: 0), text: "busy"),
                           StateOverride(when: "load(workers) >= 1", offline: true)]
        }
        try DiagramOps.addFlow(&doc, from: api, to: [workers], volume: 1)
        XCTAssertEqual(doc.posed(at: 1).elements.first { $0.id == workers }?.text, "workers")
        doc.flows![0].volume = 2
        let frame = doc.posed(at: 1)
        XCTAssertEqual(frame.elements.first { $0.id == workers }?.text, "busy")
        // The offline override compares a metric, so it does nothing: traffic still reaches the workers.
        XCTAssertEqual(doc.metrics(at: 1).elements[workers]?.throughput, 2)
        // Grammar: comparisons parse, and a `when` may not use them.
        XCTAssertEqual(PageState.names(in: "down && load(x) > 0.5"), ["down"])
        XCTAssertNil(PageState.metricTerm("load(x) > abc"))
        XCTAssertNil(PageState.metricTerm("speed(x) > 1"))
        XCTAssertThrowsError(try PageState.checked("load(x) > 1"))
        XCTAssertEqual(try PageState.checked("load(x) > 1", metrics: true), "load(x) > 1")
        XCTAssertTrue(PageState.holds("backlog(q) > 0", in: [:]) == false)
    }

    func testGaugesEaseFromTheirReadingWhenTheStateChanges() throws {
        var (doc, api, _, workers, _) = page()
        set(&doc, workers) { $0.capacity = 4 }
        try DiagramOps.addFlow(&doc, from: api, to: [workers], volume: 1)
        try DiagramOps.addFlow(&doc, from: api, to: [workers], when: "spike", volume: 3)
        try doc.setVariable("spike", to: false)
        var g = Element(kind: .rectangle, frame: CGRect(x: 600, y: 0, width: 140, height: 80), layerID: doc.layers[0].id)
        g.gauge = Gauge(metric: "load", of: workers)
        doc.elements.append(g)
        func text(_ since: Double, _ carried: [String: Double]) -> String? {
            doc.posed(at: 1, state: .values(["spike": true]), since: since, carried: carried).elements.first { $0.id == g.id }?.text
        }
        // Before the click it read 25%; the spike makes it 100%, reached after a second, halfway after half a second.
        let before = doc.posedWithMetrics(at: 1, state: .initial, since: 3).metrics.carry
        XCTAssertEqual(before[DottieDocument.gaugeKey(g.id)], 0.25)
        XCTAssertEqual(text(0, before), "load workers\n25%")
        XCTAssertEqual(text(0.5, before), "load workers\n63%")
        XCTAssertEqual(text(1, before), "load workers\n100%")
        XCTAssertEqual(text(0.5, [:]), "load workers\n100%")   // nothing carried (an export): no easing
    }

    func testGaugesAreDrawnAsPlainElements() throws {
        var (doc, api, _, workers, _) = page()
        set(&doc, workers) { $0.capacity = 4 }
        try DiagramOps.addFlow(&doc, from: api, to: [workers], volume: 3)
        let layer = doc.layers[0].id
        for (i, style) in Gauge.Style.allCases.enumerated() {
            var g = Element(kind: .rectangle, frame: CGRect(x: 600, y: Double(i) * 100, width: 140, height: 80), layerID: layer)
            g.gauge = Gauge(metric: "load", of: workers, style: style)
            doc.elements.append(g)
        }
        let frame = doc.posed(at: 1)
        let backs = frame.elements.filter { $0.kind == .path && $0.text != nil }
        XCTAssertEqual(backs.count, 6)
        XCTAssertTrue(backs.prefix(3).allSatisfy { $0.text == "load workers\n75%" && $0.gauge == nil })
        XCTAssertEqual(backs[3].text, "load workers · 75%")   // slots: one line above the squares
        XCTAssertEqual(backs[4].text, "load workers · 75%")   // line chart
        XCTAssertEqual(backs[5].text, "load workers · 75%")   // area chart
        XCTAssertEqual(backs[0].style.textColor, RGBA(hex: "#d97706")!)   // 0.75: past the 0.7 warning
        // number; bar (2); dial (3); slots (2); line (baseline, warn, alarm, curve, dot = 5); area (+fill = 6)
        XCTAssertEqual(frame.elements.filter { $0.kind == .path }.count, 6 + 2 + 3 + 2 + 5 + 6)
        XCTAssertEqual(DottieDocument.formatted("throughput", 12.345), "12.3")
        XCTAssertEqual(DottieDocument.formatted("transit", 0.125), "0.13s")
        XCTAssertEqual(DottieDocument.formatted("load", nil), "–")
        XCTAssertEqual(DottieDocument.number(-0.004, places: 2), "0")
    }

    func testSlotsAreASquarePerUnitInEachFlowsColor() throws {
        var (doc, api, _, workers, _) = page()
        set(&doc, workers) { $0.capacity = 10 }
        try DiagramOps.addFlow(&doc, from: api, to: [workers], volume: 3)
        try DiagramOps.addFlow(&doc, from: api, to: [workers], volume: 2)
        var g = Element(kind: .rectangle, frame: CGRect(x: 600, y: 0, width: 200, height: 120), layerID: doc.layers[0].id)
        g.gauge = Gauge(metric: "throughput", of: workers, style: .slots, label: "tasks")
        doc.elements.append(g)
        let frame = doc.posed(at: 1)
        XCTAssertEqual(frame.elements.first { $0.id == g.id }?.text, "tasks · 5 / 10")
        // Ten squares: five empty, then three in the first flow's color and two in the second's.
        let parts = frame.elements.filter { $0.kind == .path && $0.text == nil }
        XCTAssertEqual(parts.map { $0.subpaths?.count ?? 0 }, [5, 3, 2])
    }

    func testDataSeriesChartsCaptionsFocusStatesAndCrowds() throws {
        var (doc, api, _, workers, backup) = page()
        doc.timeline = Timeline(duration: 2)
        let csv = "t,rps,p50\n0,2,14\n1,6,20\n2,2,15"
        let table = try XCTUnwrap(DataTable.parseCSV(csv))
        XCTAssertEqual(table.series("rps", at: 0.5), 4)
        XCTAssertEqual(table.step("rps", at: 0.5), 2)
        try DiagramOps.setData(&doc, name: "sale", table: table)

        set(&doc, workers) {
            $0.anchor = "workers"; $0.capacity = 5; $0.text = "workers ({state})"
            $0.overrides = [StateOverride(when: "state(open)", stroke: RGBA(hex: "#dc2626"), offline: true)]
        }
        try DiagramOps.setStates(&doc, of: workers, states: ElementStates(initial: "closed", rules: [
            StateRule(from: "closed", to: "open", when: "load >= 0.9"),
            StateRule(from: "open", to: "half_open", after: 0.6),
        ]))
        let caption = Element(kind: .text, frame: CGRect(x: 0, y: 0, width: 300, height: 30),
                              layerID: doc.layers[0].id, text: "{caption} · {round(series(sale.p50))}ms")
        doc.elements.append(caption)
        doc.timeline?.addMarker(at: 0, name: "Warmup", caption: "Normal load")
        doc.timeline?.addMarker(at: 1, name: "Spike", caption: "Breaker opens", focus: [api, workers])

        try DiagramOps.addFlow(&doc, from: api, to: [workers, backup], every: 0.25,
                               volumeExpression: "series(sale.rps)", style: .crowd, width: 16)
        let chart = try DiagramOps.addGauge(&doc, series: "sale.rps", frame: CGRect(x: 600, y: 0, width: 220, height: 110),
                                            style: .area, warn: 4, alarm: 5.5, label: "sale rps")

        // At t = 0.2: rps = 2.8 < capacity 5 -> breaker stays closed, warmup caption, backup undimmed.
        let (f0, m0) = doc.posedWithMetrics(at: 0.2)
        XCTAssertEqual(m0.states[workers], "closed")
        XCTAssertEqual(f0.elements.first { $0.id == workers }?.text, "workers (closed)")
        XCTAssertEqual(f0.elements.first { $0.id == caption.id }?.text, "Normal load · 15ms")
        XCTAssertNil(f0.elements.first { $0.id == backup }?.style.opacity)

        // At t = 1.1: rps peaked past 4.5 (load >= 0.9) so breaker tripped to open, rerouting to backup;
        // Spike scene caption is active and backup (unfocused) is dimmed to 0.2 while caption stays full opacity.
        let (f1, m1) = doc.posedWithMetrics(at: 1.1)
        XCTAssertEqual(m1.states[workers], "open")
        XCTAssertEqual(f1.elements.first { $0.id == workers }?.text, "workers (open)")
        XCTAssertEqual(f1.elements.first { $0.id == caption.id }?.text, "Breaker opens · 20ms")
        XCTAssertNil(f1.elements.first { $0.id == caption.id }?.style.opacity)
        XCTAssertEqual(f1.elements.first { $0.id == backup }?.style.opacity ?? 1, 0.2, accuracy: 0.001)
        // Crowd flow emitted as a single compound path (no individual ellipse packets).
        XCTAssertTrue(f1.elements.filter { $0.kind == .ellipse }.isEmpty)
        XCTAssertTrue(f1.elements.contains { $0.kind == .path && ($0.subpaths?.count ?? 0) >= 3 && $0.text == nil })
        // Data-backed area chart expanded cleanly.
        XCTAssertEqual(f1.elements.first { $0.id == chart.id }?.text, "sale rps · 5.6")

        // At t = 1.8: after 0.6s in open, breaker transitions to half_open.
        let (_, m2) = doc.posedWithMetrics(at: 1.8)
        XCTAssertEqual(m2.states[workers], "half_open")
    }

    func testRepeatedShapesFromCountAndDataTable() throws {
        var doc = DottieDocument()
        let layer = doc.layers[0].id
        // Still page (no timeline, Design mode): count-based 2x2 shard grid.
        let shard = Element(kind: .rectangle, frame: CGRect(x: 10, y: 20, width: 60, height: 30),
                            layerID: layer, text: "Shard {index + 1}")
        doc.elements.append(shard)
        try DiagramOps.setRepeat(&doc, of: shard.id, repeat: ElementRepeat(count: 4, layout: .grid, gap: 10, columns: 2))

        let still = doc.posed(at: 0)
        XCTAssertEqual(still.elements.count, 4)
        XCTAssertEqual(still.elements.map(\.text), ["Shard 1", "Shard 2", "Shard 3", "Shard 4"])
        XCTAssertEqual(still.elements[1].x, 80)
        XCTAssertEqual(still.elements[2].y, 60)
        XCTAssertTrue(still.elements.allSatisfy { $0.repeat == nil })
        // Editor (.all) keeps the single prototype editable.
        XCTAssertEqual(doc.posed(at: 0, state: .all).elements.count, 1)

        // Animated page: data-driven repeated bars filtered by `t <= time`.
        doc.timeline = Timeline(duration: 2)
        try DiagramOps.setData(&doc, name: "perf", table: DataTable(columns: ["t", "ms"], rows: [[0, 10], [1, 25], [2, 40]]))
        let bar = Element(kind: .rectangle, frame: CGRect(x: 0, y: 150, width: 20, height: 20),
                          layerID: layer, text: "{ms}ms")
        doc.elements.append(bar)
        try DiagramOps.setRepeat(&doc, of: bar.id, repeat: ElementRepeat(data: "perf", layout: .column, gap: 8, width: "ms * 4", when: "t <= time"))

        let at0 = doc.posed(at: 0).elements.filter { $0.text?.hasSuffix("ms") == true }
        XCTAssertEqual(at0.map(\.text), ["10ms"])
        XCTAssertEqual(at0[0].width, 40)

        let at1 = doc.posed(at: 1).elements.filter { $0.text?.hasSuffix("ms") == true }
        XCTAssertEqual(at1.map(\.text), ["10ms", "25ms"])
        XCTAssertEqual(at1[1].width, 100)
        XCTAssertEqual(at1[1].y, 178)
    }

    func testTimeIsTheTimelinesSecondsOnAPageThatPlays() throws {
        var (doc, api, _, workers, _) = page()
        doc.timeline = Timeline(duration: 10)
        set(&doc, workers) { $0.capacity = 4 }
        try DiagramOps.addFlow(&doc, from: api, to: [workers], volume: 1)
        doc.flows![0].overrides = [FlowOverride(when: "time >= 5", volume: 3)]
        var label = Element(kind: .text, frame: CGRect(x: 0, y: 400, width: 200, height: 30), layerID: doc.layers[0].id)
        label.text = "t = {floor(time)}"
        label.when = "time >= 2"
        doc.elements.append(label)
        XCTAssertNil(doc.posed(at: 1).elements.first { $0.id == label.id })
        XCTAssertEqual(doc.posed(at: 3.5).elements.first { $0.id == label.id }?.text, "t = 3")
        XCTAssertEqual(doc.posedWithMetrics(at: 4).metrics.elements[workers]?.throughput, 1)
        XCTAssertEqual(doc.posedWithMetrics(at: 6).metrics.elements[workers]?.throughput, 3)
        XCTAssertTrue(DiagramOps.stateWarnings(doc).isEmpty)
        // A variable of the page's own called time wins.
        try doc.setVariable("time", to: 9)
        XCTAssertEqual(doc.posed(at: 3.5).elements.first { $0.id == label.id }?.text, "t = 9")
    }

    func testAVolumeCanBeAnExpressionAndAnOverrideCanReroute() throws {
        var (doc, api, _, workers, spare) = page()
        doc.timeline = Timeline(duration: 10)
        try DiagramOps.addFlow(&doc, from: api, to: [workers], volumeExpression: "clamp(time, 1, 4)",
                               overrides: [FlowOverride(when: "time >= 6", to: [spare])])
        XCTAssertThrowsError(try DiagramOps.addFlow(&doc, from: api, to: [workers], volumeExpression: "load(workers) * 2"))
        XCTAssertEqual(doc.posedWithMetrics(at: 2.5).metrics.elements[workers]?.throughput, 2.5)
        XCTAssertEqual(doc.posedWithMetrics(at: 5).metrics.elements[workers]?.throughput, 4)
        XCTAssertEqual(doc.posedWithMetrics(at: 7).metrics.elements[spare]?.throughput, 4)
        XCTAssertEqual(doc.posedWithMetrics(at: 7).metrics.elements[workers]?.throughput, 0)
        // Saved as a string where a number would be, and read back the same.
        let data = try JSONEncoder().encode(doc.flows!)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(json.contains("\"volume\":\"clamp(time, 1, 4)\""), json)
        XCTAssertEqual(try JSONDecoder().decode([Flow].self, from: data), doc.flows)
        XCTAssertTrue(DiagramOps.describeFlows(doc)[0].contains("volume clamp(time, 1, 4)"))
    }

    func testCrossingAConditionOnTimeCarriesTheQueuesOverAsAClickWould() throws {
        var (doc, api, queue, workers, _) = page()
        doc.timeline = Timeline(duration: 10)
        doc.timeline!.fps = 10
        set(&doc, workers) { $0.capacity = 1 }
        set(&doc, queue) { $0.queue = true }
        try DiagramOps.addFlow(&doc, from: api, to: [workers], volume: 1, overrides: [FlowOverride(when: "time >= 2 && time < 5", volume: 3)])
        XCTAssertEqual(doc.timeRegime(.initial, at: 1), "0")
        XCTAssertEqual(doc.timeRegime(.initial, at: 3), "1")
        var sim = try Simulation(doc)
        sim.wait(3)
        // The spike started at 2s: backlog has piled up for a second since, not three.
        XCTAssertEqual(sim.sinceChange, 1, accuracy: 1e-6)
        sim.wait(3)
        // It ended at 5s: what the queue held then carries over and drains.
        XCTAssertEqual(sim.sinceChange, 1, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(sim.carried[DottieDocument.queueKey(shape: queue, flow: doc.flows![0].id)]), 6, accuracy: 0.3)
    }

    func testSlotsGroupThousandsAndSayWhatASquareIsWhenItIsMore() throws {
        var (doc, api, _, workers, _) = page()
        set(&doc, workers) { $0.capacity = 35200 }
        try DiagramOps.addFlow(&doc, from: api, to: [workers], volume: 1500)
        var g = Element(kind: .rectangle, frame: CGRect(x: 600, y: 0, width: 300, height: 120), layerID: doc.layers[0].id)
        g.gauge = Gauge(metric: "throughput", of: workers, style: .slots, label: "pool")
        doc.elements.append(g)
        let back = try XCTUnwrap(doc.posed(at: 1).elements.first { $0.id == g.id })
        XCTAssertEqual(back.text, "pool · 1,500 / 35,200 · 1 □ = 20")
        XCTAssertLessThan(back.style.fontSize, 18)   // made smaller to fit across
    }
}
