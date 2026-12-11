import Foundation
import RegexBuilder
import SimRexCore

enum CommandHints {
    private static let simSlot = "{sim}"
    private static let nameSlot = "{name}"

    private static let phrases: [(tool: String, command: String)] = [
        ("sim_down with policy keep", "simrex down {sim} --keep"),
        ("sim_down with policy delete", "simrex down {sim} --delete"),
        ("services_status with detail daemons", "simrex services {sim} status --detail daemons"),
        ("services_require with features", "simrex services {sim} require"),
        ("ui_wait with no selector", "simrex ui {sim} wait"),
        ("call the tool again", "run the command again"),
        ("call gc", "run simrex gc"),
        ("call snapshot again", "run simrex snapshot again"),
        ("call restore again", "run simrex restore again"),
        ("tools/list", "simrex tools"),
    ]

    private static let commands: [String: String] = [
        "sim_list": "simrex list", "sim_up": "simrex up {name}", "sim_down": "simrex down {sim}", "sim_status": "simrex status {sim}",
        "app_build_run": "simrex app {sim} run <scheme>", "app_install": "simrex app {sim} install <path>",
        "app_launch": "simrex app {sim} launch <bundle-id>", "app_terminate": "simrex app {sim} terminate <bundle-id>", "app_list": "simrex app {sim} list",
        "ui_describe": "simrex ui {sim} describe", "ui_wait": "simrex ui {sim} wait", "ui_tap": "simrex ui {sim} tap", "ui_type": "simrex ui {sim} type",
        "ui_swipe": "simrex ui {sim} swipe", "ui_button": "simrex ui {sim} button", "ui_screenshot": "simrex ui {sim} screenshot",
        "logs_query": "simrex logs {sim}", "logs_crashes": "simrex crashes {sim}", "logs_export": "simrex call logs_export sim={sim}",
        "services_status": "simrex services {sim} status", "services_require": "simrex services {sim} require", "services_enable": "simrex services {sim} on",
        "services_disable": "simrex services {sim} off", "services_doctor": "simrex services {sim} doctor",
        "device_set": "simrex call device_set sim={sim}", "device_push": "simrex call device_push sim={sim}", "device_open_url": "simrex open {sim} <url>",
        "pane_open": "simrex attach {sim}", "pane_close": "simrex call pane_close sim={sim}",
    ]

    static func translated(_ hint: String, sim: String?) -> String {
        var text = hint
        for phrase in phrases { text = text.replacingOccurrences(of: phrase.tool, with: phrase.command) }
        for (tool, command) in commands {
            text = text.replacing(Regex { Anchor.wordBoundary; tool; Anchor.wordBoundary }, with: command)
        }
        text = text.replacing(#/ \[((?:"[^"\]]*"(?:, ?)?)+)\]/#) { match in
            " " + match.1.split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")) }.joined(separator: " ")
        }
        text = text.replacing(#/\bcall (?=simrex )/#, with: "run ")
        return text.replacingOccurrences(of: simSlot, with: sim ?? "<sim>").replacingOccurrences(of: nameSlot, with: sim ?? "<name>")
    }

    static func line(_ hint: String, sim: String?) -> String {
        let text = translated(hint, sim: sim)
        guard let command = text.wholeMatch(of: #/run (simrex [^,;:]+)/#)?.1 else { return "hint: \(text)" }
        return Next.line(String(command))
    }
}
