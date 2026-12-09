import XCTest
import CoreGraphics
@testable import DottieKit

final class LayoutCritiqueTests: XCTestCase {
    private func makeDoc() -> DottieDocument {
        DottieDocument(name: "Test")
    }

    func testTextOverflowDetectedAndFixed() {
        var doc = makeDoc()
        let layer = doc.layers[0].id
        let small = Element(kind: .rectangle, frame: CGRect(x: 0, y: 0, width: 60, height: 24),
                            layerID: layer, text: "A very long label that clearly overflows this tiny rectangle")
        doc.elements = [small]

        let before = LayoutCritique.analyze(doc)
        XCTAssertTrue(before.findings.contains { $0.kind == .textOverflow && $0.elements == [small.id] })

        let res = LayoutCritique.fix(&doc, fixes: [.fitText])
        XCTAssertTrue(res.changedElements.contains(small.id))
        XCTAssertGreaterThan(doc.elements[0].width, 60)
        XCTAssertFalse(res.remaining.contains { $0.kind == .textOverflow })
    }

    func testLowContrastDetectedAndFixed() {
        var doc = makeDoc()
        let layer = doc.layers[0].id
        var style = Style()
        style.fill = RGBA(r: 0.92, g: 0.92, b: 0.92, a: 1)
        style.textColor = RGBA(r: 0.85, g: 0.85, b: 0.85, a: 1)
        let box = Element(kind: .rectangle, frame: CGRect(x: 0, y: 0, width: 160, height: 60),
                          style: style, layerID: layer, text: "Faint label")
        doc.elements = [box]

        let before = LayoutCritique.analyze(doc)
        XCTAssertTrue(before.findings.contains { $0.kind == .lowContrast })

        let res = LayoutCritique.fix(&doc, fixes: [.fixContrast])
        XCTAssertTrue(res.changedElements.contains(box.id))
        XCTAssertFalse(res.remaining.contains { $0.kind == .lowContrast })
    }

    func testOverlapAndSelectiveFindingFix() {
        var doc = makeDoc()
        let layer = doc.layers[0].id
        // Partial accidental overlap -> error, fixable
        let a = Element(kind: .rectangle, frame: CGRect(x: 0, y: 0, width: 120, height: 60), layerID: layer, text: "A")
        let b = Element(kind: .rectangle, frame: CGRect(x: 80, y: 10, width: 120, height: 60), layerID: layer, text: "B")
        // Intentional small badge nested fully inside a third card -> suggestion, not auto-deoverlapped
        let card = Element(kind: .rectangle, frame: CGRect(x: 400, y: 0, width: 200, height: 120), layerID: layer, text: "Card")
        let badge = Element(kind: .rectangle, frame: CGRect(x: 520, y: 10, width: 60, height: 24), layerID: layer, text: "NEW")
        doc.elements = [a, b, card, badge]

        let report = LayoutCritique.analyze(doc)
        let partial = report.findings.first { $0.kind == .shapeOverlap && Set($0.elements) == Set([a.id, b.id]) }
        let nested = report.findings.first { $0.kind == .shapeOverlap && Set($0.elements) == Set([card.id, badge.id]) }
        XCTAssertEqual(partial?.severity, .error)
        XCTAssertEqual(partial?.fix, .deoverlap)
        XCTAssertEqual(nested?.severity, .suggestion)
        XCTAssertNil(nested?.fix)

        // Cherry-pick only the partial overlap finding by ID
        let res = LayoutCritique.fix(&doc, findings: [partial!.id])
        XCTAssertTrue(res.changedElements.contains(a.id) || res.changedElements.contains(b.id))
        XCTAssertFalse(res.changedElements.contains(badge.id))
        XCTAssertFalse(doc.elements[0].frame.intersects(doc.elements[1].frame))
        // Badge stayed untouched
        XCTAssertEqual(doc.elements[3].frame, badge.frame)
    }

    func testTightGapFlowchartProfile() {
        var doc = makeDoc()
        let layer = doc.layers[0].id
        let a = Element(kind: .rectangle, frame: CGRect(x: 0, y: 0, width: 120, height: 60), layerID: layer, text: "Start")
        let b = Element(kind: .rectangle, frame: CGRect(x: 130, y: 0, width: 120, height: 60), layerID: layer, text: "Next")
        let conn = Element(kind: .connector, frame: .zero, layerID: layer,
                           connector: ConnectorData(start: .bound(a.id, port: .right), end: .bound(b.id, port: .left)))
        doc.elements = [a, b, conn]

        let report = LayoutCritique.analyze(doc, profile: .flowchart)
        XCTAssertTrue(report.findings.contains { $0.kind == .tightGap && $0.measured == 10 })

        let res = LayoutCritique.fix(&doc, fixes: [.increaseSpacing], profile: .flowchart)
        XCTAssertFalse(res.changedElements.isEmpty)
        let newGap = doc.elements[1].frame.minX - doc.elements[0].frame.maxX
        XCTAssertGreaterThanOrEqual(newGap, 35)
    }

    func testConnectorThroughShapeAndCrossingHops() {
        var doc = makeDoc()
        let layer = doc.layers[0].id
        let left = Element(kind: .rectangle, frame: CGRect(x: 0, y: 100, width: 100, height: 60), layerID: layer, text: "L")
        let mid = Element(kind: .rectangle, frame: CGRect(x: 200, y: 100, width: 100, height: 60), layerID: layer, text: "M")
        let right = Element(kind: .rectangle, frame: CGRect(x: 400, y: 100, width: 100, height: 60), layerID: layer, text: "R")
        let top = Element(kind: .rectangle, frame: CGRect(x: 120, y: 0, width: 80, height: 40), layerID: layer, text: "T")
        let bot = Element(kind: .rectangle, frame: CGRect(x: 120, y: 220, width: 80, height: 40), layerID: layer, text: "B")
        let through = Element(kind: .connector, frame: .zero, layerID: layer,
                              connector: ConnectorData(start: .bound(left.id, port: .right), end: .bound(right.id, port: .left), routing: .straight))
        let cross = Element(kind: .connector, frame: .zero, layerID: layer,
                            connector: ConnectorData(start: .bound(top.id, port: .bottom), end: .bound(bot.id, port: .top), routing: .straight))
        doc.elements = [left, mid, right, top, bot, through, cross]

        let report = LayoutCritique.analyze(doc)
        XCTAssertTrue(report.findings.contains { $0.kind == .connectorThroughShape && $0.elements.contains(through.id) })
        XCTAssertTrue(report.findings.contains { $0.kind == .connectorCrossing })

        let res = LayoutCritique.fix(&doc, fixes: [.avoidObstacles, .enableHops])
        XCTAssertTrue(res.changedElements.contains(through.id))
        XCTAssertEqual(doc.elements[5].connector?.avoid, true)
        XCTAssertEqual(doc.elements[5].connector?.routing, .elbow)
        XCTAssertTrue(doc.elements[5].connector?.hops == true || doc.elements[6].connector?.hops == true)
    }

    func testAlmostBoundConnectorAndAnnotatedPNG() {
        var doc = makeDoc()
        let layer = doc.layers[0].id
        let a = Element(kind: .rectangle, frame: CGRect(x: 0, y: 0, width: 120, height: 60), layerID: layer, text: "A")
        let b = Element(kind: .rectangle, frame: CGRect(x: 240, y: 0, width: 120, height: 60), layerID: layer, text: "B")
        let conn = Element(kind: .connector, frame: .zero, layerID: layer,
                           connector: ConnectorData(start: .bound(a.id, port: .right), end: .free(CGPoint(x: 232, y: 30))))
        doc.elements = [a, b, conn]

        let report = LayoutCritique.analyze(doc)
        XCTAssertTrue(report.findings.contains { $0.kind == .almostBound })

        let png = LayoutCritique.annotatedPNG(doc, report: report, scale: 1)
        XCTAssertNotNil(png)
        XCTAssertGreaterThan(png?.count ?? 0, 100)

        let res = LayoutCritique.fix(&doc, fixes: [.rebind])
        XCTAssertTrue(res.changedElements.contains(conn.id))
        XCTAssertEqual(doc.elements[2].connector?.end.elementID, b.id)
    }

    func testAutoLayoutModesAndArrange() throws {
        var doc = makeDoc()
        let layer = doc.layers[0].id
        let ids = (0..<4).map { i -> UUID in
            let e = Element(kind: .rectangle, frame: CGRect(x: Double(i) * 10, y: Double(i) * 5, width: 100 + Double(i) * 10, height: 50),
                            layerID: layer, text: "N\(i)")
            doc.elements.append(e)
            return e.id
        }

        // Grid mode
        DiagramOps.autoLayout(&doc, mode: .grid, rankGap: 40, nodeGap: 30, columns: 2)
        XCTAssertEqual(doc.elements[0].frame.midY, doc.elements[1].frame.midY, accuracy: 1)
        XCTAssertGreaterThan(doc.elements[2].frame.minY, doc.elements[0].frame.maxY + 30)

        // Radial mode
        DiagramOps.autoLayout(&doc, mode: .radial, nodeGap: 60)
        XCTAssertFalse(doc.elements[0].frame.intersects(doc.elements[1].frame))

        // Arrange: match_size, align_top, distribute_horizontal
        try DiagramOps.arrange(&doc, op: .matchSize, ids: ids)
        XCTAssertEqual(doc.elements[0].width, doc.elements[3].width, accuracy: 0.1)
        try DiagramOps.arrange(&doc, op: .alignTop, ids: ids)
        XCTAssertEqual(doc.elements[0].y, doc.elements[3].y, accuracy: 0.1)
        try DiagramOps.arrange(&doc, op: .distributeHorizontal, ids: ids, gap: 40)
        let sorted = doc.elements.sorted { $0.frame.minX < $1.frame.minX }
        XCTAssertEqual(sorted[1].frame.minX - sorted[0].frame.maxX, 40, accuracy: 1)
        XCTAssertEqual(sorted[2].frame.minX - sorted[1].frame.maxX, 40, accuracy: 1)
    }

    func testContainerAwareAutoLayout() throws {
        var doc = makeDoc()
        let layer = doc.layers[0].id
        let n1 = Element(kind: .rectangle, frame: CGRect(x: 20, y: 50, width: 100, height: 50), layerID: layer, text: "A1")
        let n2 = Element(kind: .rectangle, frame: CGRect(x: 20, y: 50, width: 100, height: 50), layerID: layer, text: "A2")
        let e12 = Element(kind: .connector, frame: .zero, layerID: layer,
                          connector: ConnectorData(start: .bound(n1.id), end: .bound(n2.id)))
        doc.elements.append(contentsOf: [n1, n2, e12])
        let c1 = try DiagramOps.addContainer(&doc, title: "Group A", children: [n1.id, n2.id])

        DiagramOps.autoLayout(&doc, direction: .topToBottom, mode: .layered, rankGap: 60, nodeGap: 40)
        let idx = doc.elementIndex
        XCTAssertGreaterThan(idx[n2.id]!.frame.minY, idx[n1.id]!.frame.maxY)
        // Container still encloses both children
        XCTAssertTrue(idx[c1.id]!.frame.contains(idx[n1.id]!.frame))
        XCTAssertTrue(idx[c1.id]!.frame.contains(idx[n2.id]!.frame))
    }

    func testScriptingAPICheckFixArrangeLayout() throws {
        var doc = makeDoc()
        let script = """
        const a = dottie.rect({ x: 0, y: 0, width: 50, height: 22, text: "Long overflowing title" });
        const b = dottie.rect({ x: 30, y: 4, width: 100, height: 50, text: "Second" });
        const before = dottie.checkLayout({ profile: "general" });
        const fixed = dottie.fixLayout({ fixes: ["fit_text", "deoverlap"] });
        dottie.arrange("align_center_y", [a, b]);
        return { beforeErrors: before.summary.errors, afterErrors: fixed.after.errors, applied: fixed.applied };
        """
        let result = DottieScript.run(script, on: &doc)
        let jsonStr = try XCTUnwrap(result.value)
        let dict = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(jsonStr.utf8)) as? [String: Any])
        XCTAssertGreaterThan(dict["beforeErrors"] as? Int ?? 0, 0)
        XCTAssertEqual(dict["afterErrors"] as? Int, 0)
    }
}
