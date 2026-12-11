import Foundation
import IOSurface
import ObjectiveC
import SimHostKit
import SimRexCore

public enum DisplayProbe {
    private static let frameWait = 2.0
    private static let bgra: OSType = 0x4247_5241
    private static let hidClientClass = "_TtC12SimulatorKit24SimDeviceLegacyHIDClient"
    private static let classes = ["SimServiceContext", "SimDeviceSet", "SimDevice", hidClientClass]
    private static let classMethods = [("SimServiceContext", "sharedServiceContextForDeveloperDir:error:")]
    private static let instanceMethods = [
        ("SimServiceContext", "deviceSetWithPath:error:"),
        ("SimDeviceSet", "devices"),
        ("SimDevice", "io"),
        ("SimDevice", "lookup:error:"),
        (hidClientClass, "initWithDevice:error:"),
        (hidClientClass, "sendWithMessage:freeWhenDone:completionQueue:completion:"),
    ]
    private static let functions = ["IndigoHIDMessageForMouseNSEvent", "IndigoHIDMessageForButton", "IndigoHIDMessageForHIDArbitrary",
                                    "IndigoHIDMessageForKeyboardArbitrary"]

    public static func run(udid: String, deviceSetPath: String) -> JSONValue {
        let loaded = Frameworks.isLoaded
        var missing: [String] = []
        var symbols: [String: JSONValue] = [:]
        func note(_ name: String, _ found: Bool) {
            symbols[name] = .bool(found)
            if !found { missing.append(name) }
        }
        for name in classes { note(name, NSClassFromString(name) != nil) }
        for (owner, selector) in classMethods {
            note("+[\(owner) \(selector)]", NSClassFromString(owner).map { class_getClassMethod($0, NSSelectorFromString(selector)) != nil } ?? false)
        }
        for (owner, selector) in instanceMethods {
            note("-[\(owner) \(selector)]", NSClassFromString(owner).map { class_getInstanceMethod($0, NSSelectorFromString(selector)) != nil } ?? false)
        }
        for name in functions { note(name, dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) != nil) }

        let frame = firstFrame(udid: udid, deviceSetPath: deviceSetPath)
        let ok = loaded && missing.isEmpty && frame["ok"].boolValue == true
        var result: JSONValue = [
            "ok": .bool(ok),
            "developer_dir": .string(Frameworks.developerDir),
            "frameworks_loaded": .bool(loaded),
            "symbols": .object(symbols),
            "missing": JSONValue(missing.sorted()),
            "frame": frame,
        ]
        if !ok {
            result["hint"] = missing.isEmpty
                ? "boot the simulator with sim_up and unlock its screen, then run the probe again; until then input and screenshots go through idb"
                : "this Xcode moved or renamed SimulatorKit symbols; SimRex falls back to idb for input and to simctl screenshots for the picture"
        }
        return result
    }

    private static func firstFrame(udid: String, deviceSetPath: String) -> JSONValue {
        let started = ContinuousClock.now
        let arrived = DispatchSemaphore(value: 0)
        let box = FrameMailbox()
        do {
            let simulator = try Simulator(udid: udid, deviceSetPath: deviceSetPath)
            let screens = try Screens(simulator: simulator) { frame in
                if box.put(frame) { arrived.signal() }
            }
            defer { screens.stop() }
            guard arrived.wait(timeout: .now() + frameWait) == .success, let frame = box.take() else {
                return ["ok": false, "error": "no frame arrived within 2 s"]
            }
            let format = IOSurfaceGetPixelFormat(frame.surface)
            return [
                "ok": .bool(format == bgra),
                "width": JSONValue(IOSurfaceGetWidth(frame.surface)),
                "height": JSONValue(IOSurfaceGetHeight(frame.surface)),
                "pixel_format": .string(fourCharacters(format)),
                "orientation": .string(DeviceOrientation(interface: frame.orientation).rawValue),
                "ms": JSONValue(started.duration(to: .now).milliseconds),
            ]
        } catch {
            return ["ok": false, "error": .string(error.description)]
        }
    }

    private static func fourCharacters(_ code: OSType) -> String {
        let bytes = [UInt8(code >> 24 & 255), UInt8(code >> 16 & 255), UInt8(code >> 8 & 255), UInt8(code & 255)]
        return String(bytes: bytes, encoding: .ascii) ?? String(code)
    }
}
