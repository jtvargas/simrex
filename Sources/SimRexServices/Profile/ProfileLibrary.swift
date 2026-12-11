import Foundation
import SimRexCore

struct ProfileLibrary: Sendable {
    let folder: URL
    let catalog: ServiceCatalog

    static let reservedNames = [ProfileSpec.slim.name ?? "slim", ProfileSpec.stockName]

    func names() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return files.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.sorted()
    }

    func load(_ name: String) throws -> ProfileSpec {
        let known = Self.reservedNames + names()
        guard !name.contains("/"), !name.hasPrefix("."), names().contains(name) else {
            throw ToolFailure("unknown_profile", "no service profile named '\(name)'",
                              hint: "use one of: \(known.joined(separator: ", ")); saved profiles live in \(folder.path)/<name>.json")
        }
        let url = folder.appendingPathComponent("\(name).json")
        do {
            var profile = try parse(Data(contentsOf: url))
            profile.name = name
            return profile
        } catch let error as ProfileFormatError {
            throw ToolFailure("invalid_profile", "profile '\(name)' is not valid: \(error.reason)", hint: "fix \(url.path)")
        }
    }

    func differsFromNamesake(_ profile: ProfileSpec) -> Bool {
        guard !profile.isStock, let name = profile.name else { return false }
        guard let namesake = name == ProfileSpec.slim.name ? ProfileSpec.slim : try? load(name) else { return false }
        return namesake.desired(catalog) != profile.desired(catalog)
    }

    func parse(_ data: Data) throws -> ProfileSpec {
        guard !String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ProfileFormatError(reason: "the file is empty; write {} for the default profile")
        }
        let parsed: Any
        do { parsed = try JSONSerialization.jsonObject(with: data) } catch {
            let detail = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String
            throw ProfileFormatError(reason: "it is not valid JSON" + (detail.map { ": \($0)" } ?? ""))
        }
        guard let object = parsed as? [String: Any] else {
            throw ProfileFormatError(reason: "expected a JSON object such as {\"except\": [\"search\"]}")
        }
        let unknown = Set(object.keys).subtracting(["name", "description", "except", "keep"]).sorted()
        guard unknown.isEmpty else {
            throw ProfileFormatError(reason: "unknown field \(unknown.map { "'\($0)'" }.joined(separator: ", ")); allowed: name, description, except, keep")
        }
        let except = try entries(object, "except")
        let keep = try entries(object, "keep")
        if let stranger = except.first(where: { catalog.category($0) == nil }) {
            throw ProfileFormatError(reason: "unknown category '\(stranger)' in except; categories: \(catalog.categories.map(\.id).joined(separator: ", "))")
        }
        if let stranger = keep.first(where: { !catalog.managed.contains($0) }) {
            throw ProfileFormatError(reason: "'\(stranger)' in keep is not a managed launchd label")
        }
        return ProfileSpec(name: try text(object, "name"), description: try text(object, "description"), except: except, keep: keep)
    }

    private func text(_ object: [String: Any], _ key: String) throws -> String? {
        guard let value = object[key], !(value is NSNull) else { return nil }
        guard let string = value as? String else { throw ProfileFormatError(reason: "'\(key)' must be a string") }
        return string
    }

    private func entries(_ object: [String: Any], _ key: String) throws -> [String] {
        guard let value = object[key], !(value is NSNull) else { return [] }
        guard let list = value as? [String] else { throw ProfileFormatError(reason: "'\(key)' must be a list of strings") }
        return list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
}

struct ProfileFormatError: Error, Equatable {
    let reason: String
}
