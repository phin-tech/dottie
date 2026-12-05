import XCTest
@testable import DottieKit

final class DesignThreadsTests: XCTestCase {
    func testJSONLRoundTripAndEventFolding() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dottie-threads-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let logURL = dir.appendingPathComponent("threads.jsonl")

        let pageID = UUID()
        let elemID = UUID()
        let subPageID = UUID()
        let t1 = DesignThread(
            pageID: pageID,
            anchor: .element(elemID),
            fallbackPoint: CGPoint(x: 120, y: 80),
            intent: .explain,
            messages: [.init(author: .user, body: "What does this service own?")]
        )
        let t2 = DesignThread(
            pageID: pageID,
            anchor: .region(CGRect(x: 0, y: 0, width: 200, height: 150)),
            fallbackPoint: CGPoint(x: 200, y: 0),
            intent: .change,
            messages: [.init(author: .user, body: "Split into queue + worker")]
        )

        try DesignThreadLog.append(.create(t1), to: logURL)
        try DesignThreadLog.append(.create(t2), to: logURL)
        let submitDate = Date()
        try DesignThreadLog.append(.markSubmitted(threadIDs: [t1.id, t2.id], at: submitDate), to: logURL)
        try DesignThreadLog.append(
            .appendMessage(threadID: t1.id, message: .init(author: .agent, body: "It handles **checkout**.", linkedPageID: subPageID)),
            to: logURL
        )
        try DesignThreadLog.append(.setStatus(threadID: t1.id, status: .answered, at: Date()), to: logURL)
        try DesignThreadLog.append(.delete(threadID: t2.id), to: logURL)

        // Append a malformed line to verify loader resilience.
        let handle = try FileHandle(forWritingTo: logURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("not-valid-json\n".utf8))
        try handle.close()

        let loaded = DesignThreadLog.load(from: logURL)
        XCTAssertEqual(loaded.count, 1)
        let only = try XCTUnwrap(loaded.first)
        XCTAssertEqual(only.id, t1.id)
        XCTAssertEqual(only.status, .answered)
        XCTAssertEqual(only.messages.count, 2)
        XCTAssertEqual(only.messages[1].author, .agent)
        XCTAssertEqual(only.messages[1].linkedPageID, subPageID)
        XCTAssertNotNil(only.submittedAt)
    }

    func testResolvedTargetForElementRegionAndDeletedFallback() {
        var doc = DottieDocument()
        doc.name = "Overview"
        let layerID = doc.layers[0].id
        var a = Element(kind: .rectangle, frame: CGRect(x: 10, y: 10, width: 100, height: 60), layerID: layerID)
        a.text = "API Gateway"
        var b = Element(kind: .rectangle, frame: CGRect(x: 140, y: 10, width: 100, height: 60), layerID: layerID)
        b.text = "Auth Service"
        var c = Element(kind: .rectangle, frame: CGRect(x: 500, y: 400, width: 100, height: 60), layerID: layerID)
        c.text = "Far Away"
        doc.elements = [a, b, c]
        let file = DottieFile(pages: [doc])

        let elemThread = DesignThread(pageID: doc.id, anchor: .element(a.id), fallbackPoint: .zero)
        let elemTarget = elemThread.resolvedTarget(in: file)
        XCTAssertEqual(elemTarget.kind, "element")
        XCTAssertFalse(elemTarget.elementDeleted)
        XCTAssertEqual(elemTarget.elements.first?.text, "API Gateway")

        let regionThread = DesignThread(pageID: doc.id, anchor: .region(CGRect(x: 0, y: 0, width: 260, height: 90)), fallbackPoint: .zero)
        let regionTarget = regionThread.resolvedTarget(in: file)
        XCTAssertEqual(regionTarget.kind, "region")
        XCTAssertEqual(Set(regionTarget.elements.map(\.id)), Set([a.id, b.id]))

        let missingThread = DesignThread(pageID: doc.id, anchor: .element(UUID()), fallbackPoint: CGPoint(x: 42, y: 24))
        let missingTarget = missingThread.resolvedTarget(in: file)
        XCTAssertTrue(missingTarget.elementDeleted)
        XCTAssertEqual(missingTarget.point, CGPoint(x: 42, y: 24))
        XCTAssertEqual(missingThread.pinPoint(in: doc), CGPoint(x: 42, y: 24))
    }

    func testBreadcrumbTrailMultiLevelDrillIn() throws {
        var overview = DottieDocument()
        overview.name = "Overview"
        var api = Element(kind: .rectangle, frame: CGRect(x: 0, y: 0, width: 120, height: 60), layerID: overview.layers[0].id)
        api.text = "API"
        overview.elements = [api]
        var file = DottieFile(pages: [overview])

        let level2 = try file.drillIn(from: api.id, pageName: "API")
        let apiIdx = try XCTUnwrap(file.index(of: level2.page))
        var auth = Element(kind: .rectangle, frame: CGRect(x: 40, y: 180, width: 120, height: 60), layerID: file.pages[apiIdx].layers[0].id)
        auth.text = "Auth"
        file.pages[apiIdx].elements.append(auth)

        let level3 = try file.drillIn(from: auth.id, pageName: "Auth")
        let trail = file.breadcrumbTrail(to: level3.page)
        XCTAssertEqual(trail, [overview.id, level2.page, level3.page])
        XCTAssertEqual(file.breadcrumbTrail(to: overview.id), [overview.id])
    }

    func testRenamePageUpdatesGeneratedBackButtonsOnly() throws {
        var overview = DottieDocument()
        overview.name = "Page 1"
        var api = Element(kind: .rectangle, frame: CGRect(x: 0, y: 0, width: 120, height: 60), layerID: overview.layers[0].id)
        api.text = "API"
        overview.elements = [api]
        var file = DottieFile(pages: [overview])

        let sub = try file.drillIn(from: api.id, pageName: "API")
        let subIdx = try XCTUnwrap(file.index(of: sub.page))
        // Add a custom-labelled link to the same page that should NOT be overwritten on rename.
        var customLink = Element(kind: .rectangle, frame: CGRect(x: 200, y: 40, width: 120, height: 40), layerID: file.pages[subIdx].layers[0].id)
        customLink.text = "Custom Back"
        customLink.link = api.id
        file.pages[subIdx].elements.append(customLink)

        // Verify drillIn gave generous spacing between back button and title.
        let backEl = try XCTUnwrap(file.pages[subIdx].elements.first { $0.id == sub.back })
        let titleEl = try XCTUnwrap(file.pages[subIdx].elements.first { $0.id == sub.title })
        XCTAssertGreaterThanOrEqual(titleEl.frame.minY - backEl.frame.maxY, 20)

        file.renamePage(overview.id, to: "System Overview")
        let updatedBack = try XCTUnwrap(file.pages[subIdx].elements.first { $0.id == sub.back })
        let updatedCustom = try XCTUnwrap(file.pages[subIdx].elements.first { $0.id == customLink.id })
        XCTAssertEqual(updatedBack.text, "← System Overview")
        XCTAssertEqual(updatedCustom.text, "Custom Back")
    }

    func testDiamondBranchLabelsDoNotCollide() throws {
        var doc = DottieDocument()
        let ids = try DiagramOps.build(
            &doc,
            nodes: [
                .init(key: "dec", text: "Valid?", kind: .diamond),
                .init(key: "yes", text: "Process Order", kind: .rectangle),
                .init(key: "no", text: "Dead Letter Queue", kind: .rectangle),
            ],
            edges: [
                .init(from: "dec", to: "yes", label: "valid signature & schema"),
                .init(from: "dec", to: "no", label: "invalid payload, send to DLQ"),
            ],
            direction: .topToBottom
        )
        let conns = doc.elements.filter { $0.kind == .connector }
        XCTAssertEqual(conns.count, 2)
        let r0 = Renderer.labelRect(for: conns[0], in: doc)
        let r1 = Renderer.labelRect(for: conns[1], in: doc)
        XCTAssertFalse(r0.intersects(r1), "Branch labels should not overlap: \(r0) vs \(r1)")
        XCTAssertEqual(ids.count, 3)
    }

    func testLassoAnchorCapturesOnlyShapesInsidePolygon() {
        var doc = DottieDocument()
        let layerID = doc.layers[0].id
        var topLeft = Element(kind: .rectangle, frame: CGRect(x: 0, y: 0, width: 60, height: 60), layerID: layerID)
        topLeft.text = "TopLeft"
        var bottomLeft = Element(kind: .rectangle, frame: CGRect(x: 0, y: 120, width: 60, height: 60), layerID: layerID)
        bottomLeft.text = "BottomLeft"
        var bottomRight = Element(kind: .rectangle, frame: CGRect(x: 120, y: 120, width: 60, height: 60), layerID: layerID)
        bottomRight.text = "BottomRight"
        var topRightCorner = Element(kind: .rectangle, frame: CGRect(x: 120, y: 0, width: 60, height: 60), layerID: layerID)
        topRightCorner.text = "Excluded"
        doc.elements = [topLeft, bottomLeft, bottomRight, topRightCorner]
        let file = DottieFile(pages: [doc])

        // L-shaped polygon enclosing TopLeft, BottomLeft, and BottomRight, but excluding TopRightCorner.
        let poly = [
            CGPoint(x: -10, y: -10),
            CGPoint(x: 80, y: -10),
            CGPoint(x: 80, y: 100),
            CGPoint(x: 190, y: 100),
            CGPoint(x: 190, y: 190),
            CGPoint(x: -10, y: 190),
        ]
        let thread = DesignThread(pageID: doc.id, anchor: .lasso(poly), fallbackPoint: .zero)
        let target = thread.resolvedTarget(in: file)
        XCTAssertEqual(target.kind, "lasso")
        XCTAssertEqual(Set(target.elements.map(\.id)), Set([topLeft.id, bottomLeft.id, bottomRight.id]))
    }
}
