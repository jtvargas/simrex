# Third-party notices

SimRex includes or adapts code from the projects below. The full licence texts are in `ThirdParty/`.

## simhost

- Source: https://github.com/InsaneArts/simhost at commit `2b0009490c8464c9a4db46779f8c30d2601c9bf4`
- Licence: MIT, Copyright (c) 2026 Tornike Gomareli (`ThirdParty/simhost/LICENSE`)
- Taken: `Sources/CSimHost/include/CSimHost.h`, `Sources/CSimHost/HIDClient.m`, and from `Sources/SimHostKit` the files `Simulator.swift`, `Screens.swift`, `Touchscreen.swift` and `Rotation.swift`, vendored into the same paths in this repository.
- Changed by SimRex: a simulator is found in a private device set (`Simulator.init(udid:deviceSetPath:)`); hardware keyboard keys are sent through SimulatorKit (`-[SHHIDClient keyUsage:down:]`, `Touchscreen.key(usage:down:)`); `Frameworks` is public and `Simulator.screenScale` is added; the iPhone Duo code paths are removed. Each changed file says so in its header.
- Not taken: the host and its socket protocol, the in-simulator keyboard helper, the SpringBoard reader and the `simhost` command.

## serve-sim (through simhost)

- Source: https://github.com/EvanBacon/serve-sim
- Licence: Apache License, Version 2.0, Copyright Evan Bacon (`ThirdParty/Apache-2.0.txt`)
- simhost's `NOTICE` (`ThirdParty/simhost/NOTICE`, kept verbatim) states which of its files derive from serve-sim. Of those, SimRex vendors `Sources/SimHostKit/Screens.swift` (framebuffer callbacks and the seed recheck), `Sources/CSimHost/HIDClient.m` (the Indigo message calls) and `Sources/SimHostKit/Rotation.swift` (the orientation event to the PurpleWorkspacePort, which follows idb's FBSimulatorPurpleHID).
- Changed by SimRex: `HIDClient.m` gains the keyboard message; `Screens.swift` takes the framebuffer surface with `unsafeDowncast` instead of `unsafeBitCast`; `Rotation.swift` is unchanged apart from the header line naming its origin.

## duorex

- Source: https://github.com/InsaneArts/duorex at commit `6d972f629de3b64f7e25ae7e5a3f268696569a73` (v0.3.2)
- Licence: MIT, Copyright (c) 2026 Tornike Gomareli (`ThirdParty/duorex/LICENSE`)
- Adapted into `Sources/SimRexDisplay`: the docked click-through panel that follows the terminal window (`Dock.swift`), the pane locator (`PaneLocator.swift`) and its test cases, the interface and framebuffer point mapping and the home edge (`Orientation.swift`), the flat screen layer and its frame hand-off (`FlatStageView.swift`, `Sim.swift`), the look and timing of another client's touch marks (`Presence.swift`, `MarkLayer.swift`), the boot screen test and the agent gesture timings (`SimDriver.swift`), and the wheel finger (`DeviceMotion.swift`).
- duorex's `NOTICE` covers only `DuoScene.swift` and `ScreenSurface.swift`, neither of which SimRex uses.

## simslim

- Source: https://github.com/MobAI-App/simslim at commit `364ace333750c62980e13365a8abc1c98fd2135b`
- Licence: MIT, Copyright (c) 2026 Interlap (`ThirdParty/simslim/LICENSE`)
- Taken: the service profiles, feature map and service descriptions from `profiles.go`, `features.go`, `service_descriptions.go`, `profiles_test.go` and `slim.go`, converted to `Sources/SimRexServices/Catalog/CatalogData.swift`.
