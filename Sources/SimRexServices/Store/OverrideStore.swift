import Foundation
import SimRexCore

struct OverrideStore: Sendable {
    static let systemRoot = "/private/var/tmp"

    let root: String

    init(root: String = OverrideStore.systemRoot) {
        self.root = root
    }

    func directory(_ udid: String) -> String {
        "\(root)/com.apple.CoreSimulator.SimDevice.\(udid)"
    }

    func path(_ udid: String) -> String {
        directory(udid) + "/disabled.plist"
    }

    func readEntries(udid: String) throws -> [String: Bool] {
        let file = path(udid)
        guard FileManager.default.fileExists(atPath: file) else { return [:] }
        let data = try Data(contentsOf: URL(fileURLWithPath: file))
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return [:] }
        return plist.compactMapValues { value in
            let object = value as AnyObject
            return CFGetTypeID(object) == CFBooleanGetTypeID() ? object.boolValue : nil
        }
    }

    func readDisabled(udid: String) throws -> Set<String> {
        Set(try readEntries(udid: udid).filter(\.value).keys)
    }

    func merge(udid: String, disable: [String], enable: [String]) throws {
        let existing = try readEntries(udid: udid)
        var entries = existing
        for label in disable { entries[label] = true }
        for label in enable { entries[label] = false }
        let file = path(udid)
        let data = Self.serialize(entries)
        if FileManager.default.contents(atPath: file) == data { return }
        try FileManager.default.createDirectory(atPath: directory(udid), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try AtomicFile.write(data, to: URL(fileURLWithPath: file), permissions: 0o644)
    }

    static func serialize(_ entries: [String: Bool]) -> Data {
        var text = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>

        """
        for label in entries.keys.sorted() {
            text += "\t<key>\(escape(label))</key>\n\t<\(entries[label] == true ? "true" : "false")/>\n"
        }
        text += "</dict>\n</plist>\n"
        return Data(text.utf8)
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}
