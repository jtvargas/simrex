import ArgumentParser
import Foundation
import SimRexCore

struct UICommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ui",
        abstract: "Read the screen and act on it: describe, wait, tap, type, swipe, button, screenshot.",
        usage: "simrex ui <sim> <action> [options]",
        subcommands: [UIDescribe.self, UIWait.self, UITap.self, UIType.self, UISwipe.self, UIButton.self, UIScreenshot.self])
}

struct ElementSelector: ParsableArguments {
    @Option(help: "Accessibility identifier to match (substring). Preferred.")
    var id: String?

    @Option(help: "Accessibility label to match (substring).")
    var label: String?

    @Option(help: "Accessibility value to match (substring).")
    var value: String?

    var fields: KeyValuePairs<String, JSONValue?> {
        ["id": id.map(JSONValue.string), "label": label.map(JSONValue.string), "value": value.map(JSONValue.string)]
    }
}

struct ScreenPointArgument: ExpressibleByArgument {
    let json: JSONValue

    init?(argument: String) {
        let numbers = argument.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard numbers.count == 2 else { return nil }
        json = .array(numbers.map(JSONValue.number))
    }
}

struct UIDescribe: ToolCommand {
    static let configuration = CommandConfiguration(commandName: "describe", abstract: "List the elements on screen with their labels, ids and frames in points.")

    @Argument(help: "Simulator name or UDID.")
    var sim: String

    @OptionGroup var query: ScreenQuery
    @OptionGroup var output: OutputOptions

    func request() -> ToolRequest { query.request(sim: sim) }
    func text(_ result: JSONValue) -> String { UIFormat.described(result, sim: sim) }
}

struct ScreenQuery: ParsableArguments {
    enum MatchKey: String, ExpressibleByArgument, CaseIterable {
        case label
        case id
        case value
    }

    @Flag(help: "List every element, not only the ones that can be acted on.")
    var all = false

    @Option(help: "Only elements whose label (or --match-key field) contains this text.")
    var match: String?

    @Option(help: "Field --match applies to: label, id or value.")
    var matchKey: MatchKey?

    @Flag(help: "Use the deeper, slower reader: needed for web content and container rows.")
    var deep = false

    @Option(help: "Cap on elements listed (default 150).")
    var maxElements: Int?

    func request(sim: String) -> ToolRequest {
        ToolRequest("ui_describe", .fields([
            "sim": .string(sim), "filter": all ? "all" : nil, "match": match.map(JSONValue.string), "match_key": matchKey.map { .string($0.rawValue) },
            "deep": deep ? true : nil, "max_elements": maxElements.map { JSONValue($0) },
        ]))
    }
}

struct UIWait: ToolCommand {
    static let configuration = CommandConfiguration(
        commandName: "wait", abstract: "Wait until an element is on screen, or with no selector until the screen is quiet. Exits 1 when it is not.")

    @Argument(help: "Simulator name or UDID.")
    var sim: String

    @OptionGroup var selector: ElementSelector

    @Option(help: "How long to wait, in milliseconds (default 5000).")
    var timeoutMs: Int?

    @OptionGroup var output: OutputOptions

    func request() -> ToolRequest {
        ToolRequest("ui_wait", JSONValue.fields(selector.fields).merging(.fields(["sim": .string(sim), "timeout_ms": timeoutMs.map { JSONValue($0) }])))
    }

    func text(_ result: JSONValue) -> String { UIFormat.waited(result) }
}

struct UITap: ToolCommand {
    static let configuration = CommandConfiguration(commandName: "tap", abstract: "Tap an element by id, label or value, or a point given with --x and --y.")

    @Argument(help: "Simulator name or UDID.")
    var sim: String

    @OptionGroup var selector: ElementSelector

    @Option(help: "Point x, when no selector is given.")
    var x: Double?

    @Option(help: "Point y, when no selector is given.")
    var y: Double?

    @Option(help: "Press duration in milliseconds, for a long press.")
    var holdMs: Int?

    @Option(help: "How long to wait for the element, in milliseconds (default 3000).")
    var timeoutMs: Int?

    @OptionGroup var reason: ReasonOption

    @OptionGroup var output: OutputOptions

    func request() -> ToolRequest {
        let rest = JSONValue.fields([
            "sim": .string(sim), "x": x.map(JSONValue.number), "y": y.map(JSONValue.number), "hold_ms": holdMs.map { JSONValue($0) },
            "timeout_ms": timeoutMs.map { JSONValue($0) },
        ])
        return ToolRequest("ui_tap", JSONValue.fields(selector.fields).merging(rest), reason: reason.reason)
    }

    func text(_ result: JSONValue) -> String { UIFormat.tapped(result) }
}

struct UIType: ToolCommand {
    enum Key: String, ExpressibleByArgument, CaseIterable {
        case `return`
        case delete
        case tab
        case escape
    }

    static let configuration = CommandConfiguration(commandName: "type", abstract: "Type into the focused field, or into a field named with --into-id, --into-label or --into-value.")

    @Argument(help: "Simulator name or UDID.")
    var sim: String

    @Argument(help: "Text to type.")
    var text: String?

    @Option(help: "Field to type into, by accessibility identifier.")
    var intoId: String?

    @Option(help: "Field to type into, by accessibility label.")
    var intoLabel: String?

    @Option(help: "Field to type into, by accessibility value.")
    var intoValue: String?

    @Option(help: "A key to press after the text: return, delete, tab or escape.")
    var key: Key?

    @OptionGroup var reason: ReasonOption

    @OptionGroup var output: OutputOptions

    func request() -> ToolRequest {
        let into = JSONValue.fields(["id": intoId.map(JSONValue.string), "label": intoLabel.map(JSONValue.string), "value": intoValue.map(JSONValue.string)])
        return ToolRequest("ui_type", .fields([
            "sim": .string(sim), "text": text.map(JSONValue.string), "into": into == .emptyObject ? nil : into, "key": key.map { .string($0.rawValue) },
        ]), reason: reason.reason)
    }

    func text(_ result: JSONValue) -> String { UIFormat.typed(result) }
}

struct UISwipe: ToolCommand {
    static let configuration = CommandConfiguration(commandName: "swipe", abstract: "Swipe between two points, for example --from 200,600 --to 200,200 to scroll down.")

    @Argument(help: "Simulator name or UDID.")
    var sim: String

    @Option(help: "Start point as x,y in screen points.")
    var from: ScreenPointArgument

    @Option(help: "End point as x,y in screen points.")
    var to: ScreenPointArgument

    @Option(help: "Duration in milliseconds (default 300).")
    var durationMs: Int?

    @OptionGroup var reason: ReasonOption

    @OptionGroup var output: OutputOptions

    func request() -> ToolRequest {
        ToolRequest("ui_swipe", .fields(["sim": .string(sim), "from": from.json, "to": to.json, "duration_ms": durationMs.map { JSONValue($0) }]), reason: reason.reason)
    }

    func text(_ result: JSONValue) -> String { UIFormat.swiped(result) }
}

struct UIButton: ToolCommand {
    static let configuration = CommandConfiguration(commandName: "button", abstract: "Press a hardware button: \(HardwareButton.allCases.map(\.rawValue).joined(separator: ", ")).")

    @Argument(help: "Simulator name or UDID.")
    var sim: String

    @Argument(help: "Button to press.")
    var button: String

    @OptionGroup var reason: ReasonOption

    @OptionGroup var output: OutputOptions

    func validate() throws {
        guard HardwareButton(rawValue: button) != nil else {
            throw ValidationError("'\(button)' is not a button; use one of: \(HardwareButton.allCases.map(\.rawValue).joined(separator: ", "))")
        }
    }

    func request() -> ToolRequest {
        ToolRequest("ui_button", ["sim": .string(sim), "button": .string(button)], reason: reason.reason)
    }

    func text(_ result: JSONValue) -> String { UIFormat.pressed(result) }
}

struct UIScreenshot: AsyncParsableCommand, SimScoped {
    static let configuration = CommandConfiguration(commandName: "screenshot", abstract: "Save a picture of the screen and print where it is.")

    @Argument(help: "Simulator name or UDID.")
    var sim: String

    @OptionGroup var capture: CaptureOptions

    func run() async throws { try await capture.save(sim: sim) }
}

struct CaptureOptions: ParsableArguments {
    enum Format: String, ExpressibleByArgument, CaseIterable {
        case jpeg
        case png

        var fileExtension: String { self == .jpeg ? "jpg" : "png" }
    }

    @Option(help: "File to write (default ./simrex-<name>.jpg).")
    var out: String?

    @Option(help: "Width in pixels to scale down to (default 402).")
    var maxWidth: Int?

    @Option(help: "jpeg (default) or png.")
    var format: Format = .jpeg

    @OptionGroup var reason: ReasonOption

    @OptionGroup var output: OutputOptions

    func save(sim: String) async throws {
        let arguments = JSONValue.fields(["sim": .string(sim), "max_width": maxWidth.map { JSONValue($0) }, "format": .string(format.rawValue)])
        let reason = reason.reason
        let (name, shot) = try await Ticker.during(output.json ? nil : Waiting.label(for: sim)) {
            try await Composition.withClient { client in
                (try await client.resolve(sim).name, try await client.tools.call("ui_screenshot", arguments: arguments, reason: reason))
            }
        }
        guard let data = shot["image"]["data"].stringValue.flatMap({ Data(base64Encoded: $0) }) else {
            throw ToolFailure("no_image", "ui_screenshot returned no image", hint: "run simrex status \(sim) to check the automation engine")
        }
        let file = URL(fileURLWithPath: out ?? "simrex-\(name).\(format.fileExtension)")
        do {
            try data.write(to: file)
        } catch {
            throw ToolFailure("cannot_write", "could not write \(file.path): \(error.localizedDescription)", hint: "pass --out with a path you can write to")
        }
        var saved = shot
        saved["image"] = ["mime": shot["image"]["mime"]]
        saved["path"] = .string(file.path)
        saved["bytes"] = JSONValue(data.count)
        output.show(saved, text: UIFormat.screenshot)
    }
}
