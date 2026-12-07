import XCTest
@testable import DottieKit

final class CustomToolsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("custom-tools-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func writeFile(_ name: String, contents: String, executable: Bool = false) throws -> URL {
        let url = root.appendingPathComponent(name)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        if executable {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        return url
    }

    func testParsesHeaderDirectivesAndBuildsSchema() throws {
        try writeFile("publish-confluence.sh", contents: """
            #!/bin/bash
            # @mcp-name publish_confluence
            # @mcp-description Export and publish to Confluence
            # @mcp-timeout 45
            # @mcp-param space:string! Confluence space key
            # @mcp-param format:enum(svg,png,pdf)=svg Export format
            # @mcp-param retries:integer=2 Retry count
            # @mcp-param dry_run:boolean=false Preview only
            echo "ok"
            """, executable: true)

        let registry = CustomToolRegistry()
        registry.scan(in: root)
        XCTAssertEqual(registry.entries.count, 1)
        let tool = try XCTUnwrap(registry.availableTools.first)
        XCTAssertEqual(tool.name, "publish_confluence")
        XCTAssertEqual(tool.kind, .executable)
        XCTAssertEqual(tool.description, "Export and publish to Confluence")
        XCTAssertEqual(tool.timeout, 45)
        XCTAssertTrue(tool.takesDocument)
        XCTAssertEqual(tool.parameters.map(\.name), ["space", "format", "retries", "dry_run"])
        XCTAssertEqual(tool.parameters[0].required, true)
        XCTAssertEqual(tool.parameters[1].options, ["svg", "png", "pdf"])
        XCTAssertEqual(tool.parameters[1].default, .string("svg"))
        XCTAssertEqual(tool.parameters[2].type, .integer)
        XCTAssertEqual(tool.parameters[2].default, .number(2))
        XCTAssertEqual(tool.parameters[3].type, .boolean)
        XCTAssertEqual(tool.parameters[3].default, .bool(false))

        let schema = tool.jsonSchemaObject()
        XCTAssertEqual(schema["required"], .array([.string("space")]))
        if case .object(let props) = schema["properties"] {
            XCTAssertNotNil(props["path"])
            XCTAssertNotNil(props["page"])
            XCTAssertNotNil(props["space"])
            XCTAssertNotNil(props["format"])
        } else {
            XCTFail("Expected properties object")
        }
    }

    func testSidecarOverridesHeaderAndParsesJSHeader() throws {
        try writeFile("highlight.js", contents: """
            // @mcp-name highlight_boxes
            // @mcp-description Original description
            // @mcp-param color:string=#ffcccc Fill color
            dottie.elements({ kind: "rectangle" }).forEach(el => dottie.update(el, { fill: dottie.params.color }));
            """)
        try writeFile("highlight.js.json", contents: """
            {
              "name": "highlight_rectangles",
              "description": "Sidecar description",
              "takesDocument": true,
              "parameters": [
                { "name": "color", "type": "string", "description": "Hex fill", "required": true }
              ]
            }
            """)

        let registry = CustomToolRegistry()
        registry.scan(in: root)
        let tool = try XCTUnwrap(registry.availableTools.first)
        XCTAssertEqual(tool.kind, .script)
        XCTAssertEqual(tool.name, "highlight_rectangles")
        XCTAssertEqual(tool.description, "Sidecar description")
        XCTAssertEqual(tool.parameters.count, 1)
        XCTAssertEqual(tool.parameters[0].required, true)
    }

    func testExecutableJSWithShebangIsDetectedAsExecutable() throws {
        try writeFile("node-tool.js", contents: """
            #!/usr/bin/env node
            console.log("hi");
            """, executable: true)

        let registry = CustomToolRegistry()
        registry.scan(in: root)
        let tool = try XCTUnwrap(registry.availableTools.first)
        XCTAssertEqual(tool.kind, .executable)
        XCTAssertEqual(tool.name, "node-tool")
    }

    func testValidatesPermissionsDuplicatesReservedNamesAndDisableToggle() throws {
        try writeFile("not-exec.sh", contents: "#!/bin/bash\necho hi\n", executable: false)
        try writeFile("collision.sh", contents: "#!/bin/bash\n# @mcp-name build_diagram\necho hi\n", executable: true)
        try writeFile("dup-a.sh", contents: "#!/bin/bash\n# @mcp-name same_name\necho a\n", executable: true)
        try writeFile("dup-b.sh", contents: "#!/bin/bash\n# @mcp-name same_name\necho b\n", executable: true)

        let registry = CustomToolRegistry()
        registry.scan(in: root, reservedNames: ["build_diagram"])
        let byID = Dictionary(uniqueKeysWithValues: registry.entries.map { ($0.id, $0) })

        XCTAssertTrue(byID["not-exec.sh"]?.error?.contains("Not executable") == true)
        XCTAssertTrue(byID["collision.sh"]?.error?.contains("conflicts with a built-in") == true)
        XCTAssertNil(byID["dup-a.sh"]?.error)
        XCTAssertTrue(byID["dup-b.sh"]?.error?.contains("Duplicate tool name") == true)

        try CustomToolRegistry.setDisabled("dup-a.sh", true, in: root)
        registry.scan(in: root, disabled: CustomToolRegistry.disabledIDs(in: root), reservedNames: ["build_diagram"])
        let afterDisable = Dictionary(uniqueKeysWithValues: registry.entries.map { ($0.id, $0) })
        XCTAssertEqual(afterDisable["dup-a.sh"]?.enabled, false)
        XCTAssertNil(afterDisable["dup-b.sh"]?.error)
        XCTAssertEqual(registry.availableTools.map(\.name), ["same_name"])
    }

    func testDottieScriptReceivesParamsObject() {
        var doc = DottieDocument()
        let result = DottieScript.run(
            "const box = dottie.rect({ x: 10, y: 20, text: dottie.params.title }); return dottie.params.count;",
            on: &doc,
            paramsJSON: #"{"title":"Gateway","count":3}"#
        )
        XCTAssertNil(result.error)
        XCTAssertEqual(result.value, "3")
        XCTAssertEqual(doc.elements.first?.text, "Gateway")

        var emptyDoc = DottieDocument()
        let empty = DottieScript.run("return Object.keys(dottie.params).length;", on: &emptyDoc)
        XCTAssertNil(empty.error)
        XCTAssertEqual(empty.value, "0")
    }

    func testRunExecutablePassesEnvironmentSnapshotAndStdin() async throws {
        let scriptURL = try writeFile("publish.sh", contents: """
            #!/bin/bash
            set -euo pipefail
            echo "TOOL=$DOTTIE_TOOL_NAME"
            echo "FILE=$DOTTIE_FILE_PATH"
            echo "PAGE=$DOTTIE_PAGE"
            echo "SPACE=$DOTTIE_PARAM_SPACE"
            echo "DRY=$DOTTIE_PARAM_DRY_RUN"
            test -f "$DOTTIE_SNAPSHOT_PATH"
            echo "SNAP_OK=1"
            cat
            """, executable: true)

        let registry = CustomToolRegistry()
        registry.scan(in: root)
        let tool = try XCTUnwrap(registry.availableTools.first)
        XCTAssertEqual(tool.scriptURL.resolvingSymlinksInPath(), scriptURL.resolvingSymlinksInPath())

        let docFile = root.appendingPathComponent("arch.dottie")
        let snapshotData = try DottieFile(pages: [DottieDocument(name: "Overview")]).encoded()

        let result = try await CustomToolRunner.runExecutable(
            tool,
            arguments: [
                "path": .string(docFile.path),
                "space": .string("ENG"),
                "dry_run": .bool(true),
            ],
            fileURL: docFile,
            snapshotData: snapshotData,
            pageName: "Overview"
        )

        XCTAssertTrue(result.succeeded, "stderr: \(result.stderr)")
        XCTAssertTrue(result.stdout.contains("TOOL=publish"))
        XCTAssertTrue(result.stdout.contains("FILE=\(docFile.path)"))
        XCTAssertTrue(result.stdout.contains("PAGE=Overview"))
        XCTAssertTrue(result.stdout.contains("SPACE=ENG"))
        XCTAssertTrue(result.stdout.contains("DRY=true"))
        XCTAssertTrue(result.stdout.contains("SNAP_OK=1"))
        XCTAssertTrue(result.stdout.contains("\"snapshotPath\""))
    }

    func testRunExecutableHandlesFailureAndTimeout() async throws {
        try writeFile("fail.sh", contents: """
            #!/bin/bash
            echo "bad input" >&2
            exit 2
            """, executable: true)
        try writeFile("slow.sh", contents: """
            #!/bin/bash
            # @mcp-timeout 1
            sleep 10
            """, executable: true)

        let registry = CustomToolRegistry()
        registry.scan(in: root)
        let tools = Dictionary(uniqueKeysWithValues: registry.availableTools.map { ($0.name, $0) })

        let failTool = try XCTUnwrap(tools["fail"])
        let failResult = try await CustomToolRunner.runExecutable(failTool, arguments: [:])
        XCTAssertFalse(failResult.succeeded)
        XCTAssertEqual(failResult.exitCode, 2)
        XCTAssertTrue(failResult.stderr.contains("bad input"))

        let slowTool = try XCTUnwrap(tools["slow"])
        let slowResult = try await CustomToolRunner.runExecutable(slowTool, arguments: [:])
        XCTAssertFalse(slowResult.succeeded)
        XCTAssertTrue(slowResult.timedOut)
    }

    func testEffectiveParametersExtractsFromRawInputSchemaAndFiltersPathPage() throws {
        try writeFile("publish-wiki.sh", contents: "#!/bin/bash\necho ok\n", executable: true)
        try writeFile("publish-wiki.sh.json", contents: """
            {
              "name": "publish_wiki",
              "inputSchema": {
                "type": "object",
                "properties": {
                  "path": { "type": "string" },
                  "page": { "type": "string" },
                  "title": { "type": "string", "description": "Wiki page title" },
                  "draft": { "type": "boolean", "default": true }
                },
                "required": ["title"]
              }
            }
            """)

        let registry = CustomToolRegistry()
        registry.scan(in: root)
        let tool = try XCTUnwrap(registry.availableTools.first)
        let eff = tool.effectiveParameters
        XCTAssertEqual(eff.map(\.name), ["draft", "title"])
        XCTAssertEqual(eff[0].type, .boolean)
        XCTAssertEqual(eff[0].default, .bool(true))
        XCTAssertEqual(eff[1].required, true)
        XCTAssertEqual(eff[1].description, "Wiki page title")
    }

    func testRunExecutableTerminatesSubprocessOnTaskCancellation() async throws {
        try writeFile("sleepy.sh", contents: """
            #!/bin/bash
            # @mcp-timeout 30
            sleep 30
            """, executable: true)

        let registry = CustomToolRegistry()
        registry.scan(in: root)
        let tool = try XCTUnwrap(registry.availableTools.first)

        let started = Date()
        let task = Task {
            try await CustomToolRunner.runExecutable(tool, arguments: [:])
        }
        try await Task.sleep(for: .milliseconds(150))
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            XCTAssertLessThan(Date().timeIntervalSince(started), 3.0)
        }
    }
}
