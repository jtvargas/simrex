import Darwin
import Foundation
import SimRexCore

actor LockFileLedger {
    private let folder: String?
    private let udid: String
    private let footprint: any FootprintRecording
    private var since = Date()
    private var examined: Set<String> = []

    init(udid: String, footprint: any FootprintRecording) {
        self.udid = udid
        self.footprint = footprint
        self.folder = Self.bridgeFolder()
    }

    func open() {
        since = Date()
        examined.removeAll()
    }

    func sweep() async {
        guard let folder, let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return }
        var fresh: [String] = []
        for name in names where name.hasSuffix(".sock.lock") && examined.insert(name).inserted {
            let path = folder + name
            guard let created = (try? FileManager.default.attributesOfItem(atPath: path))?[.creationDate] as? Date, created >= since else { continue }
            fresh.append(path)
        }
        guard !fresh.isEmpty else { return }
        await footprint.record(paths: fresh, for: udid)
    }

    private static func bridgeFolder() -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 else { return nil }
        return String(cString: buffer) + "idb-sfb-v6/"
    }
}
