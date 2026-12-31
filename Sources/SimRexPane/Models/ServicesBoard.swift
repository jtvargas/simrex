import SimRexCore

enum ServiceState: String, Equatable, Sendable {
    case on
    case off
    case partial
}

struct ServicesBoard {
    enum RowID: Hashable, Sendable {
        case category(String)
        case daemon(category: String, label: String)
    }

    enum Target: Equatable, Sendable {
        case row(RowID)
        case everything
    }

    struct Toggle: Equatable, Sendable {
        var target: Target
        var turnOn: Bool
        var persist = false
    }

    struct Activity: Equatable, Sendable {
        var loaded: Int?
        var running: Int?
        var notLoaded: Int
        var needsRestart: Bool

        init(category: JSONValue) {
            let counts = category["counts"]
            loaded = counts["loaded"].intValue
            running = counts["running"].intValue
            notLoaded = counts["not_loaded"].intValue ?? category["not_loaded"].intValue ?? 0
            needsRestart = category["needs_reboot"].boolValue == true || (counts["restart_required"].intValue ?? 0) > 0
        }

        init(daemon: JSONValue) {
            loaded = daemon["loaded"].boolValue.map { $0 ? 1 : 0 }
            running = daemon["running"].boolValue.map { $0 ? 1 : 0 } ?? daemon["pid"].intValue.map { _ in 1 }
            notLoaded = loaded == 0 && daemon["state"].stringValue != "off" ? 1 : 0
            needsRestart = daemon["needs_reboot"].boolValue == true
        }
    }

    struct Row: Equatable, Sendable {
        var id: RowID
        var name: String
        var state: ServiceState
        var isPending: Bool
        var isFlashing: Bool
        var isSelected: Bool
        var isExpanded: Bool
        var disabled: Int?
        var total: Int?
        var memoryMB: Int?
        var pid: Int?
        var note: String
        var isPinned: Bool
        var activity: Activity

        var isDaemon: Bool {
            if case .daemon = id { true } else { false }
        }
    }

    struct Header: Equatable, Sendable {
        var profile = ""
        var rung = ""
        var disabled = 0
        var managed = 0
        var isEdited = false
        var costNote: String?
    }

    struct Notice: Equatable, Sendable {
        var message: String
        var hint: String?
        var isError: Bool
    }

    struct Finding: Equatable, Sendable {
        var id: String
        var name: String
        var disabled: [String]
        var notLoaded: [String]
        var needsRestart: Bool
    }

    private struct Category: Equatable {
        var id: String
        var name: String
        var state: ServiceState
        var disabled: Int
        var total: Int
        var memoryMB: Int
        var downside: String
        var activity: Activity
    }

    private struct Daemon: Equatable {
        var label: String
        var state: ServiceState
        var categories: [String]
        var description: String
        var pinned: String?
        var pid: Int?
        var activity: Activity
    }

    private static let categoryPrefix = "category:"

    private(set) var header = Header()
    private(set) var isLoaded = false
    private(set) var selection: RowID?
    private(set) var expanded: Set<String> = []
    private(set) var inFlight: Toggle?
    private(set) var queued: [Toggle] = []
    private(set) var flashing: Set<RowID> = []
    private(set) var notice: Notice?
    private(set) var findings: [Finding]?
    private var categories: [Category] = []
    private var daemons: [Daemon] = []

    var needsDaemons: Bool { !expanded.isEmpty }

    var rows: [Row] {
        var result: [Row] = []
        for category in categories {
            let id = RowID.category(category.id)
            let (state, pending) = predicted(id, from: category.state, pinned: false)
            result.append(Row(id: id, name: category.name, state: state, isPending: pending, isFlashing: flashing.contains(id), isSelected: id == selection,
                              isExpanded: expanded.contains(category.id), disabled: category.disabled, total: category.total,
                              memoryMB: category.memoryMB, pid: nil, note: category.downside, isPinned: false, activity: category.activity))
            guard expanded.contains(category.id) else { continue }
            for daemon in daemons where daemon.categories.contains(category.id) {
                let id = RowID.daemon(category: category.id, label: daemon.label)
                let (state, pending) = predicted(id, from: daemon.state, pinned: daemon.pinned != nil)
                result.append(Row(id: id, name: daemon.label, state: state, isPending: pending, isFlashing: flashing.contains(id), isSelected: id == selection,
                                  isExpanded: false, disabled: nil, total: nil, memoryMB: nil, pid: daemon.pid,
                                  note: daemon.pinned.map { "always on: \($0)" } ?? daemon.description, isPinned: daemon.pinned != nil, activity: daemon.activity))
            }
        }
        return result
    }

    mutating func show(categories report: JSONValue) {
        guard let listed = report["rows"].arrayValue, report["detail"].stringValue ?? "categories" == "categories" else { return }
        header = Header(profile: report["profile"].stringValue ?? header.profile, rung: report["rung"].stringValue ?? header.rung,
                        disabled: report["disabled"].intValue ?? header.disabled, managed: report["managed"].intValue ?? header.managed,
                        isEdited: report["profile_edited"].boolValue ?? header.isEdited, costNote: report["cost_note"].stringValue)
        categories = listed.compactMap { row in
            guard let id = row["id"].stringValue else { return nil }
            return Category(id: id, name: row["name"].stringValue ?? id, state: ServiceState(rawValue: row["state"].stringValue ?? "") ?? .partial,
                            disabled: row["disabled"].intValue ?? 0, total: row["total"].intValue ?? 0, memoryMB: row["memory_mb"].intValue ?? 0,
                            downside: row["downside"].stringValue ?? "", activity: Activity(category: row))
        }
        isLoaded = true
        expanded.formIntersection(categories.map(\.id))
        keepSelectionVisible()
    }

    mutating func show(daemons report: JSONValue) {
        guard let listed = report["rows"].arrayValue, report["detail"].stringValue == "daemons" else { return }
        daemons = listed.compactMap { row in
            guard let label = row["label"].stringValue else { return nil }
            return Daemon(label: label, state: row["state"].stringValue == "off" ? .off : .on,
                          categories: row["categories"].arrayValue?.compactMap(\.stringValue) ?? [],
                          description: row["description"].stringValue ?? "", pinned: row["always_on"].stringValue,
                          pid: row["pid"].intValue, activity: Activity(daemon: row))
        }
        keepSelectionVisible()
    }

    mutating func move(by offset: Int) {
        let visible = rows
        guard !visible.isEmpty else { return }
        let current = visible.firstIndex { $0.isSelected } ?? 0
        selection = visible[min(visible.count - 1, max(0, current + offset))].id
    }

    mutating func toggleExpansion() -> Bool {
        switch selection {
        case .category(let id):
            if expanded.remove(id) != nil { return false }
            expanded.insert(id)
            return true
        case .daemon(let category, _):
            expanded.remove(category)
            selection = .category(category)
            return false
        case nil:
            return false
        }
    }

    mutating func toggleSelected() -> Toggle? {
        guard let row = rows.first(where: \.isSelected) else { return nil }
        guard !row.isPinned else {
            notice = Notice(message: "\(row.name) is never turned off", hint: row.note, isError: false)
            return nil
        }
        notice = nil
        return enqueue(Toggle(target: .row(row.id), turnOn: row.state != .on))
    }

    mutating func persistSelected() -> Toggle? {
        guard let row = rows.first(where: \.isSelected) else { return nil }
        guard row.state != .partial else {
            notice = Notice(message: "\(row.name) is partly on, so there is no single state to save",
                            hint: "press space to turn all of it on or off, then s; or enter to save daemons one by one", isError: false)
            return nil
        }
        notice = nil
        return enqueue(Toggle(target: .row(row.id), turnOn: row.state == .on, persist: true))
    }

    mutating func enableEverything() -> Toggle? {
        guard !categories.isEmpty else { return nil }
        notice = nil
        return enqueue(Toggle(target: .everything, turnOn: true))
    }

    mutating func finish(categories report: JSONValue, daemons daemonReport: JSONValue?, result: JSONValue) -> Toggle? {
        guard let done = inFlight else { return nil }
        let restart = result["needs_reboot"].boolValue == true
        notice = Notice(message: outcome(of: done, result), hint: restart ? "keep and shut down with q k, then attach again to restart" : nil, isError: false)
        show(categories: report)
        if let daemonReport { show(daemons: daemonReport) }
        flashing = Set(rows.map(\.id).filter { Self.affects(done, $0) })
        return advance()
    }

    mutating func fail(_ failure: ToolFailure) -> Toggle? {
        guard inFlight != nil else { return nil }
        notice = Notice(message: failure.message, hint: failure.hint, isError: true)
        return advance()
    }

    mutating func endFlash() {
        flashing = []
    }

    mutating func show(doctor report: JSONValue) {
        header.costNote = report["cost_note"].stringValue
        let features = report["features"].arrayValue ?? []
        let broken = features.filter { $0["ok"].boolValue == false }.map { feature in
            Finding(id: feature["id"].stringValue ?? "", name: feature["name"].stringValue ?? feature["id"].stringValue ?? "",
                    disabled: feature["disabled"].arrayValue?.compactMap(\.stringValue) ?? [],
                    notLoaded: feature["not_loaded"].arrayValue?.compactMap(\.stringValue) ?? [],
                    needsRestart: feature["needs_reboot"].boolValue == true)
        }
        if broken.isEmpty {
            findings = nil
            notice = Notice(message: "Doctor: all \(features.count) features can work with the services that are on", hint: nil, isError: false)
        } else {
            findings = broken
            notice = Notice(message: "Doctor: \(broken.count) of \(features.count) features have disabled or unloaded services",
                            hint: "esc returns to the list; enable the category with space, or use services_require", isError: false)
        }
    }

    mutating func dismissFindings() {
        findings = nil
        notice = nil
    }

    mutating func takeNotice() -> Notice? {
        defer { notice = nil }
        return notice
    }

    mutating func report(_ failure: ToolFailure) {
        notice = Notice(message: failure.message, hint: failure.hint, isError: true)
    }

    func request(for toggle: Toggle) -> (tool: String, arguments: JSONValue) {
        var arguments = JSONValue.emptyObject
        switch toggle.target {
        case .row(.category(let id)): arguments["features"] = [.string(Self.categoryPrefix + id)]
        case .row(.daemon(_, let label)): arguments["labels"] = [.string(label)]
        case .everything: arguments["features"] = .array(categories.map { .string(Self.categoryPrefix + $0.id) })
        }
        if toggle.persist { arguments["persist"] = true }
        return (toggle.turnOn ? "services_enable" : "services_disable", arguments)
    }

    func title(of toggle: Toggle) -> String {
        "\(toggle.persist ? "Saving" : "Turning") \(name(of: toggle.target)) \(toggle.turnOn ? "on" : "off")"
    }

    private mutating func enqueue(_ toggle: Toggle) -> Toggle? {
        guard inFlight != nil else {
            inFlight = toggle
            return toggle
        }
        if let last = queued.last, last.target == toggle.target, !last.persist, !toggle.persist, last.turnOn != toggle.turnOn {
            queued.removeLast()
        } else {
            queued.append(toggle)
        }
        return nil
    }

    private mutating func advance() -> Toggle? {
        inFlight = queued.isEmpty ? nil : queued.removeFirst()
        return inFlight
    }

    private mutating func keepSelectionVisible() {
        let visible = rows
        if let selection, visible.contains(where: { $0.id == selection }) { return }
        selection = visible.first?.id
    }

    private func predicted(_ id: RowID, from confirmed: ServiceState, pinned: Bool) -> (ServiceState, Bool) {
        var state = confirmed
        var pending = false
        for toggle in [inFlight].compactMap({ $0 }) + queued where Self.affects(toggle, id) {
            pending = true
            if toggle.turnOn || !pinned { state = toggle.turnOn ? .on : .off }
        }
        return (state, pending)
    }

    private static func affects(_ toggle: Toggle, _ id: RowID) -> Bool {
        switch (toggle.target, id) {
        case (.everything, _): true
        case (.row(let target), _) where target == id: true
        case (.row(.category(let parent)), .daemon(let category, _)): parent == category
        case (.row(.daemon(_, let label)), .daemon(_, let other)): label == other
        default: false
        }
    }

    private func name(of target: Target) -> String {
        switch target {
        case .everything: "every category"
        case .row(.category(let id)): categories.first { $0.id == id }?.name ?? id
        case .row(.daemon(_, let label)): label
        }
    }

    private func outcome(of toggle: Toggle, _ result: JSONValue) -> String {
        let changed = result["changed"].arrayValue?.count ?? 0
        let waiting = result["not_started"].arrayValue?.count ?? 0
        let shared = result["still_enabled"].arrayValue?.count ?? 0
        var parts = [name(of: toggle.target)]
        if changed > 0 { parts.append("\(changed) \(toggle.turnOn ? "enabled" : "disabled")") }
        if result["needs_reboot"].boolValue == true {
            parts.append("restart required")
        } else if waiting > 0 {
            parts.append("\(waiting) not loaded")
        } else if changed == 0 {
            parts.append("no change")
        }
        if let loaded = result["counts"]["loaded"].intValue, let running = result["counts"]["running"].intValue {
            parts.append("\(loaded) loaded · \(running) running")
        }
        if shared > 0 { parts.append("\(shared) stay on, shared with a category that is on") }
        if result["persisted"].boolValue == true { parts.append("saved to the profile") }
        return parts.joined(separator: " · ")
    }
}
