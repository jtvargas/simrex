import Foundation
import SimRexCore

struct DescribeTool: UITool {
    private static let defaultLimit = 150
    private static let frontmostPatience = Duration.seconds(3)
    private static let frontmostPause = Duration.milliseconds(150)

    let name = "ui_describe"
    let driver: UIDriver

    private struct Params: Decodable {
        enum Filter: String, Decodable {
            case interactable
            case all
        }

        let filter: Filter?
        let match: String?
        let matchKey: MatchKey?
        let deep: Bool?
        let maxElements: Int?

        enum CodingKeys: String, CodingKey {
            case filter
            case match
            case matchKey = "match_key"
            case deep
            case maxElements = "max_elements"
        }
    }

    private struct Seen: Sendable {
        let document: AccessibilityDocument
        var overlay: LocatedElement?
        var modal: JSONValue?
    }

    func handle(_ call: ToolCall) async throws -> JSONValue {
        let params = try call.decode(Params.self)
        let query = TreeQuery(interactableOnly: params.filter != .all, match: params.match, matchKey: params.matchKey ?? .label, deep: params.deep ?? false)
        let deadline = call.deadline
        let expectsApplication = !query.deep && (query.match ?? "").isEmpty
        let patience = Deadline.after(deadline.allowance(for: Self.frontmostPatience))
        let seen = try await driver.ladder.run(deadline, .read) { backend -> Seen in
            while true {
                let document = try driver.document(try await driver.patiently(deadline) { try await backend.tree(query, deadline: deadline) })
                if expectsApplication, let application = document.application, patience.expired || !document.isBetweenApps {
                    return await systemLayer(over: document, of: application, on: backend, deadline: deadline)
                }
                if !expectsApplication || patience.expired { return Seen(document: document) }
                try await Task.sleep(for: Self.frontmostPause)
            }
        }
        var snapshot = seen.document.snapshot(limit: max(params.maxElements ?? Self.defaultLimit, 1), leading: seen.overlay,
                                              filtered: query.match?.isEmpty == false)
        if let modal = seen.modal {
            snapshot["modal"] = modal
            snapshot["text_focused"] = false
        }
        if expectsApplication, seen.document.application == nil {
            snapshot["note"] = "no app was frontmost yet, so the list is empty or partial: call ui_wait for an element you expect, then ui_describe again"
        }
        return snapshot
    }

    private func systemLayer(over document: AccessibilityDocument, of application: AccessibilityDocument.Node,
                             on backend: any AutomationBackend, deadline: Deadline) async -> Seen {
        var seen = Seen(document: document)
        let home = (application.label ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        if let hit = await driver.hit(on: backend, deadline: deadline), let overlay = hit.located,
           (hit.pid != application.pid && hit.belongsToSpringBoard) || (home && !document.labels.contains(overlay.label ?? "")) {
            seen.overlay = overlay
        }
        if home, document.modal == nil, let deep = try? await backend.tree(TreeQuery(deep: true), deadline: deadline) {
            seen.modal = (try? AccessibilityDocument.parse(deep))?.modal
        }
        return seen
    }
}
