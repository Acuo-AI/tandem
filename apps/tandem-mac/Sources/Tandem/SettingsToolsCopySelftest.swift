import Foundation

@MainActor
extension SelfTest {
    static func sampleHTTPTools() throws -> [NativeToolDeclaration] {
        let read = #"{"name":"garden_beds","title":"Garden beds","description":"List garden beds by number. When to use: to find a bed before recording a planting.","summary":"Lists the garden beds.","parameters":{"type":"object","properties":{},"required":[],"additionalProperties":false},"endpoint":"/beds","method":"GET","confirmation":"none"}"#
        let post = #"{"name":"record_planting","title":"Record planting","description":"Add a planting to the garden log. When to use: after someone plants seeds or moves a plant.","summary":"Records a planting.","parameters":{"type":"object","properties":{"verb":{"type":"string","description":"What changed in the bed."},"args_json":{"type":"string","description":"Extra details as a JSON object."},"title":{"type":"string","description":"Name of the planting."},"body":{"type":"string","description":"What was planted and when."}},"required":["verb","title","body"],"additionalProperties":false},"json_fields":{"args_json":"args"},"endpoint":"/plantings","method":"POST","confirmation":"none"}"#
        let note = #"{"name":"garden_note","title":"Add garden note","description":"Save a garden note. When to use: to keep a named observation about the garden.","summary":"Saves a garden note.","parameters":{"type":"object","properties":{"name":{"type":"string","description":"Title of the note."},"content":{"type":"string","description":"Observation to save."}},"required":["name","content"],"additionalProperties":false},"endpoint":"/notes","method":"POST","confirmation":"required"}"#
        return try [read, post, note].enumerated().map { index, text in
            try NativeCapabilityTools.parse(data: Data(text.utf8), source: "garden-\(index).json")
        }
    }

    static func runSettingsToolsCopy() async throws {
        let require = NativeTaskFixture.require
        let banned = ["native chat", "model", "comfyui", "searxng", "tools.d", "config file", "declaration",
                      "args_json", "json", "shell", "working directory", "connection tab", "\u{2014}"]
        let declarations = try sampleHTTPTools()
        func texts(_ tools: [NativeChatToolDescriptor]) -> [String] {
            tools.flatMap { [$0.name, $0.summary, $0.setup] }
        }
        let bare = NativeChatToolCatalog.tools(tandemAPIConfigured: false, declarations: declarations)
        let full = NativeChatToolCatalog.tools(tandemAPIConfigured: true, imageConfigured: true, searchConfigured: true, declarations: declarations)
        for text in texts(bare) + texts(full) + SettingsToolsCopy.fixedStrings {
            let lowered = text.lowercased()
            try require(!AppLocationsSelftest.containsPreviousName(lowered), "The line omits the old name")
            for word in banned {
                try require(!lowered.contains(word), "Tools copy never says '\(word)': \(text)")
            }
        }
        try require(SettingsToolsCopy.tab(for: NativeWebTools.searchToolID) == .search, "Web search opens the Search tab")
        try require(SettingsToolsCopy.tab(for: NativeImageTools.toolID) == .image, "Image generation opens the Image tab")
        try require(SettingsToolsCopy.tab(for: "apple-reminders") == nil, "Other tools open no tab")
        let ids = Set(declarations.map(\.id))
        let without = SettingsToolsCopy.listed(declarations: declarations, serverConnected: false, imageConfigured: false, searchConfigured: false)
        try require(!without.contains { ids.contains($0.id) }, "Server tools are hidden when no server is connected")
        let with = SettingsToolsCopy.listed(declarations: declarations, serverConnected: true, imageConfigured: false, searchConfigured: false)
        for declaration in declarations {
            let row = with.first { $0.id == declaration.id }
            try require(row != nil, "\(declaration.name) is listed with a server")
            try require(row?.summary.isEmpty == false && row?.summary != declaration.description,
                        "\(declaration.name) shows its own plain summary")
        }
        let connected = NativeChatToolCatalog.tools(tandemAPIConfigured: true, declarations: declarations)
        for declaration in declarations {
            let definition = NativeCapabilityTools.definition(declaration, base: { nil }, client: .live)
            try require(definition.description == declaration.description,
                        "\(declaration.name) sends the assistant its pinned description")
            try require(definition.parameters == declaration.parameters && definition.name == declaration.name && definition.id == declaration.id,
                        "\(declaration.name) sends the assistant the same name and arguments as before")
            try require(bare.first { $0.id == declaration.id }?.available == false && connected.first { $0.id == declaration.id }?.available == true,
                        "\(declaration.name) is offered only with a server, as before")
        }
        let plain = try NativeCapabilityTools.parse(
            data: Data(#"{"name":"garden_log","title":"Garden log","description":"For the assistant only.","parameters":{"type":"object","properties":{},"required":[],"additionalProperties":false},"endpoint":"https://garden.example/log","method":"GET","confirmation":"none"}"#.utf8),
            source: "garden.json")
        try require(plain.summary == nil, "A tool file without a summary has none")
        let own = NativeChatToolCatalog.tools(tandemAPIConfigured: false, declarations: [plain]).first { $0.id == plain.id }
        try require(own?.summary.isEmpty == true && own?.available == true, "Text written for the assistant is never shown as a tool's summary")
        try require(SettingsToolsCopy.listed(declarations: [plain], serverConnected: false, imageConfigured: false, searchConfigured: false)
                        .contains { $0.id == plain.id }, "A tool with its own address stays listed without a server")
        for value in ["", "   "] {
            let blank = try NativeCapabilityTools.parse(
                object: ["name": "garden_log", "title": "Garden log", "description": "For the assistant only.",
                         "parameters": ["type": "object", "properties": [String: Any](), "required": [String](), "additionalProperties": false],
                         "endpoint": "https://garden.example/log", "method": "GET", "confirmation": "none", "summary": value],
                source: "garden.json")
            try require(blank.summary == nil, "A blank summary counts as none")
        }
        try require(SettingsToolsCopy.failureLine(file: "garden.json", problem: .unsupportedKeyword("pattern"))
                    == "garden.json wasn't loaded. It uses \"pattern\", which Tandem can't check. Remove it and save.",
                    "A file using a keyword Tandem can't check says which keyword to remove")
        let pinned: [(NativeToolDeclarationProblem, String)] = [
            (.unreadable, "garden.json wasn't loaded. Tandem couldn't open it. Check that the file can be read, then save it again."),
            (.notJSON, "garden.json wasn't loaded. Tandem couldn't read what's in it. Check its brackets, commas and quotes, then save."),
            (.duplicateName("water"), "garden.json wasn't loaded. Another file already uses the name \"water\". Rename one of them and save."),
            (.reservedName("web_search"), "garden.json wasn't loaded. The name \"web_search\" belongs to a tool built into Tandem. Rename it and save."),
            (.unsupportedType(field: "beds", type: "array"), "garden.json wasn't loaded. The field \"beds\" is \"array\", which Tandem can't check. Use string, boolean, integer or number, then save."),
            (.badValue(field: "count", keyword: "minimum"), "garden.json wasn't loaded. The \"minimum\" on the field \"count\" isn't a value Tandem can use. Fix it and save."),
            (.other, "garden.json wasn't loaded. Check the file and save it again."),
        ]
        for (problem, sentence) in pinned {
            try require(SettingsToolsCopy.failureLine(file: "garden.json", problem: problem) == sentence, "A refused file reads plainly: \(sentence)")
        }
        let problems: [NativeToolDeclarationProblem] = [
            .unreadable, .notJSON, .missing("description"), .badName, .badParameters, .badField("count"),
            .unsupportedType(field: "beds", type: "object"), .unsupportedKeyword("format"), .badValue(field: "count", keyword: "enum"),
            .badRequired, .repeatedRequired, .badEndpoint, .badMethod, .badConfirmation, .badTimeout, .badEnabled, .badJSONFields, .badSendsTo,
            .duplicateName("water"), .reservedName("schedule_task"), .other,
        ]
        let internals = ["parameters.", "'", "property '", "json schema", "pointer", "#/", "nativetool", "problem", "reason", "\u{2014}"]
        for problem in problems {
            let failure = NativeToolDeclarationFailure(file: "/private/var/tmp/tools/garden.json", reason: "Property 'count' uses 'format', which is not supported", problem: problem)
            let line = SettingsToolsCopy.failureLine(failure)
            try require(line.hasPrefix("garden.json wasn't loaded. ") && !line.contains("/") && !line.contains("\\"), "A refused file is named without its folder: \(line)")
            try require(!line.contains(failure.reason), "A refused file never shows the loader's own wording: \(line)")
            var plain = String(line.dropFirst("garden.json".count))
            while let open = plain.firstIndex(of: "\""), let close = plain[plain.index(after: open)...].firstIndex(of: "\"") {
                plain.removeSubrange(open...close)
            }
            let lowered = plain.lowercased().replacingOccurrences(of: "wasn't", with: "").replacingOccurrences(of: "can't", with: "")
                .replacingOccurrences(of: "couldn't", with: "").replacingOccurrences(of: "isn't", with: "").replacingOccurrences(of: "what's", with: "")
            try require(!AppLocationsSelftest.containsPreviousName(lowered), "The line omits the old name")
            for word in banned + internals {
                try require(!lowered.contains(word), "A refused file's line never says '\(word)': \(line)")
            }
        }
        print("  settings tools copy OK (plain words, tab buttons, server tools hidden without a server, text for the assistant unchanged)")
    }
}
