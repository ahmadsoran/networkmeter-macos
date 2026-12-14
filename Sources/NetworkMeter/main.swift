import AppKit
import Darwin
import Foundation

// MARK: - Network Interface Reader (64-bit sysctl NET_RT_IFLIST2)

struct InterfaceStats {
    let name: String
    let bytesIn: UInt64
    let bytesOut: UInt64
}

func readNetworkStats() -> [String: InterfaceStats] {
    guard let list = if_nameindex() else {
        return [:]
    }
    defer { if_freenameindex(list) }

    var result: [String: InterfaceStats] = [:]
    var idx = 0

    while list[idx].if_index != 0 {
        let ifIndex = Int32(list[idx].if_index)
        let name = String(cString: list[idx].if_name)
        idx += 1

        guard isTrackedInterface(name) else { continue }

        var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, ifIndex, IFDATA_GENERAL]
        var len = MemoryLayout<ifmibdata>.size
        var data = ifmibdata()

        guard sysctl(&mib, UInt32(mib.count), &data, &len, nil, 0) == 0 else {
            continue
        }

        let flags = Int32(bitPattern: data.ifmd_flags)
        let isUp = (flags & IFF_UP) != 0
        let isLoopback = (flags & IFF_LOOPBACK) != 0

        if isUp && !isLoopback {
            result[name] = InterfaceStats(
                name: name,
                bytesIn: data.ifmd_data.ifi_ibytes,
                bytesOut: data.ifmd_data.ifi_obytes
            )
        }
    }

    return result
}

func isTrackedInterface(_ name: String) -> Bool {
    // Track physical / primary interfaces (Wi-Fi, Ethernet, USB/Thunderbolt NIC, Cellular, PPP)
    // Exclude utun/ipsec/awdl/llw/bridge/anpi to prevent double-counting VPN or peer-to-peer traffic.
    return name.hasPrefix("en") || name.hasPrefix("pdp_ip") || name.hasPrefix("ppp")
}

// MARK: - Formatting

enum SpeedUnitMode: String {
    case bytes = "bytes"
    case bits = "bits"
}

func formatSpeed(_ bytesPerSecond: Double, unitMode: SpeedUnitMode) -> String {
    let clamped = max(0, bytesPerSecond)
    if unitMode == .bits {
        let bits = clamped * 8.0
        if bits < 1_000 {
            return String(format: "%.0f bps", bits)
        } else if bits < 1_000_000 {
            let kb = bits / 1_000.0
            return kb >= 100 ? String(format: "%.0f Kbps", kb) : String(format: "%.1f Kbps", kb)
        } else if bits < 1_000_000_000 {
            let mb = bits / 1_000_000.0
            return mb >= 100 ? String(format: "%.0f Mbps", mb) : String(format: "%.1f Mbps", mb)
        } else {
            return String(format: "%.2f Gbps", bits / 1_000_000_000.0)
        }
    } else {
        if clamped < 1_000 {
            return String(format: "%.0f B/s", clamped)
        } else if clamped < 1_000_000 {
            let kb = clamped / 1_000.0
            return kb >= 100 ? String(format: "%.0f KB/s", kb) : String(format: "%.1f KB/s", kb)
        } else if clamped < 1_000_000_000 {
            let mb = clamped / 1_000_000.0
            return mb >= 100 ? String(format: "%.0f MB/s", mb) : String(format: "%.1f MB/s", mb)
        } else {
            return String(format: "%.2f GB/s", clamped / 1_000_000_000.0)
        }
    }
}

func formatTotalBytes(_ bytes: UInt64) -> String {
    let val = Double(bytes)
    if val < 1_000 {
        return "\(bytes) B"
    } else if val < 1_000_000 {
        return String(format: "%.1f KB", val / 1_000.0)
    } else if val < 1_000_000_000 {
        return String(format: "%.1f MB", val / 1_000_000.0)
    } else {
        return String(format: "%.2f GB", val / 1_000_000_000.0)
    }
}

// MARK: - App Delegate

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var timer: Timer?

    private var previousStats: [String: InterfaceStats] = [:]
    private var previousTimestamp: UInt64 = 0

    private var currentDownloadBps: Double = 0
    private var currentUploadBps: Double = 0
    private var sessionDownloadBytes: UInt64 = 0
    private var sessionUploadBytes: UInt64 = 0
    private var interfaceSpeeds: [(name: String, down: Double, up: Double)] = []
    private var displayedInterfaceNames: [String] = []

    // Preferences
    private let defaults = UserDefaults.standard
    private let prefIntervalKey = "UpdateInterval"
    private let prefUnitKey = "SpeedUnitMode"
    private let prefColorValuesKey = "ColorizeSpeedValues"

    private var updateInterval: TimeInterval {
        get {
            let val = defaults.double(forKey: prefIntervalKey)
            return val > 0 ? val : 1.0
        }
        set {
            defaults.set(newValue, forKey: prefIntervalKey)
        }
    }

    private var unitMode: SpeedUnitMode {
        get {
            SpeedUnitMode(rawValue: defaults.string(forKey: prefUnitKey) ?? "") ?? .bytes
        }
        set {
            defaults.set(newValue.rawValue, forKey: prefUnitKey)
        }
    }

    private var colorizeValues: Bool {
        get { defaults.bool(forKey: prefColorValuesKey) }
        set { defaults.set(newValue, forKey: prefColorValuesKey) }
    }

    // Dynamic Menu Items
    private var downloadMenuItem: NSMenuItem!
    private var uploadMenuItem: NSMenuItem!
    private var sessionMenuItem: NSMenuItem!
    private var interfacesHeaderItem: NSMenuItem!
    private var interfaceMenuItems: [NSMenuItem] = []
    private var launchAtLoginItem: NSMenuItem!
    private var colorValuesItem: NSMenuItem!
    private var unitBytesItem: NSMenuItem!
    private var unitBitsItem: NSMenuItem!
    private var intervalItems: [TimeInterval: NSMenuItem] = [:]

    private let launchAgentLabel = "com.networkmeter.app"

    private var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = nil
            button.imagePosition = .noImage
        }

        setupMenu()

        previousStats = readNetworkStats()
        previousTimestamp = DispatchTime.now().uptimeNanoseconds

        updateStatusBarText(downloadBps: 0, uploadBps: 0)
        startTimer()

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleWake(_:)),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    @objc private func handleWake(_ notification: Notification) {
        previousStats = readNetworkStats()
        previousTimestamp = DispatchTime.now().uptimeNanoseconds
        currentDownloadBps = 0
        currentUploadBps = 0
        updateStatusBarText(downloadBps: 0, uploadBps: 0)
    }

    private func startTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: updateInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.sampleNetwork()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func sampleNetwork() {
        let now = DispatchTime.now().uptimeNanoseconds
        let currentStats = readNetworkStats()

        let elapsedNs = now > previousTimestamp ? now - previousTimestamp : 0
        let elapsedSeconds = Double(elapsedNs) / 1_000_000_000.0

        guard elapsedSeconds > 0.05 else {
            return
        }

        var totalDownDelta: UInt64 = 0
        var totalUpDelta: UInt64 = 0
        var perInterface: [(name: String, down: Double, up: Double)] = []

        for (name, curr) in currentStats {
            if let prev = previousStats[name] {
                let downDelta = curr.bytesIn >= prev.bytesIn ? (curr.bytesIn - prev.bytesIn) : 0
                let upDelta = curr.bytesOut >= prev.bytesOut ? (curr.bytesOut - prev.bytesOut) : 0
                totalDownDelta += downDelta
                totalUpDelta += upDelta

                let downRate = Double(downDelta) / elapsedSeconds
                let upRate = Double(upDelta) / elapsedSeconds
                if curr.bytesIn > 0 || curr.bytesOut > 0 {
                    perInterface.append((name: name, down: downRate, up: upRate))
                }
            }
        }

        previousStats = currentStats
        previousTimestamp = now

        sessionDownloadBytes += totalDownDelta
        sessionUploadBytes += totalUpDelta

        currentDownloadBps = Double(totalDownDelta) / elapsedSeconds
        currentUploadBps = Double(totalUpDelta) / elapsedSeconds
        interfaceSpeeds = perInterface.sorted { $0.name < $1.name }

        updateStatusBarText(downloadBps: currentDownloadBps, uploadBps: currentUploadBps)
        updateMenuItems()
    }

    private func updateStatusBarText(downloadBps: Double, uploadBps: Double) {
        guard let button = statusItem.button else { return }

        let arrowFont = NSFont.systemFont(ofSize: 12, weight: .bold)
        let textFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let valueColor = NSColor.labelColor
        let downColor = NSColor.systemGreen
        let upColor = NSColor.systemRed

        let dlStr = formatSpeed(downloadBps, unitMode: unitMode)
        let ulStr = formatSpeed(uploadBps, unitMode: unitMode)

        let title = NSMutableAttributedString()

        title.append(NSAttributedString(string: "↓ ", attributes: [
            .font: arrowFont,
            .foregroundColor: downColor
        ]))
        title.append(NSAttributedString(string: dlStr, attributes: [
            .font: textFont,
            .foregroundColor: colorizeValues ? downColor : valueColor
        ]))
        title.append(NSAttributedString(string: "  ", attributes: [
            .font: textFont
        ]))
        title.append(NSAttributedString(string: "↑ ", attributes: [
            .font: arrowFont,
            .foregroundColor: upColor
        ]))
        title.append(NSAttributedString(string: ulStr, attributes: [
            .font: textFont,
            .foregroundColor: colorizeValues ? upColor : valueColor
        ]))

        button.attributedTitle = title
    }

    // MARK: - Menu Setup

    private func setupMenu() {
        let menu = NSMenu()

        downloadMenuItem = NSMenuItem(title: "Download: 0 B/s", action: nil, keyEquivalent: "")
        downloadMenuItem.isEnabled = false
        menu.addItem(downloadMenuItem)

        uploadMenuItem = NSMenuItem(title: "Upload: 0 B/s", action: nil, keyEquivalent: "")
        uploadMenuItem.isEnabled = false
        menu.addItem(uploadMenuItem)

        sessionMenuItem = NSMenuItem(title: "Session: ↓ 0 B  ↑ 0 B", action: nil, keyEquivalent: "")
        sessionMenuItem.isEnabled = false
        menu.addItem(sessionMenuItem)

        menu.addItem(.separator())

        interfacesHeaderItem = NSMenuItem(title: "Active Interfaces", action: nil, keyEquivalent: "")
        interfacesHeaderItem.isEnabled = false
        menu.addItem(interfacesHeaderItem)

        menu.addItem(.separator())

        // Units submenu
        let unitsMenu = NSMenu()
        unitBytesItem = NSMenuItem(title: "Bytes (KB/s, MB/s)", action: #selector(selectBytesUnit), keyEquivalent: "")
        unitBytesItem.target = self
        unitBitsItem = NSMenuItem(title: "Bits (Kbps, Mbps)", action: #selector(selectBitsUnit), keyEquivalent: "")
        unitBitsItem.target = self
        unitsMenu.addItem(unitBytesItem)
        unitsMenu.addItem(unitBitsItem)

        let unitsRoot = NSMenuItem(title: "Units", action: nil, keyEquivalent: "")
        unitsRoot.submenu = unitsMenu
        menu.addItem(unitsRoot)

        // Update Interval submenu
        let intervalMenu = NSMenu()
        for (sec, label) in [(0.5, "0.5 seconds"), (1.0, "1 second"), (2.0, "2 seconds")] {
            let item = NSMenuItem(title: label, action: #selector(selectInterval(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = sec
            intervalMenu.addItem(item)
            intervalItems[sec] = item
        }
        let intervalRoot = NSMenuItem(title: "Refresh Rate", action: nil, keyEquivalent: "")
        intervalRoot.submenu = intervalMenu
        menu.addItem(intervalRoot)

        colorValuesItem = NSMenuItem(title: "Colorize Speed Numbers", action: #selector(toggleColorizeValues), keyEquivalent: "")
        colorValuesItem.target = self
        menu.addItem(colorValuesItem)

        launchAtLoginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        launchAtLoginItem.target = self
        menu.addItem(launchAtLoginItem)

        let resetItem = NSMenuItem(title: "Reset Session Counters", action: #selector(resetSession), keyEquivalent: "r")
        resetItem.target = self
        menu.addItem(resetItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit NetworkMeter", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        updateMenuItems()
    }

    private func updateMenuItems() {
        guard let menu = statusItem.menu else { return }

        downloadMenuItem.title = "↓ Download: \(formatSpeed(currentDownloadBps, unitMode: unitMode))"
        uploadMenuItem.title = "↑ Upload: \(formatSpeed(currentUploadBps, unitMode: unitMode))"
        sessionMenuItem.title = "Session: ↓ \(formatTotalBytes(sessionDownloadBytes))  ↑ \(formatTotalBytes(sessionUploadBytes))"

        let newNames = interfaceSpeeds.map(\.name)
        if newNames != displayedInterfaceNames || interfaceMenuItems.isEmpty {
            for item in interfaceMenuItems {
                menu.removeItem(item)
            }
            interfaceMenuItems.removeAll()
            displayedInterfaceNames = newNames

            if let headerIndex = menu.items.firstIndex(of: interfacesHeaderItem) {
                var insertIdx = headerIndex + 1
                if interfaceSpeeds.isEmpty {
                    let emptyItem = NSMenuItem(title: "  No active interfaces", action: nil, keyEquivalent: "")
                    emptyItem.isEnabled = false
                    menu.insertItem(emptyItem, at: insertIdx)
                    interfaceMenuItems.append(emptyItem)
                } else {
                    for iface in interfaceSpeeds {
                        let dl = formatSpeed(iface.down, unitMode: unitMode)
                        let ul = formatSpeed(iface.up, unitMode: unitMode)
                        let item = NSMenuItem(title: "  \(iface.name): ↓ \(dl)  ↑ \(ul)", action: nil, keyEquivalent: "")
                        item.isEnabled = false
                        menu.insertItem(item, at: insertIdx)
                        interfaceMenuItems.append(item)
                        insertIdx += 1
                    }
                }
            }
        } else if !interfaceSpeeds.isEmpty {
            for (idx, iface) in interfaceSpeeds.enumerated() where idx < interfaceMenuItems.count {
                let dl = formatSpeed(iface.down, unitMode: unitMode)
                let ul = formatSpeed(iface.up, unitMode: unitMode)
                interfaceMenuItems[idx].title = "  \(iface.name): ↓ \(dl)  ↑ \(ul)"
            }
        }

        unitBytesItem.state = (unitMode == .bytes) ? .on : .off
        unitBitsItem.state = (unitMode == .bits) ? .on : .off
        colorValuesItem.state = colorizeValues ? .on : .off
        launchAtLoginItem.state = FileManager.default.fileExists(atPath: launchAgentURL.path) ? .on : .off

        for (sec, item) in intervalItems {
            item.state = abs(updateInterval - sec) < 0.01 ? .on : .off
        }
    }

    // MARK: - Actions

    @objc private func selectBytesUnit() {
        unitMode = .bytes
        updateStatusBarText(downloadBps: currentDownloadBps, uploadBps: currentUploadBps)
        updateMenuItems()
    }

    @objc private func selectBitsUnit() {
        unitMode = .bits
        updateStatusBarText(downloadBps: currentDownloadBps, uploadBps: currentUploadBps)
        updateMenuItems()
    }

    @objc private func selectInterval(_ sender: NSMenuItem) {
        guard let sec = sender.representedObject as? TimeInterval else { return }
        updateInterval = sec
        startTimer()
        updateMenuItems()
    }

    @objc private func toggleColorizeValues() {
        colorizeValues = !colorizeValues
        updateStatusBarText(downloadBps: currentDownloadBps, uploadBps: currentUploadBps)
        updateMenuItems()
    }

    @objc private func resetSession() {
        sessionDownloadBytes = 0
        sessionUploadBytes = 0
        updateMenuItems()
    }

    @objc private func toggleLaunchAtLogin() {
        let fm = FileManager.default
        if fm.fileExists(atPath: launchAgentURL.path) {
            try? fm.removeItem(at: launchAgentURL)
        } else {
            let executablePath = Bundle.main.executablePath ?? CommandLine.arguments[0]
            let plist: [String: Any] = [
                "Label": launchAgentLabel,
                "ProgramArguments": [executablePath],
                "RunAtLoad": true,
                "KeepAlive": false
            ]
            let dir = launchAgentURL.deletingLastPathComponent()
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                try? data.write(to: launchAgentURL)
            }
        }
        updateMenuItems()
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}

// MARK: - Entry Point

if CommandLine.arguments.contains("--probe") {
    let first = readNetworkStats()
    Thread.sleep(forTimeInterval: 1.0)
    let second = readNetworkStats()
    var dl: UInt64 = 0
    var ul: UInt64 = 0
    for (name, curr) in second.sorted(by: { $0.key < $1.key }) {
        if let prev = first[name] {
            let d = curr.bytesIn >= prev.bytesIn ? curr.bytesIn - prev.bytesIn : 0
            let u = curr.bytesOut >= prev.bytesOut ? curr.bytesOut - prev.bytesOut : 0
            dl += d
            ul += u
            if curr.bytesIn > 0 || curr.bytesOut > 0 {
                print("\(name): in=\(curr.bytesIn) out=\(curr.bytesOut) (↓ \(formatSpeed(Double(d), unitMode: .bytes)) ↑ \(formatSpeed(Double(u), unitMode: .bytes)))")
            }
        }
    }
    print("Total: ↓ \(formatSpeed(Double(dl), unitMode: .bytes))  ↑ \(formatSpeed(Double(ul), unitMode: .bytes))")
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
