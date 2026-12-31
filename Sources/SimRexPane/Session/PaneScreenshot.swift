import AppKit
import ImageIO
import SimRexCore
import UniformTypeIdentifiers

struct PaneScreenshot: Sendable {
    enum Destination: Sendable {
        case desktop
        case clipboard
    }

    private let png: Data

    init(_ result: JSONValue) throws {
        let image = result["image"]
        guard image["mime"].stringValue == "image/png", let encoded = image["data"].stringValue,
              let data = Data(base64Encoded: encoded), let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source), type as String == UTType.png.identifier,
              CGImageSourceGetStatus(source) == .statusComplete else {
            throw ToolFailure("no_image", "Screenshot did not return a valid PNG", hint: "Check the automation engine with simrex status")
        }
        png = data
    }

    @concurrent static func capture(from sim: SimClient, to destination: Destination) async throws -> PaneNotice {
        // Request the simulator image, not the scaled pane. The tool defaults to 402 px.
        let result = try await sim.call("ui_screenshot", ["format": "png", "max_width": 4096])
        try Task.checkCancellation()
        let screenshot = try PaneScreenshot(result)
        switch destination {
        case .desktop:
            let file = try screenshot.save(in: .desktopDirectory)
            return .success("Saved \((file.path as NSString).abbreviatingWithTildeInPath)")
        case .clipboard:
            try await MainActor.run { try screenshot.copy(to: .general) }
            return .success("Screenshot copied to clipboard")
        }
    }

    func save(in directory: URL) throws -> URL {
        let file = directory.appending(path: "SimRex-\(UUID().uuidString.prefix(8)).png")
        try Task.checkCancellation()
        do {
            try png.write(to: file, options: .withoutOverwriting)
        } catch {
            throw ToolFailure("cannot_write", "Could not save screenshot to Desktop", hint: error.localizedDescription)
        }
        return file
    }

    @MainActor func copy(to pasteboard: NSPasteboard) throws {
        try Task.checkCancellation()
        pasteboard.clearContents()
        guard pasteboard.setData(png, forType: .png) else {
            throw ToolFailure("cannot_copy", "Could not copy screenshot to clipboard")
        }
    }
}
