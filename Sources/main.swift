import AppKit
import Darwin
import Foundation

final class AppDelegate: NSObject, NSApplicationDelegate {
    let panel = MirrorPanelController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        panel.install()
        // MacBook menu-bar copies self-update from GitHub Releases. Mini never runs this app.
        if ProcessInfo.processInfo.environment["ARRANGE_NO_UPDATE"] != "1" {
            ArrangeUpdater.start()
        }
        if ProcessInfo.processInfo.environment["ARRANGE_SHOW"] == "1" {
            DispatchQueue.main.async { self.panel.show() }
        } else {
            ArrangeMain.promptForAccessibilityIfNeeded()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        panel.shutdown()
    }
}

@main
enum ArrangeMain {
    private static let appDelegate = AppDelegate()
    private static var termSource: DispatchSourceSignal?

    static func main() {
        if CommandLine.arguments.contains("--self-test") {
            let layoutOK = LayoutSelfTest.run()
            let sample = "10:52:45.761  Add        3  11 local.               _airplay._tcp.       Example TV"
            let parsed = ServiceBrowser.parseBrowse(sample)
            let morning = ServiceBrowser.parseBrowse(" 7:24:38.331  Add        3  11 local.               _companion-link._tcp. alex's iPad pro")
            let parseOK = parsed?.add == true && parsed?.name == "Example TV" && (parsed?.type.hasPrefix("_airplay._tcp") == true)
                && morning?.add == true && morning?.name == "alex's iPad pro"
            let updateOK = ArrangeUpdater.isNewer("1.1", than: "1.0")
                && ArrangeUpdater.isNewer("1.1.0", than: "1.0")
                && ArrangeUpdater.isNewer("1.1.1", than: "1.1")
                && !ArrangeUpdater.isNewer("1.0", than: "1.1")
            let sidecarNameOK = SidecarLink.isSidecarDisplayName("Sidecar Display")
                && SidecarLink.isSidecarDisplayName("Continuity Display")
                && SidecarLink.isSidecarDisplayName("alex’s iPad pro", knownDevices: ["alex's iPad pro"])
                && !SidecarLink.isSidecarDisplayName("Built-in Retina Display", knownDevices: ["alex's iPad pro"])
            let placement = DisplayCatalog.sidecarOrigin(beside: [
                LayoutDisplay(id: 1, name: "Built-in Retina Display", origin: .zero, size: CGSize(width: 1512, height: 982), isMain: true, isBuiltin: true, mirrorOf: nil)
            ], knownNames: ["alex's iPad pro"])
            let placeOK = placement == CGPoint(x: 1512, y: 0)
            if !parseOK {
                fputs("FAIL parseBrowse got \(String(describing: parsed))\n", stderr)
            }
            if !updateOK {
                fputs("FAIL ArrangeUpdater.isNewer\n", stderr)
            }
            if !sidecarNameOK {
                fputs("FAIL Sidecar display name matching\n", stderr)
            }
            if !placeOK {
                fputs("FAIL sidecarOrigin got \(String(describing: placement))\n", stderr)
            }
            exit((layoutOK && parseOK && updateOK && sidecarNameOK && placeOK) ? 0 : 1)
        }
        if CommandLine.arguments.contains("--probe") {
            let sidecar = SidecarLink.devices()
            let ipads = SidecarLink.ipadDevices()
            let displays = DisplayCatalog.current()
            print("uc.supported=\(UniversalControl.isSupported)")
            print("uc.enabled=\(UniversalControl.enabled)")
            print("uc.magicEdges=\(UniversalControl.pushesThroughEdge)")
            print("uc.linked=\(UniversalControl.hasActiveLink())")
            print("ax=\(UCArranger.trusted)")
            print("remote=\(RemoteSession.isActive)")
            print("sidecar.devices=\(sidecar.count)")
            for device in sidecar {
                print("sidecar\t\(device.connected ? "on" : "off")\t\(device.name)\t\(device.model)")
            }
            print("sidecar.ipads=\(ipads.count)")
            print("displays=\(displays.count)")
            for display in displays {
                let mark = DisplayCatalog.isSidecar(display, knownNames: ipads.map(\.name)) ? "sidecar" : (display.isVirtual ? "virtual" : "display")
                print("display\t\(mark)\t\(display.name)\t\(Int(display.origin.x)),\(Int(display.origin.y)) \(Int(display.size.width))x\(Int(display.size.height))")
            }
            if let origin = DisplayCatalog.sidecarOrigin(beside: displays, knownNames: ipads.map(\.name)) {
                print("sidecar.defaultOrigin=\(Int(origin.x)),\(Int(origin.y))")
            }
            exit(0)
        }
        if let toggleIndex = CommandLine.arguments.firstIndex(of: "--uc-toggle") {
            let name = CommandLine.arguments.dropFirst(toggleIndex + 1).first ?? ""
            guard !name.isEmpty else {
                fputs("usage: Arrange --uc-toggle <device name>\n", stderr)
                exit(2)
            }
            guard UCArranger.trusted else {
                fputs("Arrange needs Accessibility to toggle Universal Control\n", stderr)
                UCArranger.promptForTrust()
                exit(3)
            }
            // System Settings AX driving needs a live AppKit run loop. linkMenu itself
            // must stay off the main queue — openCovered() syncs back to main.
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            DispatchQueue.global(qos: .userInitiated).async {
                let result = UCArranger.linkMenu(toggle: name)
                DispatchQueue.main.async {
                    print("uc.toggle=\(result.note)")
                    if let peers = result.peers {
                        for (peer, on) in peers.sorted(by: { $0.key < $1.key }) {
                            print("uc.peer\t\(on ? "on" : "off")\t\(peer)")
                        }
                    }
                    print("uc.linked=\(UniversalControl.hasActiveLink())")
                    let ok = result.note == "connected" || result.note == "disconnected" || result.note == "unchanged"
                    exit(ok ? 0 : 1)
                }
            }
            app.run()
            return
        }
        if CommandLine.arguments.contains("--check-update") {
            ArrangeUpdater.check(forced: true)
            exit(0)
        }

        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            appDelegate.panel.shutdown()
            NSApp.terminate(nil)
        }
        source.resume()
        termSource = source

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = appDelegate
        app.run()
    }

    /// One prompt per OS build. An update drops the Accessibility grant; the next login asks again.
    static func promptForAccessibilityIfNeeded() {
        guard !UCArranger.trusted else { return }
        let build = ProcessInfo.processInfo.operatingSystemVersionString
        let key = "axPromptedBuild"
        guard UserDefaults.standard.string(forKey: key) != build else { return }
        UserDefaults.standard.set(build, forKey: key)
        UCArranger.promptForTrust()
    }
}
