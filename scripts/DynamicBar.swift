// BTT-Plugin-Name: Dynamic Bar
// BTT-Plugin-Identifier: local.dynamicbar.foundation
// BTT-Plugin-Type: TouchBar
// BTT-Plugin-Icon: waveform.path

import AppKit
import Darwin
import CoreGraphics
import CoreAudio
import AudioToolbox
import ApplicationServices

private let root = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".config/btt", isDirectory: true)

// Match the BTT widget width; optional local override in config/bar-width.txt.
private let preferredBarWidth: CGFloat = {
    let path = root.appendingPathComponent("config/bar-width.txt")
    if let text = try? String(contentsOf: path, encoding: .utf8),
       let width = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)),
       width.isFinite, (320...1085).contains(width) {
        return CGFloat(width)
    }
    return 1000
}()

private enum Palette {
    static func color(_ rgb: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
    static let background = color(0x080808), surface = color(0x242424)
    static let text = color(0xFFFFFF), muted = color(0xD8D8D2), rule = color(0x696962)
    static let green = color(0xB6F56D), blue = color(0x54C8FF), violet = color(0xD98AFF)
    static let yellow = color(0xFFD34E), red = color(0xFF6868)
}

private struct Metrics: Decodable {
    let timestamp: Double
    let cpu: Double, cpu_history: [Double?]
    let used: Double?, total: Double, pressure: String?
    let down: Double?, up: Double?, thermal: Double?, thermal_history: [Double?]
    let cores: [Double]?, swap_used: Double?, available: Double?, interfaces: [String]?, gpu_thermal: Double?
}

private struct Playback {
    var state = "closed"
    var volume: Int?
    var shuffle = false, repeatTrack = false
    var position = 0.0, duration = 0.0
    var title = "", artist = "", artwork = ""
    var measured = ProcessInfo.processInfo.systemUptime

    init(_ response: String) {
        let fields = response
            .trimmingCharacters(in: .newlines).components(separatedBy: "\u{1F}")
        guard let first = fields.first else { return }
        state = first
        if fields.count >= 4 {
            volume = Int(fields[1])
            shuffle = fields[2] == "true"
            repeatTrack = fields[3] == "true"
        }
        if fields.count >= 9 {
            position = Double(fields[4].replacingOccurrences(of: ",", with: ".")) ?? 0
            let rawDuration = Double(fields[5]) ?? 0
            // Spotify returns milliseconds despite the wording in some versions of its dictionary.
            duration = rawDuration / 1000
            title = fields[6]
            artist = fields[7]
            artwork = fields[8]
        }
    }

    var progress: Double {
        let elapsed = state == "playing" ? ProcessInfo.processInfo.systemUptime - measured : 0
        return duration > 0 ? min(duration, max(0, position + elapsed)) : 0
    }
}

private enum Context: String, Decodable {
    case dashboard, terminal, finder
    // Add a case, title and renderer here before declaring its bundle mappings.
    var title: String { self == .terminal ? "Terminal" : self == .finder ? "Finder" : "Dashboard" }
}

private struct Contexts: Decodable {
    let fallback: Context
    let applications: [String: Context]

    enum CodingKeys: String, CodingKey {
        case fallback = "default"
        case applications
    }

    static func current() -> Context {
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.googlecode.iterm2" { return .terminal }
        if let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == "com.apple.finder" {
            return DesktopFocus.finderHasWindow(front.processIdentifier) ? .finder : .dashboard
        }
        let path = root.appendingPathComponent("config/contexts.json")
        guard let data = try? Data(contentsOf: path),
              let config = try? JSONDecoder().decode(Self.self, from: data) else { return .dashboard }
        let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        return config.applications[frontmost] ?? config.fallback
    }
}

// Focus, not bundle identifier alone: Finder's desktop is an AXScrollArea.
private enum DesktopFocus {
    static func value(_ element: AXUIElement, _ key: CFString) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, key, &result) == .success ? result : nil
    }
    static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
    static func focused(_ pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        return element(value(app, kAXFocusedWindowAttribute as CFString))
    }
    static func finderHasWindow(_ pid: pid_t) -> Bool {
        if AXIsProcessTrusted() {
            guard let w = focused(pid), (value(w, kAXRoleAttribute as CFString) as? String) == "AXWindow" else { return false }
            return (value(w, kAXMinimizedAttribute as CFString) as? Bool) != true
        }
        // Without Accessibility, only normal on-screen windows can be inferred.
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
    }
    static func rect(_ w: AXUIElement) -> CGRect? {
        guard let p = value(w, kAXPositionAttribute as CFString), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = value(w, kAXSizeAttribute as CFString), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size), size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: point, size: size)
    }
    static func layout(pid: pid_t, expected: AXUIElement, kind: String) -> String? {
        guard AXIsProcessTrusted(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let w = focused(pid), CFEqual(w, expected), (value(w, kAXRoleAttribute as CFString) as? String) == "AXWindow",
              let current = rect(w) else { return "Window focus changed or Accessibility unavailable" }
        guard (value(w, "AXFullScreen" as CFString) as? Bool) != true,
              (value(w, kAXMinimizedAttribute as CFString) as? Bool) != true else { return "Exit fullscreen first" }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let screens = NSScreen.screens.map { screen -> CGRect in
            let r = screen.visibleFrame
            return CGRect(x: r.minX, y: top-r.maxY, width: r.width, height: r.height)
        }
        guard !screens.isEmpty else { return "No screen" }
        let index = screens.indices.max { a,b in
            let ra = screens[a].intersection(current), rb = screens[b].intersection(current)
            let aa = ra.isNull ? 0 : ra.width*ra.height, ab = rb.isNull ? 0 : rb.width*rb.height
            return aa < ab
        } ?? 0
        let r = screens[index]
        var target = r
        switch kind {
        case "Left": target.size.width = floor(r.width/2)
        case "Right": target.origin.x += floor(r.width/2); target.size.width = r.maxX-target.minX
        case "Max": break
        case "Center":
            target.size = CGSize(width:min(current.width,r.width),height:min(current.height,r.height))
            target.origin = CGPoint(x:r.midX-target.width/2,y:r.midY-target.height/2)
        case "Next screen":
            guard screens.count > 1 else { return "Only one screen" }
            let dest = screens[(index+1)%screens.count]
            target.size = CGSize(width:min(current.width,dest.width),height:min(current.height,dest.height))
            target.origin = CGPoint(x:dest.midX-target.width/2,y:dest.midY-target.height/2)
        default: return "Unknown layout"
        }
        var canMove = DarwinBoolean(false), canResize = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(w,kAXPositionAttribute as CFString,&canMove) == .success, canMove.boolValue else { return "Window cannot be moved" }
        let resize = abs(target.width-current.width)>1 || abs(target.height-current.height)>1
        if resize {
            guard AXUIElementIsAttributeSettable(w,kAXSizeAttribute as CFString,&canResize) == .success, canResize.boolValue else { return "Window cannot be resized" }
        }
        var p = target.origin, s = target.size
        guard let pos = AXValueCreate(.cgPoint,&p), let size = AXValueCreate(.cgSize,&s) else { return "Invalid window geometry" }
        if resize && AXUIElementSetAttributeValue(w,kAXSizeAttribute as CFString,size) != .success { return "Resize rejected" }
        if AXUIElementSetAttributeValue(w,kAXPositionAttribute as CFString,pos) != .success { return "Move rejected" }
        // Apps may impose minimum sizes or constrain window positions.
        return nil
    }
}

private struct SystemAudioChoice {
    let id: AudioDeviceID
    let name: String
    let selected: Bool
    private static func address(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector:selector,mScope:scope,mElement:0)
    }
    static func choices(input: Bool) -> [Self] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var addr = address(kAudioHardwarePropertyDevices), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system,&addr,0,nil,&size) == 0, size > 0, size <= 16384 else { return [] }
        var ids = [AudioDeviceID](repeating:0,count:Int(size)/MemoryLayout<AudioDeviceID>.stride)
        guard !ids.isEmpty else { return [] }
        let result = ids.withUnsafeMutableBytes { AudioObjectGetPropertyData(system,&addr,0,nil,&size,$0.baseAddress!) }
        guard result == 0 else { return [] }
        let scope = input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        let selector = input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
        var selected: AudioDeviceID = 0, bytes = UInt32(MemoryLayout<AudioDeviceID>.size), def = address(selector)
        _ = AudioObjectGetPropertyData(system,&def,0,nil,&bytes,&selected)
        return ids.compactMap { id in
            guard id != 0 else { return nil }
            var streams = address(kAudioDevicePropertyStreams,scope:scope), count: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id,&streams,0,nil,&count) == 0, count > 0 else { return nil }
            var allow = address(kAudioDevicePropertyDeviceCanBeDefaultDevice,scope:scope), yes: UInt32 = 0, n = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectHasProperty(id,&allow), AudioObjectGetPropertyData(id,&allow,0,nil,&n,&yes) == 0, yes == 0 { return nil }
            var name: CFString? = nil, nameAddr = address(kAudioObjectPropertyName), nameSize = UInt32(MemoryLayout<CFString?>.size)
            guard AudioObjectGetPropertyData(id,&nameAddr,0,nil,&nameSize,&name) == 0, let name else { return nil }
            return Self(id:id,name:name as String,selected:id == selected)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    static func select(_ choice: Self, input: Bool) -> Bool {
        guard choices(input:input).contains(where:{$0.id==choice.id && $0.name==choice.name}) else { return false }
        var id = choice.id, addr = address(input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice)
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectSetPropertyData(system,&addr,0,nil,UInt32(MemoryLayout<AudioDeviceID>.size),&id) == 0 else { return false }
        return true
    }
}

// A bounded, explicit idle-sleep assertion. No synthetic input or Touch Bar wake loop.
private final class SystemAwake {
    static let shared = SystemAwake()
    private var task: Process?
    private var deadline: Date?
    var remaining: Int {
        guard task?.isRunning == true, let deadline else { return 0 }
        return max(0,Int(ceil(deadline.timeIntervalSinceNow)))
    }
    func stop() {
        if let task, task.isRunning { task.terminate() }
        task = nil; deadline = nil
    }
    func start(_ minutes: Int) -> Bool {
        guard [30,60,120].contains(minutes) else { return false }
        stop()
        let proc = Process(); proc.executableURL = URL(fileURLWithPath:"/usr/bin/caffeinate")
        // -w binds the assertion to BTT's process lifetime; the timer bounds it.
        proc.arguments = ["-i","-t",String(minutes*60),"-w",String(getpid())]
        proc.standardOutput = FileHandle.nullDevice; proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return false }
        task = proc; deadline = Date().addingTimeInterval(Double(minutes*60))
        return true
    }
}

private enum Overlay {
    case navigation, media, cpu, memory, network, thermal, directory, git, process, project, tools, history, serial, environment
}

final class DynamicBar: NSObject, BTTPluginInterface {
    weak var delegate: (any BTTTouchBarPluginDelegate)?
    private lazy var controller: NSViewController = {
        let controller = NSViewController()
        let bar = DynamicBarView(frame: NSRect(x: 0, y: 0, width: preferredBarWidth, height: 30))
        bar.showSystemBar = { [weak self] in
            guard let self else { return }
            delegate?.executeAssignedBTTActions(self)
        }
        controller.view = bar
        return controller
    }()

    static func configurationFormItems() -> BTTPluginFormItem? { nil }

    func didReceiveNewConfigurationValues(_ configurationValues: [AnyHashable: Any]) {}

    func touchBarViewController() -> NSViewController? { controller }
}

private final class DynamicBarView: NSView {
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: preferredBarWidth, height: 30) }

    // BTT can rebuild the view when the frontmost application changes.
    private static var selectedOverlay: Overlay?
    // Shared with the overlay: rebuilding the BTT view is not user activity.
    private static var lastOverlayInteraction = ProcessInfo.processInfo.systemUptime
    private var touchTrackingDepth = 0

    private func noteOverlayInteraction() {
        Self.lastOverlayInteraction = ProcessInfo.processInfo.systemUptime
    }

    private func trackOverlayTouch(_ began: Bool) {
        touchTrackingDepth = max(0, touchTrackingDepth + (began ? 1 : -1))
        noteOverlayInteraction()
    }

    private func closeIdleOverlay() -> Bool {
        guard overlay == .navigation || overlay == .media else { return false }
        // Never dismiss a control during its native tracking loop or a system
        // operation that has not yet returned its result.
        if touchTrackingDepth > 0 || quickDrag != nil || systemHolding || seekDragging ||
            volumeSlider?.tracking == true || (overlay == .navigation && systemBusy) {
            noteOverlayInteraction()
            return false
        }
        guard ProcessInfo.processInfo.systemUptime - Self.lastOverlayInteraction >= 10 else { return false }
        let previous = returnOverlay
        returnOverlay = nil
        // If media was opened on top of System Tools, dismiss both idle menus.
        setOverlay(overlay == .media && previous != .navigation ? previous : nil)
        return true
    }
    private var overlay: Overlay? {
        get { Self.selectedOverlay }
        set { Self.selectedOverlay = newValue }
    }
    private var finderEpoch = 0
    private var contextNext = Date.distantPast
    private var systemPage = ""
    private var systemIndex = 0
    private var systemBusy = false
    private var systemGeneration = 0
    private var systemData: [String: Any] = [:]
    private var systemMessage = ""
    private var systemMessageError = false
    private var systemSelection: [String: Any] = [:]
    private var systemConfirmation: (String, () -> Void)?
    private var systemApps: [NSRunningApplication] = []
    private var systemApp: NSRunningApplication?
    private var systemAudio: [SystemAudioChoice] = []
    private var systemWindow: AXUIElement?
    private var systemWindowPID: pid_t = 0
    private var systemTargetApp: NSRunningApplication?
    private var systemScreenID: CGDirectDisplayID?
    private var systemLastAwake = -1
    private var quickBrightnessFrame: NSRect?
    private var quickBrightnessID: String?
    private var quickBrightnessPreview: Double?
    private var quickBrightnessButtons: [RangeTapButton] = []
    private var quickVolumeFrame: NSRect?
    private var quickVolumeButtons: [RangeTapButton] = []
    private var quickVolumePreview: Double?
    private var quickVolumeControl: SystemOutputVolume?
    private var quickExpanded: String?
    private var quickIconFrames: [String:NSRect] = [:]
    private var quickIconButtons: [String:RangeTapButton] = [:]
    private var quickStartX: CGFloat = 0
    private var quickStartValue: Double = 0
    private var quickMoved = false
    private var quickDrag: String?
    private var quickLastWrite = Date.distantPast
    private var quickRefresh = Date.distantPast
    private let systemQueue = DispatchQueue(label: "local.dynamicbar.system", qos: .utility)
    private var finderData: [String: Any] = [:]
    private var finderResult: [String: Any] = [:]
    private var finderPage = ""
    private var finderIndex = 0
    private var finderBusy = false
    private var finderPolling = false
    private var finderNext = Date.distantPast
    private var finderConfirmation: (String,String,String,String)?
    private let finderQueue = DispatchQueue(label: "local.dynamicbar.finder", qos: .utility)
    private var context = Context.dashboard
    private var terminal: [String: Any] = [:]
    private var nvimPage = ""
    private var nvimBusy = false
    private var nvimError = ""
    private var nvimConfirm: (String, Any)?
    private var nvimRail: NSRect?
    private var nvimPreview: Double?
    private var nvimDragging = false
    private var nvimButtons: [RangeTapButton] = []
    private var terminalPending = false
    private var terminalNext = Date.distantPast
    private let terminalQueue = DispatchQueue(label: "local.dynamicbar.terminal", qos: .utility)
    private var workPage = ""
    private var workPath = ""
    private var workIndex = 0
    private var workData: [String: Any] = [:]
    private var workBusy = false
    private var workError = ""
    private var workGeneration = 0
    private var workConfirmation: (String, String, [String])?
    private var workFile: [String: String] = [:]
    private var processHistory: [Double?] = []
    private var processIdentity = ""
    private var selectedProcess: [String: Any] = [:]
    private var serialData: [String: Any] = [:]
    private var serialBusy = false
    private var serialNext = Date.distantPast
    private var serialMonitor = false
    private var serialHex = false
    private var serialOffset = 0
    private var serialSend: String?
    private var serialNotice = ""
    private var serialIndex = 0
    private var baudIndex = 2
    private var serialBaudMenu = false
    private let bauds = [9600, 57600, 115200, 230400, 1200, 2400, 4800, 19200, 38400, 460800, 921600]
    private var terminalLayer: Bool {
        switch overlay {
        case .directory, .git, .process, .project, .tools, .history, .serial, .environment: return true
        default: return false
        }
    }
    private var timer: Timer?
    private var metrics: Metrics?
    private var sampler: Process?
    private var lastStart = Date.distantPast
    private var pendingStatus = false
    private var nextStatus = Date.distantPast
    private var playback = Playback("closed")
    private var coverURL = ""
    private var cover: NSImage?
    private var accent = Palette.green
    private var coverTask: URLSessionDataTask?
    private var activationObserver: NSObjectProtocol?
    private var memorySource: DispatchSourceMemoryPressure?
    private var latestPressureEvent: String?
    private struct TapTarget {
        let frame: NSRect
        let label: String
        let action: () -> Void
    }
    private var targets: [TapTarget] = []
    private var nativeButtons: [BarTapButton] = []
    private var syncPending = false
    private var actionPending = false
    private let mediaQueue = DispatchQueue(label: "local.dynamicbar.spotify", qos: .utility)
    var showSystemBar: (() -> Void)?

    private var inMedia: Bool { overlay == .media }
    private var inStats: Bool { overlay == .cpu || overlay == .memory || overlay == .network || overlay == .thermal }
    private var returnOverlay: Overlay?
    private var volumeSlider: InlineSlider?
    private var seekFrame: NSRect?
    private var volumeFrame: NSRect?
    private var systemFrame: NSRect?
    private var systemButtonFrame: NSRect?
    private var seekButtons: [RangeTapButton] = []
    private var systemButtons: [RangeTapButton] = []
    private var systemButton: RangeTapButton?
    private var volumeExpanded = false
    private var systemExpanded = false
    private var systemHolding = false
    private var systemControl: SystemOutputVolume?
    private var systemValue: Double?
    private var systemStartValue = 0.0
    private var systemStartX: CGFloat = 0
    private var systemDragMoved = false
    private var lastSystemWrite = Date.distantPast
    private var seekDragging = false
    private var volumePreview: Double?
    private var seekPreview: Double?
    private var queuedAdjustment: (String, [String])?
    private var seekIdentity: String?
    private var trackIdentity: String { playback.title + "\u{1F}" + playback.artist + "\u{1F}" + String(playback.duration) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            timer?.invalidate()
            timer = nil
            nativeButtons.forEach { $0.isEnabled = false }
            volumeExpanded = false
            systemExpanded = false
            systemHolding = false
            seekDragging = false
            systemControl = nil
            systemValue = nil
            stopSampler()
            coverTask?.cancel()
            if cover == nil { coverURL = "" }
            memorySource?.cancel()
            memorySource = nil
            latestPressureEvent = nil
            if let token = activationObserver {
                NSWorkspace.shared.notificationCenter.removeObserver(token)
                activationObserver = nil
            }
        } else if timer == nil {
            context = Contexts.current()
            activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                contextNext = .distantPast
                updateContext(Contexts.current())
                needsDisplay = true
            }
            let source = DispatchSource.makeMemoryPressureSource(
                eventMask: [.normal, .warning, .critical], queue: .main)
            source.setEventHandler { [weak self, weakSource = WeakPressureSource(source)] in
                guard let data = weakSource.value?.data else { return }
                self?.latestPressureEvent = data.contains(.critical) ? "critical" :
                    (data.contains(.warning) ? "warning" : "normal")
            }
            memorySource = source
            source.resume()
            let loop = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
            loop.tolerance = 0.1
            RunLoop.main.add(loop, forMode: .common)
            timer = loop
            tick()
        }
    }

    deinit {
        timer?.invalidate()
        coverTask?.cancel()
        memorySource?.cancel()
        if let token = activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        if let sampler, sampler.isRunning { sampler.terminate() }
    }

    private func stopSampler() {
        if let sampler, sampler.isRunning { sampler.terminate() }
        sampler = nil
        lastStart = .distantPast
    }

    private func updateContext(_ next: Context) {
        guard context != next else { return }
        context = next; terminal = [:]; nvimPage = ""; nvimConfirm = nil; nvimError = ""
        finderEpoch += 1; finderData = [:]; finderConfirmation = nil; finderNext = .distantPast
        if !finderBusy { finderPage = ""; finderResult = [:]; finderIndex = 0 }
        terminalNext = .distantPast
        if terminalLayer { setOverlay(nil) }
        if inMedia, let old = returnOverlay,
           [.directory, .git, .process, .project, .tools, .history, .serial, .environment].contains(old) { returnOverlay = nil }
        needsDisplay = true
    }

    private func tick() {
        if closeIdleOverlay() { return }
        // Desktop clicks, window close/minimize and opening a Finder window
        // do not necessarily send an application activation notification.
        if Date() >= contextNext {
            contextNext = Date().addingTimeInterval(0.8)
            if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" || context == .finder {
                updateContext(Contexts.current())
            }
        }
        if overlay == .navigation && (systemPage == "power" || systemPage == "sleep") {
            let value = (SystemAwake.shared.remaining + 59) / 60
            if value != systemLastAwake { systemLastAwake = value; needsDisplay = true }
        }
        if overlay == .navigation && (systemPage.isEmpty || systemPage == "audio") && quickDrag == nil && Date() >= quickRefresh {
            quickRefresh = Date().addingTimeInterval(1)
            needsDisplay = true
        }
        if context == .finder && overlay == nil && !finderBusy && !finderPolling && finderConfirmation == nil && Date() >= finderNext { finderRequest() }
        if overlay == .serial && Date() >= serialNext { serialRequest("status") }
        if context == .terminal && !inMedia && !inStats && overlay != .navigation && overlay != .serial { refreshTerminal() }
        if (overlay == nil && context == .dashboard) || inStats {
            if sampler?.isRunning != true && Date().timeIntervalSince(lastStart) > 5 {
                lastStart = Date()
                let worker = Process()
                worker.executableURL = root.appendingPathComponent("venv/bin/python3")
                worker.arguments = [root.appendingPathComponent("scripts/metrics.py").path]
                worker.standardOutput = FileHandle.nullDevice
                worker.standardError = FileHandle.nullDevice
                if (try? worker.run()) != nil { sampler = worker }
            }
            if let data = try? Data(contentsOf: root.appendingPathComponent("cache/metrics.json")),
               let sample = try? JSONDecoder().decode(Metrics.self, from: data),
               Date().timeIntervalSince1970 - sample.timestamp < 4 {
                metrics = sample
            } else {
                metrics = nil
            }
        }
        if inMedia && !pendingStatus && !seekDragging && Date() >= nextStatus {
            mediaCommand("status")
        }
        if inMedia && systemExpanded && !systemHolding {
            refreshSystemVolume()
        }
        // Terminal panels redraw on new snapshots, user actions or worker replies.
        // Keep the proven media/dashboard tracking and refresh behavior intact.
        if (context == .dashboard && overlay == nil) || inMedia || inStats { needsDisplay = true }
    }

    private func setOverlay(_ value: Overlay?) {
        let openingSystem = value == .navigation && overlay != .navigation
        if value != overlay { resetQuickControls() }
        if openingSystem {
            systemTargetApp = NSWorkspace.shared.frontmostApplication
            systemPage = ""; systemIndex = 0; systemMessage = ""; systemConfirmation = nil
            systemGeneration += 1; systemBusy = false; systemData = [:]
        } else if overlay == .navigation && value != .navigation {
            systemGeneration += 1; systemBusy = false; systemConfirmation = nil
        }

        if value != overlay && value == .serial { serialMonitor=false; serialSend=nil; serialBaudMenu=false; serialNext = .distantPast }
        if value != overlay && (value == .directory || value == .git || value == .process || value == .project || value == .history || value == .environment) {
            workGeneration += 1; workPage = ""; workPath = ""; workIndex = 0
            workData = [:]; workError = ""; workBusy = false; workConfirmation = nil
        }
        overlay = value
        noteOverlayInteraction()
        if context == .terminal && !inMedia { terminalNext = .distantPast }
        volumeExpanded = false
        systemExpanded = false
        systemHolding = false
        seekDragging = false
        systemControl = nil
        systemValue = nil
        volumePreview = nil
        seekPreview = nil
        seekIdentity = nil
        nativeButtons.forEach { $0.isEnabled = false }
        if inMedia { nextStatus = .distantPast }
        if openingSystem { needsDisplay = true }
        needsDisplay = true
        tick()
    }

    private func mediaCommand(_ command: String, _ arguments: [String] = []) {
        // Do not accumulate control commands when Spotify responds slowly.
        if command == "status" {
            guard !pendingStatus, !actionPending else { return }
            pendingStatus = true
        } else {
            if actionPending {
                if command == "volume" || command == "seek" { queuedAdjustment = (command, arguments) }
                return
            }
            actionPending = true
        }
        mediaQueue.async { [weak self] in
            let result: String
            var errorText = ""
            if !FileManager.default.fileExists(atPath: "/Applications/Spotify.app") {
                result = "unavailable"
            } else if command != "open" &&
                NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client").isEmpty {
                result = "closed"
            } else {
                let action = Process()
                let pipe = Pipe()
                action.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                action.arguments = [root.appendingPathComponent("scripts/spotify.applescript").path, command] + arguments
                action.standardOutput = pipe
                let errors = Pipe()
                if command == "seek" { action.standardError = errors }
                else { action.standardError = FileHandle.nullDevice }
                do {
                    try action.run()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    action.waitUntilExit()
                    if command == "seek" {
                        errorText = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                    }
                    result = action.terminationStatus == 0 ?
                        (String(data: data, encoding: .utf8) ?? "unavailable") : "unavailable"
                } catch {
                    result = "unavailable"
                    if command == "seek" { errorText = String(describing: error) }
                }
            }
            if command == "seek" {
                let sample = Playback(result)
                let diagnostic = "\(Date()) requested=\(arguments.first ?? "?")s actual=\(sample.position)s state=\(sample.state)\n\(errorText.prefix(500))\n"
                try? diagnostic.write(to: root.appendingPathComponent("cache/last-seek.txt"), atomically: true, encoding: .utf8)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if command == "status" { pendingStatus = false }
                else { actionPending = false }
                nextStatus = Date().addingTimeInterval(1.5)
                if command == "open" && result == "opened" {
                    nextStatus = .distantPast
                    return
                }
                let oldIdentity = trackIdentity
                playback = Playback(result)
                if oldIdentity != trackIdentity {
                    if queuedAdjustment?.0 == "seek" { queuedAdjustment = nil }
                    seekPreview = nil
                }
                if command == "seek" && !seekDragging && queuedAdjustment?.0 != "seek" { seekPreview = nil }
                if command == "volume" && volumeSlider?.tracking != true { volumePreview = nil }
                if !actionPending, let queued = queuedAdjustment {
                    queuedAdjustment = nil
                    mediaCommand(queued.0, queued.1)
                }
                loadCover(playback.artwork)
                needsDisplay = true
            }
        }
    }

    private func loadCover(_ url: String) {
        guard url != coverURL else { return }
        coverTask?.cancel()
        coverURL = url
        cover = nil
        accent = Palette.green
        guard let input = URL(string: url), input.scheme == "https" else { return }
        coverTask = URLSession.shared.dataTask(with: input) { [weak self] data, _, _ in
            guard let data, data.count < 4_000_000, let image = NSImage(data: data) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, coverURL == url, window != nil else { return }
                cover = image
                let pixel = NSImage(size: NSSize(width: 1, height: 1), flipped: false) { rect in
                    image.draw(in: rect)
                    return true
                }
                if let data = pixel.tiffRepresentation, let rep = NSBitmapImageRep(data: data),
                   let average = rep.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB) {
                    accent = Palette.green.blended(withFraction: 0.28, of: average) ?? Palette.green
                }
                needsDisplay = true
            }
        }
        coverTask?.resume()
    }

    // Native AppKit controls are synchronized after drawing. Reuse the same
    // controls across metric refreshes rather than replacing them during a tap.
    private func scheduleButtonSync() {
        guard !syncPending else { return }
        syncPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.syncPending = false
            guard self.window != nil else { return }
            // Keep the native controls in place throughout AppKit tracking.
            if !self.systemHolding && !self.seekDragging && !self.nvimDragging && self.quickDrag == nil {
                self.syncButtons()
                self.syncMediaControls()
            }
        }
    }

    private func syncButtons() {
        while nativeButtons.count > targets.count {
            nativeButtons.removeLast().removeFromSuperview()
        }
        for (index, target) in targets.enumerated() {
            let button: BarTapButton
            if index < nativeButtons.count {
                button = nativeButtons[index]
            } else {
                button = BarTapButton(frame: target.frame)
                button.title = ""
                button.bezelStyle = .rounded
                button.isBordered = false
                button.setButtonType(.momentaryPushIn)
                button.target = self
                button.action = #selector(nativeTap(_:))
                addSubview(button)
                nativeButtons.append(button)
            }
            if button.frame != target.frame { button.frame = target.frame }
            button.callback = target.action
            button.touchActivity = { [weak self] began in self?.trackOverlayTouch(began) }
            button.setAccessibilityLabel(target.label)
            button.isEnabled = true
        }
    }

    @objc private func nativeTap(_ sender: NSButton) {
        guard let button = sender as? BarTapButton, button.isEnabled else { return }
        noteOverlayInteraction()
        button.callback?()
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.background.setFill()
        bounds.fill()
        targets.removeAll(keepingCapacity: true)
        seekFrame = nil
        nvimRail = nil
        volumeFrame = nil
        systemFrame = nil
        systemButtonFrame = nil
        quickBrightnessFrame = nil; quickBrightnessID = nil; quickVolumeFrame = nil; quickIconFrames.removeAll()
        defer { scheduleButtonSync() }
        let edgeWidth: CGFloat = 48
        let left: CGFloat = inMedia ? 0 : edgeWidth
        let right = edgeWidth
        guard bounds.width >= left + right + 220 else { return }
        let content = NSRect(x: left, y: 0, width: bounds.width - left - right, height: bounds.height)
        let nav = NSRect(x: 0, y: 0, width: left, height: bounds.height)
        let spotify = NSRect(x: content.maxX, y: 0, width: right, height: bounds.height)
        if !inMedia {
            symbol(overlay == nil && nvimPage.isEmpty && (context != .finder || finderPage.isEmpty) ? "line.3.horizontal" : "chevron.left", nav, Palette.text)
            bind(nav, label: "Navigation") { [weak self] _ in
                guard let self else { return }
                if overlay == nil && context == .finder {
                    if finderConfirmation != nil { finderConfirmation = nil; needsDisplay = true; return }
                    if finderPage == "working" { return }
                    if finderPage == "details" { finderPage = "result"; needsDisplay = true; return }
                    if !finderPage.isEmpty { finderPageTo(""); return }
                }
                if overlay == nil && !editor.isEmpty {
                    if nvimConfirm != nil { nvimConfirm = nil; needsDisplay = true; return }
                    if !nvimError.isEmpty { nvimError = ""; needsDisplay = true; return }
                    if !nvimPage.isEmpty { edPage(""); return }
                }
                switch overlay {
                case .navigation where systemConfirmation != nil: systemConfirmation = nil; needsDisplay = true
                case .navigation where quickExpanded != nil: quickExpanded = nil; needsDisplay = true
                case .navigation where !systemPage.isEmpty: systemBack()
                case .serial where serialBaudMenu: serialBaudMenu = false; needsDisplay = true
                case .history, .serial, .environment: setOverlay(.tools)
                default: setOverlay(overlay == nil ? .navigation : nil)
                }
            }
        }
        spotifyMark(in: spotify, color: inMedia ? Palette.green : Palette.text)
        bind(spotify, label: "Spotify") { [weak self] _ in
            guard let self else { return }
            if inMedia { setOverlay(returnOverlay); returnOverlay = nil } else { returnOverlay = overlay; setOverlay(.media) }
        }
        if !inMedia { separator(content.minX) }
        separator(content.maxX)
        switch overlay {
        case .navigation: drawSystemTools(content)
        case .media: drawMedia(content)
        case .cpu, .memory, .network, .thermal: drawDetails(content)
        case .directory, .git, .process, .project, .tools, .history, .serial, .environment: drawTerminalLayer(content)
        case nil:
            switch context {
            case .dashboard: drawDashboard(content)
            case .finder: drawFinder(content)
            case .terminal:
                if editor.isEmpty { drawTerminal(content) } else { drawEditor(content) }
            }
        }
    }

    private func bind(_ rect: NSRect, label: String = "Dynamic Bar action",
                      _ perform: @escaping (CGFloat) -> Void) {
        guard rect.width > 0, rect.height > 0 else { return }
        targets.append(TapTarget(frame: rect, label: label, action: { perform(0.5) }))
    }

    private func finderPageTo(_ page: String) {
        finderPage = page; finderIndex = 0; finderResult = [:]; finderConfirmation = nil; needsDisplay = true
    }
    private func finderRequest(_ op: String = "", _ arg: String = "") {
        guard context == .finder, !finderBusy, !op.isEmpty || !finderPolling else { return }
        let token = finderData["token"] as? String ?? ""
        if !op.isEmpty {
            guard !token.isEmpty, Contexts.current() == .finder else { updateContext(Contexts.current()); return }
        }
        if op.isEmpty { finderPolling = true } else { finderBusy = true }; finderNext = Date().addingTimeInterval(2)
        if !op.isEmpty { finderConfirmation = nil; finderPage = "working"; needsDisplay = true }
        let epoch = finderEpoch
        finderQueue.async { [weak self] in
            let task = Process(), pipe = Pipe()
            task.executableURL = root.appendingPathComponent("venv/bin/python3")
            task.arguments = [root.appendingPathComponent("scripts/terminal.py").path, "finder"] + (op.isEmpty ? [] : [op,token,arg])
            task.standardOutput = pipe; task.standardError = FileHandle.nullDevice
            var result: [String: Any] = ["error":"Finder backend unavailable"]
            if (try? task.run()) != nil {
                let data = pipe.fileHandleForReading.readDataToEndOfFile(); task.waitUntilExit()
                result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? result
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if op.isEmpty { finderPolling = false } else { finderBusy = false }
                if op.isEmpty {
                    guard !finderBusy, context == .finder, epoch == finderEpoch else { return }
                    let changed = (finderData["token"] as? String) != (result["token"] as? String)
                    if changed { finderConfirmation = nil; finderIndex = 0; if finderPage == "convert" { finderPage = "" } }
                    finderData = result
                } else {
                    finderResult = result; finderPage = "result"; finderIndex = 0; finderNext = .distantPast
                }
                needsDisplay = true
            }
        }
    }
    private func finderConfirm(_ op: String, _ arg: String, _ title: String) {
        guard !finderBusy, let token = finderData["token"] as? String else { return }
        finderConfirmation = (op,arg,title,token); needsDisplay = true
    }
    private func finderButtons(_ rect: NSRect, _ items: [(String, () -> Void)]) {
        guard !items.isEmpty else { return }
        let z = columns(rect,items.map { _ in CGFloat(1) }); z.dropFirst().forEach { separator($0.minX) }
        for (i,item) in items.enumerated() { workButton(z[i],item.0,Palette.blue,item.1) }
    }
    private func finderChoices(_ rect: NSRect, _ values: [String], _ action: @escaping (String) -> Void) {
        let start = min(finderIndex,max(0,((max(0,values.count-1))/5)*5))
        let z = columns(rect,[0.45,1,1,1,1,1,0.55]); z.dropFirst().forEach { separator($0.minX) }
        if start > 0 { workButton(z[0],"‹") { [weak self] in self?.finderIndex = max(0,start-5); self?.needsDisplay = true } }
        for j in 0..<5 where start+j < values.count { let v=values[start+j]; workButton(z[j+1],v,Palette.blue) { action(v) } }
        if values.isEmpty { label("No available options",in:z[3],size:11,centered:true,color:Palette.muted) }
        if start+5 < values.count { workButton(z[6],"› \(start/5+1)/\((values.count+4)/5)") { [weak self] in self?.finderIndex = start+5; self?.needsDisplay = true } }
    }
    private func drawFinder(_ rect: NSRect) {
        let rows = finderData["rows"] as? [[String:Any]] ?? []
        let cwd = finderData["cwd"] as? String ?? ""
        if let c = finderConfirmation {
            let z = columns(rect,[5,1,1]); z.dropFirst().forEach { separator($0.minX) }
            terminalTile(z[0],"CONFIRM · \(rows.count) ITEM(S)",c.2,Palette.yellow)
            workButton(z[1],"Cancel") { [weak self] in self?.finderConfirmation = nil; self?.needsDisplay = true }
            workButton(z[2],"Confirm",Palette.green) { [weak self] in
                guard let self, !finderBusy else { return }
                guard finderData["token"] as? String == c.3 else { finderConfirmation = nil; needsDisplay = true; return }
                finderRequest(c.0,c.1)
            }; return
        }
        if finderBusy && finderPage == "working" { terminalTile(rect,"FINDER","Working…",Palette.yellow); return }
        if let error = finderData["error"] as? String, finderPage != "result" {
            let z = columns(rect,[6,1]); terminalTile(z[0],"FINDER",error,Palette.red)
            workButton(z[1],"Retry") { [weak self] in self?.finderNext = .distantPast; self?.finderRequest() }; return
        }
        if finderData["token"] == nil && finderPage != "result" { terminalTile(rect,"FINDER","Reading selection…",Palette.muted); return }
        switch finderPage {
        case "result":
            let z = columns(rect,[4,1,1]); z.dropFirst().forEach { separator($0.minX) }
            let error = finderResult["error"] as? String ?? ""
            let outputs = finderResult["outputs"] as? [String] ?? []
            terminalTile(z[0],outputs.isEmpty ? "FINDER RESULT" : "RESULT · \(outputs.count) ITEM(S)",error.isEmpty ? (finderResult["message"] as? String ?? "Done") : error,error.isEmpty ? Palette.green : Palette.red)
            workButton(z[1],"Details",Palette.blue) { [weak self] in self?.finderPage = "details"; self?.finderIndex = 0; self?.needsDisplay = true }
            workButton(z[2],"Done") { [weak self] in self?.finderPageTo("") }
        case "details":
            let outputs = finderResult["outputs"] as? [String] ?? []
            finderChoices(rect,outputs) { value in NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value,forType:.string) }
        case "convert":
            let values = finderData["formats"] as? [String] ?? []
            finderChoices(rect,values.map { $0.uppercased() }) { [weak self] v in self?.finderConfirm("convert",v.lowercased(),"Convert to \(v) · keep originals") }
        case "archive":
            finderButtons(rect,[ ("ZIP",{ [weak self] in self?.finderConfirm("archive","zip","Create ZIP archive") }), ("TAR",{ [weak self] in self?.finderConfirm("archive","tar","Create TAR archive") }), ("TAR.GZ",{ [weak self] in self?.finderConfirm("archive","tar.gz","Create TAR.GZ archive") }), ("GZ",{ [weak self] in self?.finderConfirm("archive","gz","Compress one file as GZIP") }), ("Extract",{ [weak self] in self?.finderConfirm("extract","","Extract without overwriting") }) ])
        case "rename":
            finderChoices(rect,["Number","Lowercase","Uppercase","Prefix","Suffix","Replace"]) { [weak self] v in self?.finderConfirm("rename",v,"Rename: \(v)" + (["Prefix","Suffix","Replace"].contains(v) ? " · enter text in dialog" : "")) }
        case "open":
            finderChoices(rect,["iTerm2","Neovim","VS Code","Codex","Finder"]) { [weak self] v in self?.finderRequest("open",v) }
        case "path":
            finderButtons(rect,[("Absolute",{ [weak self] in self?.finderRequest("path","Absolute") }),("Relative",{ [weak self] in self?.finderRequest("path","Relative") })])
        case "navigate":
            finderChoices(rect,["Home","Desktop","Downloads","Documents","Parent"]) { [weak self] v in self?.finderRequest("navigate",v) }
        case "checksum":
            finderButtons(rect,[("SHA-256",{ [weak self] in self?.finderRequest("checksum","sha256") }),("MD5",{ [weak self] in self?.finderRequest("checksum","md5") })])
        case "permissions":
            finderChoices(rect,["Exec +","Exec -","Write +","Write -"]) { [weak self] v in self?.finderConfirm("permission",v,"Change owner permission: \(v)") }
        case "more":
            finderButtons(rect,[("Navigate",{ [weak self] in self?.finderPageTo("navigate") }),("Checksum",{ [weak self] in self?.finderPageTo("checksum") }),("Permissions",{ [weak self] in self?.finderPageTo("permissions") }),("Hidden",{ [weak self] in self?.finderRequest("hidden") }),("Info",{ [weak self] in self?.finderRequest("info") })])
        default:
            let z = columns(rect,[2.1,1,1,1,1,1,0.9]); z.dropFirst().forEach { separator($0.minX) }
            let heading = rows.isEmpty ? "FINDER" : "\(rows.count) SELECTED"
            let value = rows.count == 1 ? (rows[0]["name"] as? String ?? "File") : shortPath(cwd)
            terminalTile(z[0],heading,value,Palette.blue) { [weak self] in self?.finderRequest("info") }
            for (i,pair) in [("Open Here","open"),("Convert","convert"),("Archive","archive"),("Rename","rename"),("Path","path"),("More ›","more")].enumerated() {
                workButton(z[i+1],pair.0,pair.1 == "convert" ? Palette.green : Palette.text) { [weak self] in self?.finderPageTo(pair.1) }
            }
        }
    }

    private func refreshTerminal() {
        guard !terminalPending, !workBusy, !nvimBusy, Date() >= terminalNext else { return }
        terminalPending = true
        let requestedOverlay = overlay
        let mode: String
        switch overlay {
        case .project: mode = "project"
        case .process: mode = "process"
        case .tools: mode = "tools"
        case .environment: mode = "environment"
        case .directory: mode = "directory"
        case .git: mode = "git"
        case .history: mode = "session"
        default: mode = "base"
        }
        let interval: TimeInterval = !editor.isEmpty && mode == "base" ? 0.8 : (mode == "tools" || mode == "environment") ? 10 : ((mode == "process" || mode == "project") ? 1 : 2)
        terminalNext = Date().addingTimeInterval(interval)
        terminalQueue.async { [weak self] in
            let task = Process(), pipe = Pipe()
            task.executableURL = root.appendingPathComponent("venv/bin/python3")
            task.arguments = [root.appendingPathComponent("scripts/terminal.py").path, mode]
            task.standardOutput = pipe; task.standardError = FileHandle.nullDevice
            var value: [String: Any] = [:]
            if (try? task.run()) != nil {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                value = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                terminalPending = false
                guard context == .terminal, overlay == requestedOverlay else {
                    terminalNext = .distantPast; return
                }
                if value.isEmpty {
                    terminal = ["ready": false, "hookStatus": "Terminal backend unavailable"]
                    needsDisplay = true; return
                }
                if terminal["tty"] as? String != value["tty"] as? String || terminal["cwd"] as? String != value["cwd"] as? String {
                    workGeneration += 1; workPage = ""; workPath = ""; workIndex = 0
                    workData = [:]; workError = ""; workBusy = false; workConfirmation = nil
                }
                if mode == "process" {
                    let identity = "\(value["tty"] ?? "")|\(value["pid"] ?? "")|\(value["started"] ?? "")"
                    if processIdentity != identity {
                        processHistory = []; processIdentity = identity
                        if overlay == .process { workReset(); selectedProcess = [:] }
                    }
                    if value["running"] as? Bool == true {
                        let count = max(1, (value["cpuCount"] as? NSNumber)?.doubleValue ?? 1)
                        processHistory.append((value["cpu"] as? NSNumber).map { min(100, max(0, $0.doubleValue / count)) })
                        if processHistory.count > 60 { processHistory.removeFirst() }
                    }
                }
                let oldEditor = editor["pid"] as? Int
                let newEditor = (value["nvim"] as? [String:Any])?["pid"] as? Int
                if (editor["buf"] as? Int) != ((value["nvim"] as? [String:Any])?["buf"] as? Int) { nvimConfirm = nil; nvimPreview = nil }
                if oldEditor != newEditor { nvimPage = ""; nvimError = ""; nvimConfirm = nil; nvimPreview = nil; workIndex = 0 }
                let changed = !(terminal as NSDictionary).isEqual(value as NSDictionary)
                terminal = value
                if changed || mode == "project" || mode == "process" { needsDisplay = true }
            }
        }
    }

    private func shellQuote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    private func terminalInsert(_ command: String) {
        guard terminal["ready"] as? Bool == true, terminal["running"] as? Bool != true,
              let tty = terminal["tty"] as? String, !tty.isEmpty,
              !command.contains("\n"), !command.contains("\r") else { return }
        terminalQueue.async {
            let task = Process()
            task.executableURL = root.appendingPathComponent("venv/bin/python3")
            task.arguments = [root.appendingPathComponent("scripts/terminal.py").path, "insert", tty, command]
            task.standardOutput = FileHandle.nullDevice; task.standardError = FileHandle.nullDevice
            if (try? task.run()) != nil { task.waitUntilExit() }
        }
    }
    private func terminalText(_ key: String, _ fallback: String = "—") -> String { terminal[key] as? String ?? fallback }
    private func terminalNumber(_ key: String) -> Double? { (terminal[key] as? NSNumber)?.doubleValue }
    private var gitData: [String: Any] { terminal["git"] as? [String: Any] ?? [:] }
    private func gitText(_ key: String) -> String { gitData[key] as? String ?? "" }
    private func gitCount(_ key: String) -> Int { gitData[key] as? Int ?? 0 }
    private func shortPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path == home ? "~" : (path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path)
    }
    private func terminalTile(_ rect: NSRect, _ heading: String, _ value: String, _ color: NSColor, _ action: (() -> Void)? = nil) {
        title(heading, in: rect)
        label(value, in: NSRect(x: rect.minX+7,y: 12,width: max(0,rect.width-14),height: 16), size: 11, mono: true,color: color)
        if let action { bind(rect, label: heading) { _ in action() } }
    }
    private func terminalActions(_ rect: NSRect, _ items: [(String, String)], color: NSColor = Palette.text) {
        guard !items.isEmpty else { return }
        let zones = columns(rect, items.map { _ in 1 })
        for (i,item) in items.enumerated() {
            if i > 0 { separator(zones[i].minX) }
            label(item.0,in:zones[i],size:11,centered:true,color:color)
            bind(zones[i],label:item.0) { [weak self] _ in self?.terminalInsert(item.1) }
        }
    }
    private var editor: [String: Any] { terminal["nvim"] as? [String: Any] ?? [:] }
    private func edInt(_ key: String, _ fallback: Int = 0) -> Int { (editor[key] as? NSNumber)?.intValue ?? fallback }
    private func edText(_ key: String, _ fallback: String = "—") -> String { editor[key] as? String ?? fallback }
    private func edRows(_ key: String) -> [[String: Any]] { editor[key] as? [[String: Any]] ?? [] }
    private func edPage(_ page: String) { nvimPage = page; workIndex = 0; nvimError = ""; nvimConfirm = nil; needsDisplay = true }
    private func edAction(_ op: String, _ arg: Any = NSNull(), confirm: Bool = false) {
        guard !nvimBusy, !editor.isEmpty else { return }
        if confirm { nvimConfirm = (op,arg); needsDisplay = true; return }
        guard let tty = terminal["tty"] as? String,
              let data = try? JSONSerialization.data(withJSONObject: arg, options: [.fragmentsAllowed]),
              let raw = String(data: data, encoding: .utf8) else { return }
        let pid = edInt("pid"), buf = edInt("buf")
        nvimBusy = true; nvimError = ""; needsDisplay = true
        terminalQueue.async { [weak self] in
            let task = Process(), pipe = Pipe()
            task.executableURL = root.appendingPathComponent("venv/bin/python3")
            task.arguments = [root.appendingPathComponent("scripts/terminal.py").path,"nvim-action",tty,String(pid),String(buf),op,raw]
            task.standardOutput = pipe; task.standardError = FileHandle.nullDevice
            var error = "Editor backend unavailable"
            if (try? task.run()) != nil {
                let bytes = pipe.fileHandleForReading.readDataToEndOfFile(); task.waitUntilExit()
                if let result = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] { error = result["error"] as? String ?? "Invalid response" }
            }
            let responseError = error
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }; nvimBusy = false
                if edInt("pid") == pid { nvimError = responseError }
                terminalNext = .distantPast; needsDisplay = true
            }
        }
    }
    private func edButtons(_ rect: NSRect, _ items: [(String, () -> Void)]) {
        let z = columns(rect, items.map { _ in CGFloat(1) }); z.dropFirst().forEach { separator($0.minX) }
        for (i,item) in items.enumerated() { workButton(z[i],item.0,Palette.blue,item.1) }
    }
    private func edJump(_ row: [String: Any]) { edAction("jump",["line":row["line"] as? Int ?? 1,"col":row["col"] as? Int ?? 0]) }
    private func drawEditor(_ rect: NSRect) {
        if nvimBusy { terminalTile(rect,"NEOVIM","Working…",Palette.yellow); return }
        if let request = nvimConfirm {
            let z = columns(rect,[3,1,1]); terminalTile(z[0],"CONFIRM",request.0,Palette.yellow)
            workButton(z[1],"Cancel") { [weak self] in self?.nvimConfirm = nil; self?.needsDisplay = true }
            workButton(z[2],"Confirm",Palette.green) { [weak self] in self?.nvimConfirm = nil; self?.edAction(request.0,request.1) }; return
        }
        if !nvimError.isEmpty {
            let z = columns(rect,[6,1]); terminalTile(z[0],"NEOVIM",nvimError,Palette.red)
            workButton(z[1],"OK") { [weak self] in self?.nvimError = ""; self?.needsDisplay = true }; return
        }
        switch nvimPage {
        case "diagnostics":
            let rows = edRows("diagnostics"); let i = min(workIndex,max(0,rows.count-1)); let z = columns(rect,[0.5,5,0.5,1,1])
            workButton(z[0],"‹") { [weak self] in self?.workIndex = max(0,i-1); self?.needsDisplay = true }
            let d = rows.isEmpty ? [:] : rows[i]; terminalTile(z[1],rows.isEmpty ? "DIAGNOSTICS" : "\(i+1)/\(rows.count) · Ln \(d["line"] ?? 0) · \(d["source"] ?? "")",d["message"] as? String ?? "No diagnostics",(d["severity"] as? Int == 1) ? Palette.red : Palette.yellow)
            workButton(z[2],"›") { [weak self] in self?.workIndex = min(max(0,rows.count-1),i+1); self?.needsDisplay = true }
            if !rows.isEmpty { workButton(z[3],"Jump",Palette.blue) { [weak self] in self?.edJump(d) }; workButton(z[4],"Fix",Palette.green) { [weak self] in self?.edAction("jump",["line":d["line"] as? Int ?? 1,"col":d["col"] as? Int ?? 0,"fix":true]) } }
        case "buffers":
            let rows = edRows("buffers"); workList(rect,rows.map { ($0["active"] as? Bool == true ? "• " : "") + ($0["name"] as? String ?? "[No name]") + ($0["modified"] as? Bool == true ? " [+]" : "") },color:Palette.blue) { [weak self] i in self?.edAction("buffer",rows[i]["id"] as? Int ?? 0) }
        case "close":
            let rows = edRows("buffers"); workList(rect,rows.map { ($0["name"] as? String ?? "[No name]") + ($0["modified"] as? Bool == true ? " [+]" : "") },color:Palette.yellow) { [weak self] i in self?.edAction("close",rows[i]["id"] as? Int ?? 0,confirm:true) }
        case "symbols", "marks":
            let rows = edRows(nvimPage); workList(rect,rows.map { "\($0["name"] ?? "") · \($0["line"] ?? 0)" },color:Palette.violet) { [weak self] i in self?.edJump(rows[i]) }
        case "lsps":
            let rows = edRows("lsps"); workList(rect,rows.map { $0["name"] as? String ?? "—" },color:Palette.green) { _ in }
        case "git":
            edButtons(rect,[("Prev hunk",{ [weak self] in self?.edAction("git","prev") }),("Next hunk",{ [weak self] in self?.edAction("git","next") }),("Preview",{ [weak self] in self?.edAction("git","preview") }),("Stage",{ [weak self] in self?.edAction("git","stage",confirm:true) }),("Blame",{ [weak self] in self?.edAction("git","blame") })])
        case "windows":
            let rows = edRows("windows"); workList(rect,rows.map { $0["name"] as? String ?? "Window" },color:Palette.blue) { [weak self] i in self?.edAction("window",rows[i]["id"] as? Int ?? 0) }
        case "registers":
            let rows = edRows("registers"); workList(rect,rows.map { "\($0["name"] ?? "") · Paste" },color:Palette.violet) { [weak self] i in self?.edAction("register",rows[i]["name"] as? String ?? "",confirm:true) }
        case "undos":
            let rows = edRows("undos"); workList(rect,rows.map { (($0["id"] as? Int ?? -1) == edInt("undo") ? "• " : "") + "Undo \($0["id"] ?? 0)" },color:Palette.yellow) { [weak self] i in self?.edAction("undo",rows[i]["id"] as? Int ?? 0,confirm:true) }
        case "search":
            let d = editor["search"] as? [String:Any] ?? [:]; let z = columns(rect,[3,1,1]); terminalTile(z[0],"SEARCH","\(d["current"] ?? 0)/\(d["total"] ?? 0)",Palette.blue)
            workButton(z[1],"Prev") { [weak self] in self?.edAction("search","prev") }; workButton(z[2],"Next") { [weak self] in self?.edAction("search","next") }
        case "splits":
            edButtons(rect,[("Windows",{ [weak self] in self?.edPage("windows") }),("Horizontal",{ [weak self] in self?.edAction("split","horizontal") }),("Vertical",{ [weak self] in self?.edAction("split","vertical") }),("Close",{ [weak self] in self?.edAction("split","close",confirm:true) })])
        case "debug":
            if editor["dap"] as? Bool != true { terminalTile(rect,"DEBUG","nvim-dap not installed",Palette.muted) }
            else { edButtons(rect,[("Breakpoint",{ [weak self] in self?.edAction("debug","breakpoint") }),("Continue",{ [weak self] in self?.edAction("debug","continue") }),("Over",{ [weak self] in self?.edAction("debug","over") }),("Into",{ [weak self] in self?.edAction("debug","into") }),("Out",{ [weak self] in self?.edAction("debug","out") })]) }
        case "map":
            let total = max(1,edInt("total")), line = edInt("line",1); let z = columns(rect,[1.5,6,1]); terminalTile(z[0],edText("file"),"\(line)/\(total)",Palette.blue)
            let rail = NSRect(x:z[1].minX+8,y:13,width:max(1,z[1].width-16),height:4)
            let value = nvimPreview ?? Double(line-1)/Double(max(1,total-1)); drawRail(fraction:value,in:rail,color:Palette.blue)
            for d in edRows("diagnostics") { let l = d["line"] as? Int ?? 1; let x = rail.minX + rail.width * CGFloat(Double(max(0,l-1))/Double(max(1,total-1))); ((d["severity"] as? Int == 1) ? Palette.red : Palette.yellow).setFill(); NSRect(x:x,y:5,width:2,height:6).fill() }
            nvimRail = z[1]; workButton(z[2],"End") { [weak self] in self?.edAction("jump",["line":total,"col":0]) }
        case "file":
            let z = columns(rect,[2,1,1,1,1]); terminalTile(z[0],edText("ft"),"Ln \(edInt("line")) : \(edInt("col"))",Palette.blue)
            workButton(z[1],"Save",Palette.green) { [weak self] in self?.edAction("save") }; workButton(z[2],"Minimap") { [weak self] in self?.edPage("map") }; workButton(z[3],"Files") { [weak self] in self?.edAction("files") }; workButton(z[4],"Close buf") { [weak self] in self?.edPage("close") }
        case "tools":
            edButtons(rect,[("Symbols",{ [weak self] in self?.edPage("symbols"); self?.edAction("symbols") }),("Format",{ [weak self] in self?.edAction("format") }),("LSP",{ [weak self] in self?.edPage("lsps") }),("Marks",{ [weak self] in self?.edPage("marks") }),("Search",{ [weak self] in self?.edPage("search") }),("More ›",{ [weak self] in self?.edPage("more") })])
        case "more":
            edButtons(rect,[("Registers",{ [weak self] in self?.edPage("registers") }),("Undo",{ [weak self] in self?.edPage("undos") }),("Splits",{ [weak self] in self?.edPage("splits") }),("Run",{ [weak self] in self?.edAction("run",confirm:true) }),("Debug",{ [weak self] in self?.edPage("debug") }),("Color",{ [weak self] in self?.edPage("color") })])
        case "color":
            let c = edText("color",""); let rgb = Int(c.dropFirst(),radix:16); let z = columns(rect,[3,1]); terminalTile(z[0],"CURSOR COLOR",c.isEmpty ? "No HEX/RGB color" : c,Palette.text)
            if let rgb { Palette.color(rgb).setFill(); z[1].insetBy(dx:8,dy:4).fill() }
        default:
            let z = columns(rect,[1.6,0.8,1.35,1.2,0.8,0.8]); z.dropFirst().forEach { separator($0.minX) }
            let counts = editor["counts"] as? [Int] ?? [0,0,0,0]; let errors = counts.first ?? 0; let warnings = counts.count>1 ? counts[1] : 0
            let mode = edText("mode"); let modes = ["n":"NORMAL","i":"INSERT","v":"VISUAL","V":"V-LINE","R":"REPLACE","c":"COMMAND","t":"TERMINAL"]
            terminalTile(z[0],edText("ft").uppercased(),edText("file") + (editor["modified"] as? Bool == true ? " [+]" : ""),Palette.blue) { [weak self] in self?.edPage("file") }
            terminalTile(z[1],"MODE",modes[mode] ?? mode,mode == "i" ? Palette.yellow : Palette.green)
            terminalTile(z[2],"DIAGNOSTICS","E\(errors) · W\(warnings)",errors>0 ? Palette.red : Palette.green) { [weak self] in self?.edPage("diagnostics") }
            let g = editor["git"] as? [String:Any] ?? [:]; terminalTile(z[3],g["head"] as? String ?? "GIT","+\(g["added"] ?? 0) ~\(g["changed"] ?? 0) −\(g["removed"] ?? 0)",Palette.green) { [weak self] in self?.edPage("git") }
            workButton(z[4],"Buffers",Palette.blue) { [weak self] in self?.edPage("buffers") }; workButton(z[5],"Tools",Palette.violet) { [weak self] in self?.edPage("tools") }
        }
    }

    private func drawTerminal(_ rect: NSRect) {
        let zones = columns(rect,[1.8,1.25,1.25,0.75,0.65]); zones.dropFirst().forEach { separator($0.minX) }
        let ready = terminal["ready"] as? Bool == true
        let branch = gitText("branch")
        terminalTile(zones[0],"DIRECTORY",ready ? shortPath(terminalText("cwd")) : terminalText("hookStatus", "Waiting for iTerm2"),Palette.blue) { [weak self] in self?.setOverlay(.directory) }
        terminalTile(zones[1],"GIT",branch.isEmpty ? "—" : "\(branch) M\(gitCount("modified")) ↑\(gitCount("ahead"))",Palette.green) { [weak self] in self?.setOverlay(.git) }
        let command = terminalText("command", "")
        let running = terminal["running"] as? Bool == true
        let duration = terminalNumber("duration") ?? 0
        let processText = command.isEmpty ? "Idle" : (running ? "\(command) \(Int(duration))s" : "\(command) · \(terminalText("exit"))")
        terminalTile(zones[2],"PROCESS",ready ? processText : "—",running ? Palette.yellow : (terminalText("exit") == "0" ? Palette.green : Palette.muted)) { [weak self] in self?.setOverlay(.process) }
        terminalTile(zones[3],"PROJECT",terminalText("project").isEmpty ? "Other" : terminalText("project"),Palette.violet) { [weak self] in self?.setOverlay(.project) }
        terminalTile(zones[4],"TOOLS","Open",Palette.text) { [weak self] in self?.setOverlay(.tools) }
    }
    private func workspaceRequest(_ operation: String, _ args: [String], page: String) {
        guard !workBusy, terminal["ready"] as? Bool == true else { return }
        let tty = terminal["tty"] as? String ?? "", cwd = terminal["cwd"] as? String ?? ""
        workBusy = true; workError = ""; workPage = page; workIndex = 0
        workConfirmation = nil; workData = [:]; needsDisplay = true
        let generation = workGeneration
        terminalQueue.async { [weak self] in
            let task = Process(), pipe = Pipe()
            task.executableURL = root.appendingPathComponent("venv/bin/python3")
            task.arguments = [root.appendingPathComponent("scripts/terminal.py").path, "workspace", operation, tty, cwd] + args
            task.standardOutput = pipe; task.standardError = FileHandle.nullDevice
            var result: [String: Any] = ["error": "Backend unavailable"]
            if (try? task.run()) != nil {
                let data = pipe.fileHandleForReading.readDataToEndOfFile(); task.waitUntilExit()
                result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? result
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, workGeneration == generation else { return }
                workBusy = false; workData = result; workError = result["error"] as? String ?? ""
                terminalNext = .distantPast; needsDisplay = true
            }
        }
    }
    private func workButton(_ rect: NSRect, _ text: String, _ color: NSColor = Palette.text, _ action: @escaping () -> Void) {
        label(text, in: rect.insetBy(dx: 3, dy: 0), size: 11, centered: true, color: color)
        bind(rect, label: text) { _ in action() }
    }
    private func workReset() {
        workGeneration += 1; workBusy = false; workPage = ""; workIndex = 0; workError = ""; workData = [:]; workConfirmation = nil; needsDisplay = true
    }
    private func workFolders(_ path: String) {
        workPath = path; workspaceRequest("folders", [path], page: "folders")
    }
    private func workConfirm(_ title: String, _ operation: String, _ args: [String]) {
        workConfirmation = (title, operation, args); needsDisplay = true
    }
    private func workConfirmationBar(_ rect: NSRect) -> Bool {
        guard let confirmation = workConfirmation else { return false }
        let zones = columns(rect, [4,1,1]); zones.dropFirst().forEach { separator($0.minX) }
        label(confirmation.0, in: zones[0], size: 11, centered: true, color: Palette.yellow)
        workButton(zones[1], "Cancel") { [weak self] in self?.workConfirmation = nil; self?.needsDisplay = true }
        workButton(zones[2], "Confirm", Palette.green) { [weak self] in
            guard let self else { return }
            if confirmation.1 == "cd" {
                if let path = confirmation.2.first { terminalInsert("cd -- " + shellQuote(path)) }
                workConfirmation = nil; needsDisplay = true
            } else { workspaceRequest(confirmation.1, confirmation.2, page: "result") }
        }
        return true
    }
    private func workStatusBar(_ rect: NSRect) -> Bool {
        if workConfirmationBar(rect) { return true }
        if workBusy || !workError.isEmpty {
            let zones = columns(rect, [5,1]); separator(zones[1].minX)
            label(workBusy ? "Working…" : workError, in: zones[0], size: 11, centered: true, color: workBusy ? Palette.blue : Palette.red)
            workButton(zones[1], "Back") { [weak self] in self?.workReset() }
            return true
        }
        return false
    }
    private func workList(_ rect: NSRect, _ rows: [String], color: NSColor, _ select: @escaping (Int) -> Void) {
        let pageSize = 4
        let start = min(workIndex, max(0, (max(0, rows.count-1)/pageSize)*pageSize))
        let zones = columns(rect, [0.5,1.5,1.5,1.5,1.5,0.5]); zones.dropFirst().forEach { separator($0.minX) }
        let page = start / pageSize + 1
        let pages = max(1, (rows.count + pageSize - 1) / pageSize)
        if start > 0 {
            workButton(zones[0], "‹", Palette.text) { [weak self] in self?.workIndex = max(0,start-pageSize); self?.needsDisplay = true }
        } else {
            label("‹", in: zones[0], size: 11, centered: true, color: Palette.muted)
        }
        for j in 0..<pageSize where start+j < rows.count {
            let index = start+j
            workButton(zones[j+1], rows[index], color) { select(index) }
        }
        if rows.isEmpty { label("No items", in: zones[2], size: 11, centered: true, color: Palette.muted) }
        let nextZone = zones[5]
        let canAdvance = start + pageSize < rows.count
        label("\(page)/\(pages)", in: NSRect(x: nextZone.minX, y: 0, width: nextZone.width, height: 13), size: 8, centered: true, mono: true, color: Palette.muted)
        label("›", in: NSRect(x: nextZone.minX, y: 13, width: nextZone.width, height: 15), size: 12, centered: true, color: canAdvance ? Palette.text : Palette.muted)
        if canAdvance { bind(nextZone, label: "Next page") { [weak self] _ in self?.workIndex = start+pageSize; self?.needsDisplay = true } }
    }
    private func drawDirectoryWorkspace(_ rect: NSRect, cwd: String) {
        if workStatusBar(rect) { return }
        let path = workPath.isEmpty ? cwd : workPath
        if workPage == "folders" || workPage == "recent" {
            let rows = workData["rows"] as? [[String:String]] ?? []
            let zones = columns(rect, [0.75, 5, 0.85, 0.85]); zones.dropFirst().forEach { separator($0.minX) }
            workButton(zones[0], "Up") { [weak self] in self?.workFolders(URL(fileURLWithPath: path).deletingLastPathComponent().path) }
            workList(zones[1], rows.map { $0["name"] ?? "—" }, color: Palette.blue) { [weak self] i in
                if let selected = rows[i]["path"] { self?.workFolders(selected) }
            }
            workButton(zones[2], "Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
            workButton(zones[3], "Use folder", Palette.green) { [weak self] in self?.workConfirm("cd to " + path, "cd", [path]) }
            return
        }
        let parts = URL(fileURLWithPath: cwd).pathComponents
        let shown = Array(parts.suffix(4)); let offset = parts.count - shown.count
        let zones = columns(rect, shown.map { _ in CGFloat(1.3) } + [1,1,1,1]); zones.dropFirst().forEach { separator($0.minX) }
        for (i, part) in shown.enumerated() {
            let parent = NSString.path(withComponents: Array(parts.prefix(offset+i+1)))
            workButton(zones[i], part, Palette.blue) { [weak self] in self?.workFolders(parent) }
        }
        let n = shown.count
        workButton(zones[n], "Folders", Palette.blue) { [weak self] in self?.workFolders(cwd) }
        workButton(zones[n+1], "Recent", Palette.yellow) { [weak self] in self?.workPath = cwd; self?.workspaceRequest("recent", [], page: "recent") }
        workButton(zones[n+2], "Root") { [weak self] in guard let self else { return }; workFolders(gitText("root").isEmpty ? cwd : gitText("root")) }
        workButton(zones[n+3], "Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: cwd)) }
    }
    private func drawGitWorkspace(_ rect: NSRect) {
        if workStatusBar(rect) { return }
        let repo = gitText("root")
        guard !repo.isEmpty else { label("No Git repository", in: rect, size: 12, centered: true); return }
        if workPage == "result" || workPage == "diff" {
            let text = workData["output"] as? String ?? "No output"
            let lines = text.components(separatedBy: .newlines).flatMap { line -> [String] in
                if line.isEmpty { return [" "] }
                let chars = Array(line); return stride(from: 0, to: chars.count, by: 85).map { String(chars[$0..<min($0+85,chars.count)]) }
            }
            let idx = min(workIndex, max(0,lines.count-1)); let zones = columns(rect,[0.45,5,0.45,0.8,0.8])
            workButton(zones[0], "‹") { [weak self] in self?.workIndex = max(0,idx-1); self?.needsDisplay = true }
            terminalTile(zones[1], "\(idx+1)/\(lines.count)", lines.isEmpty ? "—" : lines[idx], Palette.text)
            workButton(zones[2], "›") { [weak self] in self?.workIndex = min(lines.count-1,idx+1); self?.needsDisplay = true }
            workButton(zones[3], "Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
            workButton(zones[4], "Back") { [weak self] in self?.workReset() }
            return
        }
        if workPage == "file" {
            let path = workFile["path"] ?? ""; let xy = workFile["xy"] ?? "??"
            let zones = columns(rect,[3,1,1,1,1,1]); zones.dropFirst().forEach { separator($0.minX) }
            terminalTile(zones[0], xy, path, Palette.yellow)
            workButton(zones[1], "Diff") { [weak self] in self?.workspaceRequest("diff", [repo,path], page: "diff") }
            workButton(zones[2], "Stage", Palette.green) { [weak self] in self?.workConfirm("Stage " + path,"stage",[repo,path]) }
            workButton(zones[3], "Unstage") { [weak self] in self?.workConfirm("Unstage " + path,"unstage",[repo,path]) }
            workButton(zones[4], "Reveal") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: repo).appendingPathComponent(path)]) }
            workButton(zones[5], "Back") { [weak self] in self?.workPage = "files"; self?.needsDisplay = true }
            return
        }
        if workPage == "files" || workPage == "branches" || workPage == "log" {
            let zones = columns(rect,[0.75,6]); separator(zones[1].minX)
            workButton(zones[0], "Back") { [weak self] in self?.workReset() }
            if workPage == "files" {
                let files = workData["rows"] as? [[String:String]] ?? []
                workList(zones[1], files.map { ($0["xy"] ?? "") + " " + ($0["name"] ?? "") }, color: Palette.yellow) { [weak self] i in self?.workFile = files[i]; self?.workPage = "file"; self?.needsDisplay = true }
            } else if workPage == "branches" {
                let branches = workData["branches"] as? [String] ?? []
                workList(zones[1], branches, color: Palette.green) { [weak self] i in self?.workConfirm("Switch to " + branches[i], "switch", [repo,branches[i]]) }
            } else {
                let logs = workData["logs"] as? [String] ?? []
                workList(zones[1], logs, color: Palette.text) { [weak self] i in self?.workData["output"] = logs[i]; self?.workPage = "result"; self?.workIndex = 0; self?.needsDisplay = true }
            }
            return
        }
        let zones = columns(rect,[1.5,1.45,0.8,0.9,0.7,0.65,0.65,0.65]); zones.dropFirst().forEach { separator($0.minX) }
        terminalTile(zones[0], gitText("branch"), "↑\(gitCount("ahead")) ↓\(gitCount("behind"))", Palette.green)
        terminalTile(zones[1], "CHANGES", "M\(gitCount("modified")) A\(gitCount("added")) ?\(gitCount("untracked"))", Palette.yellow)
        workButton(zones[2], "Files") { [weak self] in self?.workspaceRequest("git-info", [], page: "files") }
        workButton(zones[3], "Branches") { [weak self] in self?.workspaceRequest("git-info", [], page: "branches") }
        workButton(zones[4], "Log") { [weak self] in self?.workspaceRequest("git-info", [], page: "log") }
        for (i, op) in ["fetch","pull","push"].enumerated() {
            workButton(zones[i+5], op.capitalized) { [weak self] in self?.workConfirm(op.capitalized + " " + repo, op, [repo]) }
        }
    }
    private func drawProcessWorkspace(_ rect: NSRect) {
        if workStatusBar(rect) { return }
        let running = terminal["running"] as? Bool == true
        let rows = terminal["processes"] as? [[String: Any]] ?? []
        if workPage == "result" {
            let zones = columns(rect,[5,1])
            label(workData["output"] as? String ?? "Signal sent", in: zones[0], size: 11, centered: true, color: Palette.green)
            workButton(zones[1], "Back") { [weak self] in self?.workReset() }
            return
        }
        if workPage == "process-list" {
            let zones = columns(rect,[0.8,6]); separator(zones[1].minX)
            workButton(zones[0], "Back") { [weak self] in self?.workReset() }
            workList(zones[1], rows.map { row in
                let cpu = (row["cpu"] as? NSNumber)?.doubleValue ?? 0
                return "\(row["name"] ?? "?") · \(row["pid"] ?? "?") · \(Int(cpu))%"
            }, color: Palette.blue) { [weak self] i in
                self?.selectedProcess = rows[i]; self?.workPage = "process-item"; self?.needsDisplay = true
            }
            return
        }
        if workPage == "process-item" {
            let pid = selectedProcess["pid"] as? NSNumber
            let born = selectedProcess["created"] as? NSNumber
            let row = rows.first { ($0["pid"] as? NSNumber) == pid && ($0["created"] as? NSNumber) == born }
            let zones = columns(rect,[2,1,1,1,1]); zones.dropFirst().forEach { separator($0.minX) }
            terminalTile(zones[0], row == nil ? "EXITED" : "PID \(pid?.stringValue ?? "—") · \(row?["status"] ?? "")", selectedProcess["name"] as? String ?? "Process", Palette.blue)
            if running, row != nil, let pid, let born,
               let shell = terminal["pid"] as? NSNumber, let started = terminal["started"] as? NSNumber {
                for (i, op) in ["suspend","resume","terminate"].enumerated() {
                    workButton(zones[i+1], op.capitalized, i == 2 ? Palette.red : (i == 0 ? Palette.yellow : Palette.green)) { [weak self] in
                        self?.workConfirm("\(op.capitalized) PID \(pid)", "process-signal", [op,pid.stringValue,born.stringValue,shell.stringValue,started.stringValue])
                    }
                }
            }
            workButton(zones[4], "Back") { [weak self] in self?.workPage = "process-list"; self?.needsDisplay = true }
            return
        }
        let zones = columns(rect,[1.8,1.1,1.5,1,0.9]); zones.dropFirst().forEach { separator($0.minX) }
        let command = terminalText("command", "")
        let exit = terminalText("exit", "")
        terminalTile(zones[0], running ? "RUNNING" : (command.isEmpty ? "SHELL IDLE" : "EXIT \(exit)"), command.isEmpty ? "Idle" : command, running ? Palette.blue : (exit == "0" ? Palette.green : (exit.isEmpty ? Palette.muted : Palette.red)))
        terminalTile(zones[1], "ELAPSED", String(format:"%.1f s",terminalNumber("duration") ?? 0), Palette.yellow)
        let count = max(1, terminalNumber("cpuCount") ?? 1)
        let cpuText = terminalNumber("cpu").map { String(format:"%.0f%% core / %.1f%% all",$0,min(100,max(0,$0/count))) } ?? "—"
        label(cpuText, in: NSRect(x:zones[2].minX+7,y:1,width:max(1,zones[2].width-14),height:11), size: 9, mono: true, color: Palette.blue)
        graph(processHistory, min: 0, max: 100, in: NSRect(x:zones[2].minX+7,y:13,width:max(1,zones[2].width-14),height:14), color: Palette.blue)
        terminalTile(zones[3], "RSS", terminalNumber("ram").map { String(format:"%.0f MB",$0) } ?? "—", Palette.violet)
        workButton(zones[4], "Tree \(rows.count)") { [weak self] in self?.workPage = "process-list"; self?.workIndex = 0; self?.needsDisplay = true }
    }
    private func drawProjectWorkspace(_ rect: NSRect) {
        if workStatusBar(rect) { return }
        let folder = terminalText("projectRoot", "")
        let kind = terminalText("project", "")
        let actions = terminal["projectActions"] as? [String] ?? []
        let job = terminal["job"] as? [String:Any] ?? [:]
        let status = job["status"] as? String ?? ""
        let id = job["id"] as? String ?? ""
        let running = status == "running" || status == "starting"
        if workPage == "project-log" {
            let text = workData["output"] as? String ?? "No output"
            let lines = text.components(separatedBy: .newlines).flatMap { line -> [String] in
                let chars = Array(line); return chars.isEmpty ? [" "] : stride(from:0,to:chars.count,by:85).map { String(chars[$0..<min($0+85,chars.count)]) }
            }
            let idx = min(workIndex,max(0,lines.count-1)); let z = columns(rect,[0.5,5,0.5,0.8,0.8,0.8])
            workButton(z[0], "‹") { [weak self] in self?.workIndex = max(0,idx-1); self?.needsDisplay = true }
            terminalTile(z[1], "LOG \(idx+1)/\(lines.count)", lines.isEmpty ? "—" : lines[idx], Palette.text)
            workButton(z[2], "›") { [weak self] in self?.workIndex = min(max(0,lines.count-1),idx+1); self?.needsDisplay = true }
            workButton(z[3], "Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text,forType:.string) }
            workButton(z[4], "Refresh") { [weak self] in self?.workspaceRequest("project-log",[folder,id],page:"project-log") }
            workButton(z[5], "Back") { [weak self] in self?.workReset() }
            return
        }
        if kind.isEmpty { label("No supported project", in:rect,size:12,centered:true); return }
        if workPage == "project-actions" && !running {
            let z = columns(rect,[0.8,6]); workButton(z[0], "Back") { [weak self] in self?.workReset() }
            workList(z[1],actions,color:Palette.violet) { [weak self] i in self?.workConfirm(actions[i]+" · "+folder,"project-start",[folder,actions[i]]) }
            return
        }
        let z = columns(rect,[1.6,1.8,1,0.8,0.8]); z.dropFirst().forEach { separator($0.minX) }
        terminalTile(z[0],kind.uppercased(),URL(fileURLWithPath:folder).lastPathComponent,Palette.violet)
        let name = job["action"] as? String ?? "No task"
        let color = running ? Palette.blue : (status == "success" ? Palette.green : (status == "failed" || status == "lost" ? Palette.red : Palette.muted))
        terminalTile(z[1],status.isEmpty ? "IDLE" : status.uppercased(),name,color)
        let started = (job["started"] as? NSNumber)?.doubleValue
        let end = (job["finished"] as? NSNumber)?.doubleValue ?? Date().timeIntervalSince1970
        let elapsed = started.map { String(format:"%.1fs",max(0,end-$0)) } ?? "—"
        let exit = (job["exit"] as? NSNumber)?.stringValue
        terminalTile(z[2],running ? "ELAPSED" : (exit.map { "EXIT \($0)" } ?? "ELAPSED"),elapsed,Palette.yellow)
        if !id.isEmpty { workButton(z[3], "Logs") { [weak self] in self?.workspaceRequest("project-log",[folder,id],page:"project-log") } }
        if running { workButton(z[4], "Cancel",Palette.red) { [weak self] in self?.workConfirm("Cancel "+name,"project-cancel",[folder,id]) } }
        else { workButton(z[4], "Actions",Palette.green) { [weak self] in self?.workPage = "project-actions"; self?.workIndex = 0; self?.needsDisplay = true } }
    }

    private func drawHistoryWorkspace(_ rect: NSRect) {
        if workStatusBar(rect) { return }
        if workPage == "history-item" {
            let z = columns(rect,[4,1,1,1]); z.dropFirst().forEach { separator($0.minX) }
            let command = workPath
            terminalTile(z[0],"SELECTED COMMAND",command,Palette.blue)
            workButton(z[1],"Paste",Palette.green) { [weak self] in self?.terminalInsert(command); self?.workPage = "history-list"; self?.needsDisplay = true }
            workButton(z[2],"Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(command,forType:.string) }
            workButton(z[3],"Back") { [weak self] in self?.workPage = "history-list"; self?.needsDisplay = true }
            return
        }
        let z = columns(rect,[1,6]); separator(z[1].minX)
        workButton(z[0],workPage.isEmpty ? "Load history" : "Refresh") { [weak self] in self?.workspaceRequest("history-list",[],page:"history-list") }
        guard workPage == "history-list" else { label("Local zsh history · up to 100 commands",in:z[1],size:11,centered:true); return }
        let rows = workData["commands"] as? [String] ?? []
        workList(z[1],rows,color:Palette.blue) { [weak self] i in self?.workPath = rows[i]; self?.workPage = "history-item"; self?.needsDisplay = true }
    }

    private func drawEnvironmentWorkspace(_ rect: NSRect) {
        if workStatusBar(rect) { return }
        if workPage == "env-item" {
            let z = columns(rect,[3,3,1,1]); z.dropFirst().forEach { separator($0.minX) }
            terminalTile(z[0],workFile["name"] ?? "TOOL",workFile["version"] ?? "—",Palette.violet)
            terminalTile(z[1],"EXECUTABLE",shortPath(workFile["path"] ?? ""),Palette.blue)
            workButton(z[2],"Copy path") { [weak self] in if let path = self?.workFile["path"] { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(path,forType:.string) } }
            workButton(z[3],"Back") { [weak self] in self?.workPage = "env-list"; self?.needsDisplay = true }
            return
        }
        if workPage == "env-list" {
            let z = columns(rect,[1,6,1]); separator(z[1].minX); separator(z[2].minX)
            workButton(z[0],"Back") { [weak self] in self?.workReset() }
            let rows = workData["rows"] as? [[String:String]] ?? []
            workList(z[1],rows.map { $0["name"] ?? "—" },color:Palette.violet) { [weak self] i in self?.workFile = rows[i]; self?.workPage = "env-item"; self?.needsDisplay = true }
            workButton(z[2],"Refresh") { [weak self] in self?.workspaceRequest("environment-list",[],page:"env-list") }
            return
        }
        let zones=columns(rect,[1,1.2,0.65,1,1]); zones.dropFirst().forEach { separator($0.minX) }
        terminalTile(zones[0],"SHELL","zsh \(terminalText("zsh"))",Palette.blue)
        let v=terminalText("venv", ""), c=terminalText("conda", "")
        terminalTile(zones[1],"ENVIRONMENT",v.isEmpty ? (c.isEmpty ? "None" : URL(fileURLWithPath:c).lastPathComponent) : URL(fileURLWithPath:v).lastPathComponent,Palette.green)
        terminalTile(zones[2],"ARCH",terminalText("arch"),Palette.yellow)
        let langs=terminal["languages"] as? [String:String] ?? [:]
        terminalTile(zones[3],"PYTHON",langs["python3"] ?? "—",Palette.violet)
        workButton(zones[4],"Toolchains",Palette.violet) { [weak self] in self?.workspaceRequest("environment-list",[],page:"env-list") }
    }

    private func serialRequest(_ operation: String, _ args: [String: Any] = [:]) {
        guard !serialBusy else { return }
        serialBusy = true
        var req = args; req["op"] = operation
        SerialWorker.shared.request(req) { [weak self] value in
            guard let self else { return }
            serialBusy = false; serialData = value; serialNext = Date().addingTimeInterval(value["connected"] as? Bool == true ? 0.5 : 2); needsDisplay = true
        }
    }
    private func drawSerialWorkspace(_ rect: NSRect) {
        let connected = serialData["connected"] as? Bool == true
        let error = serialData["error"] as? String ?? ""
        let ports = serialData["ports"] as? [[String:String]] ?? []
        func number(_ key: String) -> Double { (serialData[key] as? NSNumber)?.doubleValue ?? 0 }
        if serialBaudMenu && !connected {
            let sorted = bauds.sorted()
            let z = columns(rect, Array(repeating: CGFloat(1), count: sorted.count))
            z.dropFirst().forEach { separator($0.minX) }
            for (i, baud) in sorted.enumerated() {
                workButton(z[i], String(baud), baud == bauds[baudIndex] ? Palette.green : Palette.text) { [weak self] in
                    guard let self, let index = bauds.firstIndex(of: baud) else { return }
                    baudIndex = index; serialBaudMenu = false; needsDisplay = true
                }
            }
            return
        }
        if let pending = serialSend {
            let z = columns(rect,[4,1,1]); z.dropFirst().forEach { separator($0.minX) }
            terminalTile(z[0], "SEND CLIPBOARD UTF-8", pending.replacingOccurrences(of:"\n",with:" ↵ "), Palette.yellow)
            workButton(z[1],"Cancel") { [weak self] in self?.serialSend = nil; self?.needsDisplay = true }
            workButton(z[2],"Send",Palette.green) { [weak self] in self?.serialSend = nil; self?.serialRequest("send",["text":pending]) }
            return
        }
        if serialMonitor {
            let z = columns(rect,[0.65,0.5,4,0.5,0.8,0.8]); z.dropFirst().forEach { separator($0.minX) }
            let text = serialData[serialHex ? "hex" : "text"] as? String ?? ""
            let lines = serialHex ? stride(from:0,to:text.count,by:60).map { i in String(text.dropFirst(i).prefix(60)) } : text.components(separatedBy:.newlines).filter { !$0.isEmpty }.flatMap { line in stride(from:0,to:line.count,by:80).map { i in String(line.dropFirst(i).prefix(80)) } }
            let idx = max(0,lines.count-1-min(serialOffset,max(0,lines.count-1)))
            workButton(z[0],serialHex ? "HEX" : "TXT",Palette.blue) { [weak self] in guard let self else { return }; serialHex.toggle(); serialOffset=0; needsDisplay=true }
            workButton(z[1],"‹") { [weak self] in self?.serialOffset=min(max(0,lines.count-1),(self?.serialOffset ?? 0)+1); self?.needsDisplay=true }
            terminalTile(z[2],"RX \(lines.isEmpty ? 0 : idx+1)/\(lines.count)",lines.isEmpty ? "Waiting for data…" : lines[idx],Palette.text)
            workButton(z[3],"›") { [weak self] in self?.serialOffset=max(0,(self?.serialOffset ?? 0)-1); self?.needsDisplay=true }
            workButton(z[4],"Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text,forType:.string) }
            workButton(z[5],"Back") { [weak self] in self?.serialMonitor=false; self?.needsDisplay=true }
            return
        }
        if connected {
            let z = columns(rect,[1.45,1.1,1.1,0.75,0.75,0.65,0.9]); z.dropFirst().forEach { separator($0.minX) }
            terminalTile(z[0],(!serialNotice.isEmpty || !error.isEmpty) ? "SERIAL ERROR" : "CONNECTED", (!serialNotice.isEmpty || !error.isEmpty) ? (serialNotice.isEmpty ? error : serialNotice) : "\(Int(number("baud"))) · \(URL(fileURLWithPath:serialData["path"] as? String ?? "").lastPathComponent)",(!serialNotice.isEmpty || !error.isEmpty) ? Palette.red : Palette.green)
            terminalTile(z[1],"RX \(Int(number("rx"))) B",speed(number("rxRate")),Palette.blue)
            terminalTile(z[2],"TX \(Int(number("tx"))) B",speed(number("txRate")),Palette.yellow)
            workButton(z[3],"Monitor") { [weak self] in self?.serialMonitor=true; self?.serialOffset=0; self?.needsDisplay=true }
            workButton(z[4],"Send",Palette.blue) { [weak self] in
                guard let self, let text=NSPasteboard.general.string(forType:.string), !text.isEmpty, text.utf8.count<=1024 else { self?.serialNotice="Clipboard must contain 1–1024 bytes"; self?.needsDisplay=true; return }
                serialNotice=""; serialSend=text; needsDisplay=true
            }
            workButton(z[5],"Clear") { [weak self] in self?.serialRequest("clear") }
            workButton(z[6],"Stop",Palette.red) { [weak self] in self?.serialRequest("disconnect") }
        } else {
            let z = columns(rect,[2.3,1.05,0.95,0.75,0.8]); z.dropFirst().forEach { separator($0.minX) }
            let chosen = ports.isEmpty ? nil : ports[serialIndex % ports.count]
            terminalTile(z[0],chosen?["name"] ?? "SERIAL DEVICE",error.isEmpty ? (chosen?["path"] ?? (serialBusy ? "Scanning…" : "No ports")) : error,error.isEmpty ? Palette.yellow : Palette.red) { [weak self] in self?.serialIndex += 1; self?.needsDisplay=true }
            terminalTile(z[1],"BAUD RATE",String(bauds[baudIndex]),Palette.blue) { [weak self] in guard let self else { return }; serialBaudMenu=true; needsDisplay=true }
            if let path=chosen?["path"], !error.contains("pyserial missing") { workButton(z[2],"Connect",Palette.green) { [weak self] in guard let self else { return }; serialNotice=""; serialRequest("connect",["path":path,"baud":bauds[baudIndex]]) } }
            else { label("Connect",in:z[2],size:11,centered:true,color:Palette.muted) }
            workButton(z[3],"Refresh") { [weak self] in self?.serialRequest("refresh") }
            workButton(z[4],"Monitor") { [weak self] in self?.serialMonitor=true; self?.serialOffset=0; self?.needsDisplay=true }
        }
    }

    private func drawTerminalLayer(_ rect: NSRect) {
        let cwd = terminalText("cwd", "")
        let ready = terminal["ready"] as? Bool == true
        switch overlay {
        case .directory:
            guard ready else { label(terminalText("hookStatus", "Waiting for iTerm2"), in: rect, size: 12, centered: true); return }
            drawDirectoryWorkspace(rect, cwd: cwd)
        case .git:
            guard ready else { label(terminalText("hookStatus", "Waiting for iTerm2"), in: rect, size: 12, centered: true); return }
            drawGitWorkspace(rect)
        case .process:
            guard ready else { label(terminalText("hookStatus", "Waiting for iTerm2"), in: rect, size: 12, centered: true); return }
            drawProcessWorkspace(rect)
        case .project:
            guard ready else { label(terminalText("hookStatus", "Waiting for iTerm2"), in: rect, size: 12, centered: true); return }
            drawProjectWorkspace(rect)
        case .tools:
            let zones=columns(rect,[1,1.2,1.1,1.3]); zones.dropFirst().forEach { separator($0.minX) }
            let entries: [(String,Overlay,NSColor)]=[("History",.history,Palette.blue),("USB / Serial",.serial,Palette.yellow),("Environment",.environment,Palette.text)]
            for (i,e) in entries.enumerated() { label(e.0,in:zones[i],size:12,centered:true,color:e.2); bind(zones[i],label:e.0) { [weak self] _ in self?.setOverlay(e.1) } }
            let size=terminalNumber("size").map { ByteCountFormatter.string(fromByteCount:Int64($0),countStyle:.file) } ?? "—"
            terminalTile(zones[3],"DIRECTORY SIZE",size,Palette.green)
        case .history:
            guard ready else { label(terminalText("hookStatus", "Waiting for iTerm2"), in:rect,size:12,centered:true); return }
            drawHistoryWorkspace(rect)
        case .environment:
            guard ready else { label(terminalText("hookStatus", "Waiting for iTerm2"), in:rect,size:12,centered:true); return }
            drawEnvironmentWorkspace(rect)
        case .serial: drawSerialWorkspace(rect)
        default: break
        }
    }

    private func systemPageTo(_ page: String, load: String? = nil, preserve: Bool = false) {
        resetQuickControls()
        systemGeneration += 1; systemBusy = false; systemPage = page; systemIndex = 0
        systemConfirmation = nil; systemMessage = ""; systemMessageError = false
        if !preserve { systemData = [:]; systemSelection = [:] }
        if page == "apps" {
            systemApps = NSWorkspace.shared.runningApplications.filter {
                $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != getpid() && $0.bundleIdentifier != "com.hegenberg.BetterTouchTool"
            }.sorted { ($0.localizedName ?? "").localizedCaseInsensitiveCompare($1.localizedName ?? "") == .orderedAscending }
        } else if page == "audio-in" || page == "audio-out" {
            systemAudio = SystemAudioChoice.choices(input:page == "audio-in")
        } else if page == "windows" {
            systemTargetApp = NSWorkspace.shared.frontmostApplication
            systemWindowPID = systemTargetApp?.processIdentifier ?? 0
            systemWindow = AXIsProcessTrusted() && systemWindowPID > 0 ? DesktopFocus.focused(systemWindowPID) : nil
        }
        if let load { systemRequest(load) }

        needsDisplay = true
    }
    private func systemBack() {
        if !systemMessage.isEmpty { systemMessage = ""; needsDisplay = true; return }
        if systemBusy { return }
        switch systemPage {
        case "display-detail": systemPageTo("display-list",load:"brightness")
        case "display-list": systemPageTo("displays",load:"brightness")
        case "audio-in", "audio-out": systemPageTo("audio")
        case "sleep": systemPageTo("power",load:"power")
        case "disk-detail": systemPageTo("storage",load:"storage")
        case "app-detail": systemPageTo("apps")
        case "service-detail": systemPageTo("services",load:"services")
        case "network-dns": systemPageTo("network",load:"network")
        default: systemPageTo("")
        }
    }
    private func systemRequest(_ op: String, _ args: [String] = [], merge: Bool = false) {
        guard overlay == .navigation, !systemBusy else { return }
        systemBusy = true; systemMessage = ""; systemConfirmation = nil; needsDisplay = true
        let generation = systemGeneration
        systemQueue.async { [weak self] in
            let task = Process(), pipe = Pipe()
            task.executableURL = root.appendingPathComponent("venv/bin/python3")
            task.arguments = [root.appendingPathComponent("scripts/terminal.py").path, "system", op] + args
            task.standardOutput = pipe; task.standardError = FileHandle.nullDevice
            var result: [String: Any] = ["error":"System backend unavailable"]
            if (try? task.run()) != nil {
                let data = pipe.fileHandleForReading.readDataToEndOfFile(); task.waitUntilExit()
                result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? result
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, overlay == .navigation, systemGeneration == generation else { return }
                systemBusy = false
                if op == "brightness-set" { quickBrightnessPreview = nil }
                let info = result.filter { $0.key != "message" && $0.key != "error" }
                if merge { for (key,value) in info { systemData[key] = value } }
                else if !info.isEmpty { systemData = info }
                if let error = result["error"] as? String, !error.isEmpty { systemNotice(error, error:true) }
                else if op != "brightness-set", let message = result["message"] as? String, !message.isEmpty { systemNotice(message) }
                needsDisplay = true
            }
        }
    }
    private func systemNotice(_ message: String, error: Bool = false) {
        systemMessage = message; systemMessageError = error; needsDisplay = true
    }
    private func systemConfirm(_ text: String, _ action: @escaping () -> Void) {
        systemConfirmation = (text,action); needsDisplay = true
    }
    private func systemSettings(_ section: String) {
        let path: String
        switch section {
        case "display": path = "com.apple.Displays-Settings.extension"
        case "audio": path = "com.apple.Sound-Settings.extension"
        case "network": path = "com.apple.Network-Settings.extension"
        case "battery": path = "com.apple.Battery-Settings.extension"
        case "storage": path = "com.apple.settings.Storage"
        default: path = ""
        }
        if let url = URL(string:"x-apple.systempreferences:"+path), NSWorkspace.shared.open(url) { return }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.apple.systempreferences") { NSWorkspace.shared.open(url) }
        else { systemNotice("System Settings unavailable",error:true) }
    }
    private func systemCopy(_ value: String) {
        guard !value.isEmpty, value != "—" else { return }
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(value,forType:.string) { systemNotice("Copied") }
    }
    private func systemString(_ key: String, fallback: String = "—") -> String {
        if let s = systemData[key] as? String, !s.isEmpty { return s }
        if let n = systemData[key] as? NSNumber { return n.stringValue }
        return fallback
    }
    private func systemBytes(_ value: Any?) -> String {
        guard let number = value as? NSNumber else { return "—" }
        return ByteCountFormatter.string(fromByteCount:number.int64Value,countStyle:.file)
    }
    private func systemList(_ rect: NSRect, _ names: [String], color: NSColor = Palette.blue, choose: @escaping (Int) -> Void) {
        let count = 4, pages = max(1,(names.count+count-1)/count)
        let index = min(max(0,systemIndex),max(0,(pages-1)*count))
        let z = columns(rect,[0.46,1,1,1,1,0.56]); z.dropFirst().forEach { separator($0.minX) }
        if index > 0 { workButton(z[0],"‹") { [weak self] in self?.systemIndex = max(0,index-count); self?.needsDisplay = true } }
        else { label("‹",in:z[0],size:11,centered:true,color:Palette.muted) }
        for i in 0..<count where index+i < names.count { workButton(z[i+1],names[index+i],color) { choose(index+i) } }
        if names.isEmpty { label("No items",in:z[2],size:11,centered:true,color:Palette.muted) }
        label("\(index/count+1)/\(pages)",in:NSRect(x:z[5].minX,y:0,width:z[5].width,height:13),size:8,centered:true,mono:true,color:Palette.muted)
        label("›",in:NSRect(x:z[5].minX,y:13,width:z[5].width,height:15),size:12,centered:true,color:index+count < names.count ? Palette.text : Palette.muted)
        if index+count < names.count { bind(z[5],label:"Next page") { [weak self] _ in self?.systemIndex = index+count; self?.needsDisplay = true } }
    }
    private func drawSystemTools(_ rect: NSRect) {
        if let confirmation = systemConfirmation {
            let z = columns(rect,[5,1,1]); z.dropFirst().forEach { separator($0.minX) }
            terminalTile(z[0],"CONFIRM",confirmation.0,Palette.yellow)
            workButton(z[1],"Cancel") { [weak self] in self?.systemConfirmation = nil; self?.needsDisplay = true }
            workButton(z[2],"Confirm",Palette.green) { [weak self] in self?.systemConfirmation = nil; confirmation.1(); self?.needsDisplay = true }
            return
        }
        if systemBusy && !["", "displays", "display-detail"].contains(systemPage) { terminalTile(rect,"SYSTEM TOOLS", "Working…",Palette.yellow); return }
        if !systemMessage.isEmpty {
            let z = columns(rect,[6,1]); separator(z[1].minX)
            terminalTile(z[0],systemMessageError ? "ERROR" : "SYSTEM TOOLS",systemMessage,systemMessageError ? Palette.red : Palette.green)
            workButton(z[1],"OK") { [weak self] in self?.systemMessage = ""; self?.needsDisplay = true }; return
        }
        switch systemPage {
        case "":
            if let expanded = quickExpanded {
                let z = columns(rect,[0.55,5.5,1.15,1.15]); z.dropFirst().forEach { separator($0.minX) }
                symbol(expanded == "brightness" ? "sun.max" : "speaker.wave.2",z[0],expanded == "brightness" ? Palette.yellow : Palette.blue)
                bind(z[0],label:"Close slider") { [weak self] _ in self?.quickExpanded = nil; self?.needsDisplay = true }
                if expanded == "brightness" { drawQuickBrightness(z[1],id:builtInDisplayID()) }
                else { drawQuickVolume(z[1]) }
                workButton(z[2],expanded == "brightness" ? "Displays" : "Audio",Palette.blue) { [weak self] in
                    self?.systemPageTo(expanded == "brightness" ? "displays" : "audio",load:expanded == "brightness" ? "brightness" : nil)
                }
                workButton(z[3],"Done") { [weak self] in self?.quickExpanded = nil; self?.needsDisplay = true }
            } else {
                let items: [(String,String,String?,NSColor)] = [("Displays","displays","brightness",Palette.blue),("Audio","audio",nil,Palette.blue),("Network","network","network",Palette.green),("Power","power","power",Palette.yellow),("Storage","storage","storage",Palette.blue),("Apps","apps",nil,Palette.violet),("Services","services","services",Palette.violet),("Windows","windows",nil,Palette.text),("More ›","more",nil,Palette.text)]
                let z = columns(rect,[0.6,0.6,1,1,1,1,1,1,1,1,1]); z.dropFirst().forEach { separator($0.minX) }
                symbol("sun.max",z[0],Palette.yellow); quickIconFrames["brightness"] = z[0]
                symbol("speaker.wave.2",z[1],Palette.blue); quickIconFrames["volume"] = z[1]
                for (i,e) in items.enumerated() { workButton(z[i+2],e.0,e.3) { [weak self] in self?.systemPageTo(e.1,load:e.2) } }
            }
        case "displays":
            let z = columns(rect,[3.4,1.4,1,1]); z.dropFirst().forEach { separator($0.minX) }
            drawQuickBrightness(z[0], id: builtInDisplayID())
            workButton(z[1],"Monitors ›",Palette.blue) { [weak self] in self?.systemPageTo("display-list",load:"brightness") }
            workButton(z[2],"Settings") { [weak self] in self?.systemSettings("display") }
            workButton(z[3],"Refresh") { [weak self] in self?.systemRequest("brightness",merge:true) }
        case "display-list":
            let screens = NSScreen.screens
            let z = columns(rect,[5,1,1]); z.dropFirst().forEach { separator($0.minX) }
            systemList(z[0],screens.map { "\($0.localizedName) · \(Int($0.frame.width))×\(Int($0.frame.height))" }) { [weak self] i in
                guard let self, screens.indices.contains(i), let n = screens[i].deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return }
                systemScreenID = n.uint32Value; systemPageTo("display-detail",preserve:true)
            }
            workButton(z[1],"Settings") { [weak self] in self?.systemSettings("display") }
            workButton(z[2],"Refresh") { [weak self] in self?.systemPageTo("display-list",load:"brightness") }
        case "display-detail":
            guard let id = systemScreenID, let screen = NSScreen.screens.first(where:{ ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }) else {
                terminalTile(rect,"DISPLAYS","Display disconnected · Back",Palette.red); return
            }
            let modes = CGDisplayCopyDisplayMode(id)
            let resolution = modes.map { "\($0.pixelWidth)×\($0.pixelHeight) px" } ?? "\(Int(screen.frame.width))×\(Int(screen.frame.height)) pt"
            let z = columns(rect,[2.1,3.4,1.1,1.0]); z.dropFirst().forEach { separator($0.minX) }
            terminalTile(z[0],screen.localizedName,resolution,Palette.blue)
            drawQuickBrightness(z[1], id:id)
            workButton(z[2],"Settings") { [weak self] in self?.systemSettings("display") }
            workButton(z[3],"Refresh") { [weak self] in self?.systemRequest("brightness",merge:true) }
        case "audio":
            let output = SystemAudioChoice.choices(input:false).first(where:{$0.selected})?.name ?? "—"
            let input = SystemAudioChoice.choices(input:true).first(where:{$0.selected})?.name ?? "—"
            let z = columns(rect,[1.7,1.7,3.1,1]); z.dropFirst().forEach { separator($0.minX) }
            terminalTile(z[0],"OUTPUT",output,Palette.blue) { [weak self] in self?.systemPageTo("audio-out") }
            terminalTile(z[1],"INPUT",input,Palette.violet) { [weak self] in self?.systemPageTo("audio-in") }
            drawQuickVolume(z[2])
            workButton(z[3],"Settings") { [weak self] in self?.systemSettings("audio") }
        case "audio-in", "audio-out":
            let input = systemPage == "audio-in", rows = systemAudio
            let z = columns(rect,[6,1]); separator(z[1].minX)
            systemList(z[0],rows.map { ($0.selected ? "● " : "")+$0.name }) { [weak self] i in
                guard let self, rows.indices.contains(i) else { return }
                if SystemAudioChoice.select(rows[i],input:input) {
                    systemAudio = SystemAudioChoice.choices(input:input)
                    systemNotice(systemAudio.contains(where:{$0.id==rows[i].id && $0.selected}) ? rows[i].name+" selected" : "Switch requested · refresh to check")
                } else { systemNotice("Audio device changed or unavailable",error:true) }
            }
            workButton(z[1],"Refresh") { [weak self] in self?.systemPageTo(input ? "audio-in" : "audio-out") }
        case "network":
            let z = columns(rect,[1.5,1.4,1.0,0.9,0.8,0.9,0.7]); z.dropFirst().forEach { separator($0.minX) }
            terminalTile(z[0],"IP · "+systemString("interface"),systemString("ip"),Palette.blue) { [weak self] in guard let self else { return }; systemCopy(systemString("ip")) }
            terminalTile(z[1],"GATEWAY",systemString("gateway"),Palette.text) { [weak self] in guard let self else { return }; systemCopy(systemString("gateway")) }
            let wifi = systemString("wifiState")
            terminalTile(z[2],"WI-FI",wifi,wifi == "On" ? Palette.green : Palette.muted) { [weak self] in
                guard let self, let iface = systemData["wifi"] as? String, !iface.isEmpty, ["On","Off"].contains(wifi) else { return }
                let desired = wifi == "On" ? "Off" : "On"
                systemConfirm("Turn Wi-Fi \(desired.lowercased())?") { [weak self] in self?.systemRequest("wifi",[iface,desired],merge:true) }
            }
            workButton(z[3],"DNS",Palette.blue) { [weak self] in self?.systemPageTo("network-dns",preserve:true) }
            workButton(z[4],"Test",Palette.green) { [weak self] in self?.systemRequest("net-test",merge:true) }
            workButton(z[5],"Settings") { [weak self] in self?.systemSettings("network") }
            workButton(z[6],"↻") { [weak self] in self?.systemRequest("network") }
        case "network-dns":
            let dns = systemData["dns"] as? [String] ?? []
            let z = columns(rect,[6,1]); separator(z[1].minX)
            systemList(z[0],dns) { [weak self] i in if dns.indices.contains(i) { self?.systemCopy(dns[i]) } }
            workButton(z[1],"Copy all") { [weak self] in self?.systemCopy(dns.joined(separator:"\n")) }
        case "power":
            let z = columns(rect,[1.1,1.4,0.8,1.1,1,1.1,0.75,0.55]); z.dropFirst().forEach { separator($0.minX) }
            terminalTile(z[0],systemString("source"),systemData["percent"] is NSNumber ? systemString("percent")+"%" : "—",Palette.green)
            terminalTile(z[1],systemString("state"),systemString("remaining"),Palette.blue)
            terminalTile(z[2],"CYCLES",systemString("cycles"),Palette.text)
            terminalTile(z[3],"CAPACITY EST.",systemData["capacityEstimate"] is NSNumber ? systemString("capacityEstimate")+"%" : "—",Palette.yellow)
            terminalTile(z[4],"BATTERY W",systemString("watts"),Palette.blue)
            let remaining = SystemAwake.shared.remaining
            terminalTile(z[5],"IDLE SLEEP",remaining > 0 ? "\((remaining+59)/60) min" : "Normal",remaining > 0 ? Palette.yellow : Palette.text) { [weak self] in self?.systemPageTo("sleep",preserve:true) }
            workButton(z[6],"Settings") { [weak self] in self?.systemSettings("battery") }
            workButton(z[7],"↻") { [weak self] in self?.systemRequest("power") }
        case "sleep":
            let remaining = SystemAwake.shared.remaining
            let z = columns(rect,[2,1,1,1,1]); z.dropFirst().forEach { separator($0.minX) }
            terminalTile(z[0],"PREVENT IDLE SLEEP",remaining > 0 ? "\((remaining+59)/60) min left" : "Off",remaining > 0 ? Palette.yellow : Palette.muted)
            for (i,mins) in [30,60,120].enumerated() {
                workButton(z[i+1],"\(mins) min",Palette.blue) { [weak self] in
                    if SystemAwake.shared.start(mins) { self?.systemNotice("Sleep timer started · \(mins) min") }
                    else { self?.systemNotice("caffeinate failed",error:true) }
                }
            }
            workButton(z[4],"Stop",Palette.green) { [weak self] in SystemAwake.shared.stop(); self?.needsDisplay = true }
        case "storage":
            let rows = systemData["rows"] as? [[String:Any]] ?? []
            let z = columns(rect,[6,1]); separator(z[1].minX)
            systemList(z[0],rows.map { ($0["name"] as? String ?? "Volume")+" · "+systemBytes($0["free"]) }) { [weak self] i in
                guard let self, rows.indices.contains(i) else { return }
                systemSelection = rows[i]; systemPageTo("disk-detail",preserve:true)
            }
            workButton(z[1],"Refresh") { [weak self] in self?.systemRequest("storage") }
        case "disk-detail":
            let row = systemSelection, mount = row["mount"] as? String ?? "", device = row["device"] as? String ?? ""
            let z = columns(rect,[2,1,1,1,1,1]); z.dropFirst().forEach { separator($0.minX) }
            terminalTile(z[0],"VOLUME",row["name"] as? String ?? "—",Palette.blue)
            terminalTile(z[1],"FREE",systemBytes(row["free"]),Palette.green)
            terminalTile(z[2],"USED",systemBytes(row["used"]),Palette.yellow)
            terminalTile(z[3],"TOTAL",systemBytes(row["total"]),Palette.text)
            workButton(z[4],"Open") { if !mount.isEmpty { NSWorkspace.shared.open(URL(fileURLWithPath:mount)) } }
            if mount.hasPrefix("/Volumes/") && device.hasPrefix("/dev/disk") {
                workButton(z[5],"Unmount",Palette.yellow) { [weak self] in
                    self?.systemConfirm("Unmount "+(row["name"] as? String ?? "volume")+"? (not forced)") { [weak self] in
                        guard let self else { return }; systemPageTo("storage",preserve:true); systemRequest("unmount",[mount,device])
                    }
                }
            } else { workButton(z[5],"Settings") { [weak self] in self?.systemSettings("storage") } }
        case "apps":
            let apps = systemApps.filter {!$0.isTerminated}
            let z = columns(rect,[6,1]); separator(z[1].minX)
            systemList(z[0],apps.map { $0.localizedName ?? $0.bundleIdentifier ?? "App" },color:Palette.violet) { [weak self] i in
                guard let self, apps.indices.contains(i) else { return }; systemApp = apps[i]; systemPageTo("app-detail",preserve:true)
            }
            workButton(z[1],"Refresh") { [weak self] in self?.systemPageTo("apps") }
        case "app-detail":
            guard let app = systemApp, !app.isTerminated else { terminalTile(rect,"APPS","App closed · Back",Palette.muted); return }
            let z = columns(rect,[3,1,1]); z.dropFirst().forEach { separator($0.minX) }
            terminalTile(z[0],"PID \(app.processIdentifier)",app.localizedName ?? "App",Palette.violet)
            workButton(z[1],"Activate",Palette.blue) { [weak self] in
                if !app.activate(options:[.activateAllWindows]) { self?.systemNotice("Activation rejected",error:true) }
            }
            if app.bundleIdentifier != "com.apple.finder" && app.bundleIdentifier != "com.apple.loginwindow" && app.bundleIdentifier != "com.apple.dock" {
                workButton(z[2],"Quit…",Palette.yellow) { [weak self] in
                    self?.systemConfirm("Quit \(app.localizedName ?? "app") normally?") { [weak self] in
                        guard !app.isTerminated else { self?.systemNotice("App already closed"); return }
                        if app.terminate() { self?.systemNotice("Quit requested · unsaved work may prompt") }
                        else { self?.systemNotice("Quit rejected",error:true) }
                    }
                }
            }
        case "services":
            let rows = systemData["rows"] as? [[String:Any]] ?? []
            let z = columns(rect,[6,1]); separator(z[1].minX)
            systemList(z[0],rows.map { ($0["name"] as? String ?? "—")+" · "+($0["status"] as? String ?? "—") },color:Palette.violet) { [weak self] i in
                guard let self, rows.indices.contains(i) else { return }; systemSelection = rows[i]; systemPageTo("service-detail",preserve:true)
            }
            workButton(z[1],"Refresh") { [weak self] in self?.systemRequest("services") }
        case "service-detail":
            let row = systemSelection, name = row["name"] as? String ?? "", status = row["status"] as? String ?? "—"
            let z = columns(rect,[2.7,1,1,1]); z.dropFirst().forEach { separator($0.minX) }
            terminalTile(z[0],status.uppercased(),name,Palette.violet)
            for (i,verb) in ["start","stop","restart"].enumerated() {
                workButton(z[i+1],verb.capitalized,verb == "stop" ? Palette.yellow : Palette.blue) { [weak self] in
                    let note = verb == "start" || verb == "restart" ? " · launch at login" : ""
                    self?.systemConfirm("\(verb.capitalized) \(name)\(note)?") { [weak self] in
                        guard let self else { return }; systemPageTo("services",preserve:true); systemRequest("service",[name,verb])
                    }
                }
            }
        case "windows":
            let z = columns(rect,[1.65,1,1,1,1,1.25]); z.dropFirst().forEach { separator($0.minX) }
            terminalTile(z[0],"ACTIVE WINDOW",systemWindow == nil ? "No AX window" : (systemTargetApp?.localizedName ?? "—"),Palette.blue)
            if let window = systemWindow {
                for (i,kind) in ["Left","Right","Max","Center","Next screen"].enumerated() {
                    workButton(z[i+1],kind,Palette.blue) { [weak self] in
                        guard let self else { return }
                        if let error = DesktopFocus.layout(pid:systemWindowPID,expected:window,kind:kind) { systemNotice(error,error:true) }
                        else { systemNotice("Window layout requested") }
                    }
                }
            } else { workButton(z[5],"Retry") { [weak self] in self?.systemPageTo("windows") } }
        case "more":
            let z = columns(rect,[1,1,1,1,1]); z.dropFirst().forEach { separator($0.minX) }
            for (i,entry) in [("CPU",Overlay.cpu),("Memory",Overlay.memory),("Traffic",Overlay.network),("Thermal",Overlay.thermal)].enumerated() {
                workButton(z[i],entry.0,Palette.blue) { [weak self] in self?.setOverlay(entry.1) }
            }
            workButton(z[4],"macOS Bar") { [weak self] in self?.setOverlay(nil); self?.showSystemBar?() }
        default:
            let items: [(String, String, String?, NSColor)] = [
                ("Displays","displays","brightness",Palette.blue),("Audio","audio",nil,Palette.blue),
                ("Network","network","network",Palette.green),("Power","power","power",Palette.yellow),
                ("Storage","storage","storage",Palette.blue),("Apps","apps",nil,Palette.violet),
                ("Services","services","services",Palette.violet),("Windows","windows",nil,Palette.text),
                ("More ›","more",nil,Palette.text)]
            let zones = columns(rect,items.map { _ in CGFloat(1) }); zones.dropFirst().forEach { separator($0.minX) }
            for (i,e) in items.enumerated() {
                workButton(zones[i],e.0,e.3) { [weak self] in self?.systemPageTo(e.1,load:e.2) }
            }
        }
    }
    private func resetQuickControls() {
        quickDrag = nil; quickExpanded = nil; quickBrightnessPreview = nil; quickVolumePreview = nil
        quickVolumeControl = nil; quickRefresh = .distantPast
    }
    private func builtInDisplayID() -> CGDirectDisplayID? {
        // The laptop panel, not whichever monitor currently has keyboard focus.
        NSScreen.screens.compactMap { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        }.first { CGDisplayIsBuiltin($0) != 0 }
    }
    private func drawQuickSlider(_ rect: NSRect, heading: String, value: Double, color: NSColor, applying: Bool = false) -> NSRect {
        let text = applying ? "APPLYING… \(Int(value.rounded()))%" : "\(Int(value.rounded()))%"
        let right = min(rect.width * 0.48, 105)
        label(heading,in:NSRect(x:rect.minX+9,y:1,width:max(1,rect.width-right-18),height:13),size:9,mono:true,color:Palette.muted)
        label(text,in:NSRect(x:rect.maxX-right-5,y:1,width:right,height:13),size:10,centered:true,mono:true,color:color)
        let rail = NSRect(x:rect.minX+10,y:19,width:max(1,rect.width-20),height:5)
        drawRail(fraction:value/100,in:rail,color:color)
        return NSRect(x:rail.minX,y:0,width:rail.width,height:rect.height)
    }
    private func drawQuickBrightness(_ rect: NSRect, id: CGDirectDisplayID?) {
        guard let id else { terminalTile(rect,"BRIGHTNESS","No built-in display",Palette.muted); return }
        let ident = String(format:"0x%x",id)
        let rows = systemData["rows"] as? [[String:Any]] ?? []
        let actual = NativeDisplayBrightness.read(id) ?? (rows.first { ($0["id"] as? String) == ident }?["percent"] as? NSNumber)?.doubleValue
        guard let actual else {
            let status = systemBusy ? "Reading…" : ((systemData["available"] as? Bool) == false ? "Install brightness" : "Unavailable · Refresh")
            terminalTile(rect,"BRIGHTNESS",status,Palette.muted) { [weak self] in
                guard let self, !systemBusy else { return }
                if systemData["available"] as? Bool == false { systemCopy("brew install brightness") }
                else { systemRequest("brightness",merge:true) }
            }; return
        }
        let frame = drawQuickSlider(rect,heading:"BRIGHTNESS",value:quickBrightnessPreview ?? actual,color:Palette.yellow,applying:systemBusy)
        if !systemBusy || NativeDisplayBrightness.read(id) != nil { quickBrightnessFrame = frame; quickBrightnessID = ident }
    }
    private func drawQuickVolume(_ rect: NSRect) {
        let value = quickVolumePreview ?? SystemOutputVolume.active()?.read()
        guard let value else { terminalTile(rect,"VOLUME","Fixed output",Palette.muted); return }
        quickVolumeFrame = drawQuickSlider(rect,heading:"MAC VOLUME",value:value,color:Palette.blue)
    }
    private func previewQuickBrightness(_ f: Double) {
        quickBrightnessPreview = max(10,min(100,(f*100).rounded()))
        if let ident = quickBrightnessID, let display = UInt32(ident.dropFirst(2),radix:16), let value = quickBrightnessPreview,
           Date().timeIntervalSince(quickLastWrite) >= 0.045, NativeDisplayBrightness.read(display) != nil {
            quickLastWrite = Date(); _ = NativeDisplayBrightness.write(display,value)
        }
        needsDisplay = true; displayIfNeeded()
    }
    private func finishQuickBrightness(_ id: String, _ generation: Int, fraction: Double?) {
        guard quickDrag == "brightness", overlay == .navigation, systemGeneration == generation else { return }
        if let fraction { quickBrightnessPreview = max(10,min(100,(fraction*100).rounded())) }
        let value = quickBrightnessPreview
        quickDrag = nil
        if let value, let display = UInt32(id.dropFirst(2),radix:16), NativeDisplayBrightness.read(display) != nil {
            if !NativeDisplayBrightness.write(display,value) { systemNotice("Native brightness change failed",error:true) }
            quickBrightnessPreview = nil
        } else if let value, !systemBusy { systemRequest("brightness-set",[id,String(Int(value))],merge:true) }
        else { quickBrightnessPreview = nil }
        needsDisplay = true
    }
    private func previewQuickVolume(_ f: Double, final: Bool) {
        guard quickDrag == "volume", let control = quickVolumeControl else { return }
        let value = max(0,min(100,(f*100).rounded()))
        quickVolumePreview = value
        let now = Date()
        if final || now.timeIntervalSince(quickLastWrite) >= 0.035 {
            quickLastWrite = now
            if !control.write(value) { quickVolumePreview = control.read(); quickVolumeControl = nil }
        }
        needsDisplay = true; displayIfNeeded()
    }
    private func finishQuickVolume(_ fraction: Double?) {
        guard quickDrag == "volume" else { return }
        if let f = fraction ?? quickVolumePreview.map({ $0/100 }) { previewQuickVolume(f,final:true) }
        let failed = quickVolumeControl == nil
        quickDrag = nil; quickVolumePreview = nil; quickVolumeControl = nil
        if failed { systemNotice("Output changed or volume unavailable",error:true) }
        needsDisplay = true
    }
    private func beginQuickIcon(_ kind: String, _ x: CGFloat) -> Bool {
        guard overlay == .navigation, systemPage.isEmpty, quickDrag == nil else { return false }
        if kind == "brightness" {
            guard let id = builtInDisplayID(), let value = NativeDisplayBrightness.read(id) ?? ((systemData["rows"] as? [[String:Any]])?.first { ($0["id"] as? String) == String(format:"0x%x",id) }?["percent"] as? NSNumber)?.doubleValue else {
                quickExpanded = kind; needsDisplay = true; systemRequest("brightness",merge:true); return false
            }
            quickStartValue = value; quickBrightnessPreview = value
        } else {
            guard let control = SystemOutputVolume.active(), let value = control.read() else { systemNotice("Fixed output",error:true); return false }
            quickVolumeControl = control; quickStartValue = value; quickVolumePreview = value
        }
        quickExpanded = kind; quickDrag = kind; quickStartX = x; quickMoved = false; quickLastWrite = .distantPast
        needsDisplay = true; displayIfNeeded(); return true
    }
    private func moveQuickIcon(_ kind: String, _ x: CGFloat) {
        guard quickDrag == kind else { return }
        let delta = x - quickStartX
        if abs(delta) >= 2 { quickMoved = true }
        guard quickMoved else { return }
        let value = quickStartValue + Double(delta)*0.65
        if kind == "brightness" { previewQuickBrightness(value/100) }
        else { previewQuickVolume(value/100,final:false) }
    }
    private func endQuickIcon(_ kind: String, _ x: CGFloat, _ up: Bool) {
        guard quickDrag == kind else { return }
        if up { moveQuickIcon(kind,x) }
        if quickMoved {
            if kind == "brightness", let id = builtInDisplayID() { finishQuickBrightness(String(format:"0x%x",id),systemGeneration,fraction:nil) }
            else if kind == "volume" { finishQuickVolume(nil) }
            else { quickDrag = nil }
        } else { quickDrag = nil; quickBrightnessPreview = nil; quickVolumePreview = nil; quickVolumeControl = nil }
        if quickMoved && up { quickExpanded = nil }
        needsDisplay = true
    }
    private func syncQuickIcons() {
        for kind in ["brightness","volume"] {
            guard let region = quickIconFrames[kind] else { quickIconButtons.removeValue(forKey:kind)?.removeFromSuperview(); continue }
            let button = quickIconButtons[kind] ?? makeRangeButton(frame:region)
            quickIconButtons[kind] = button; button.frame = volumeTrackingFrame; button.startRegion = region
            button.setAccessibilityLabel(kind == "brightness" ? "Display brightness" : "Mac volume")
            button.begin = { [weak self] x in self?.beginQuickIcon(kind,x) ?? false }
            button.move = { [weak self] x in self?.moveQuickIcon(kind,x) }
            button.end = { [weak self] x,up in self?.endQuickIcon(kind,x,up) }
            button.finishTracking = { [weak self] in guard let self else { return }; endQuickIcon(kind,quickStartX,false) }
            button.fallback = { [weak self] in guard let self, overlay == .navigation, systemPage.isEmpty else { return }; quickExpanded = kind; needsDisplay = true; if kind == "brightness", let id = builtInDisplayID(), NativeDisplayBrightness.read(id) == nil { systemRequest("brightness",merge:true) } }
        }
    }
    private func syncQuickControls() {
        syncQuickIcons()
        let generation = systemGeneration, ident = quickBrightnessID
        quickBrightnessButtons = rangeButtons(quickBrightnessButtons,frame:quickBrightnessFrame,label:"Quick brightness",begin:{ [weak self] f in
            guard let self, overlay == .navigation, systemGeneration == generation, !systemBusy, ident != nil, quickDrag == nil else { return false }
            quickDrag = "brightness"; previewQuickBrightness(f); return true
        },move:{ [weak self] f in
            guard let self, quickDrag == "brightness", systemGeneration == generation else { return }; previewQuickBrightness(f)
        },end:{ [weak self] f,up in
            guard let ident else { return }; self?.finishQuickBrightness(ident,generation,fraction:up ? f : nil)
        },tap:{ [weak self] f in
            guard let self, let ident, overlay == .navigation, systemGeneration == generation, !systemBusy, quickDrag == nil else { return }
            quickDrag = "brightness"; finishQuickBrightness(ident,generation,fraction:f)
        })
        quickBrightnessButtons.first?.finishTracking = { [weak self] in
            guard let ident else { return }; self?.finishQuickBrightness(ident,generation,fraction:nil)
        }
        quickVolumeButtons = rangeButtons(quickVolumeButtons,frame:quickVolumeFrame,label:"Quick volume",begin:{ [weak self] f in
            guard let self, overlay == .navigation, systemGeneration == generation, quickDrag == nil, let control = SystemOutputVolume.active() else { return false }
            quickVolumeControl = control; quickDrag = "volume"; quickLastWrite = .distantPast
            previewQuickVolume(f,final:false); return true
        },move:{ [weak self] f in
            guard let self, systemGeneration == generation else { return }; previewQuickVolume(f,final:false)
        },end:{ [weak self] f,up in
            guard let self, systemGeneration == generation else { return }; finishQuickVolume(up ? f : nil)
        },tap:{ [weak self] f in
            guard let self, overlay == .navigation, systemGeneration == generation, quickDrag == nil, let control = SystemOutputVolume.active() else { return }
            quickVolumeControl = control; quickDrag = "volume"; finishQuickVolume(f)
        })
        quickVolumeButtons.first?.finishTracking = { [weak self] in
            guard let self, systemGeneration == generation else { return }; finishQuickVolume(nil)
        }
    }

    private func drawDetails(_ rect: NSRect) {
        let zones = columns(rect, [1, 1, 1, 1, 0.65])
        zones.dropFirst().forEach { separator($0.minX) }
        let m = metrics
        func gb(_ value: Double?) -> String { value.map { String(format: "%.1f GB", $0 / 1e9) } ?? "—" }
        func number(_ value: Double?, _ suffix: String) -> String { value.map { String(format: "%.0f", $0) + suffix } ?? "—" }
        func item(_ index: Int, _ name: String, _ value: String, _ color: NSColor) {
            title(name, in: zones[index])
            label(value, in: NSRect(x: zones[index].minX + 7, y: 13, width: zones[index].width - 14, height: 15), size: 12, mono: true, color: color)
        }
        switch overlay {
        case .cpu:
            item(0, "CPU TOTAL", number(m?.cpu, "%"), Palette.blue)
            title("HISTORY 60s", in: zones[1])
            graph(m?.cpu_history ?? [], min: 0, max: 100, in: NSRect(x: zones[1].minX + 7, y: 13, width: zones[1].width - 14, height: 14), color: Palette.blue)
            let cores = m?.cores ?? []
            for (i, zone) in [zones[2], zones[3]].enumerated() {
                let middle = (cores.count + 1) / 2
                let subset = i == 0 ? Array(cores.prefix(middle)) : Array(cores.dropFirst(middle))
                title(i == 0 ? "CORE LOAD A" : "CORE LOAD B", in: zone)
                let step = (zone.width - 14) / CGFloat(max(1, subset.count))
                for (j, value) in subset.enumerated() {
                    let h = CGFloat(max(0, min(100, value))) * 0.14
                    Palette.green.setFill()
                    NSRect(x: zone.minX + 7 + CGFloat(j) * step, y: 27 - h, width: max(1, step - 3), height: h).fill()
                }
            }
        case .memory:
            item(0, "USED", gb(m?.used), Palette.blue)
            item(1, "AVAILABLE", gb(m?.available), Palette.green)
            item(2, "SWAP USED", gb(m?.swap_used), Palette.yellow)
            let pressure = latestPressureEvent ?? m?.pressure
            item(3, "PRESSURE", pressure?.uppercased() ?? "—", pressure == "critical" ? Palette.red : (pressure == "warning" ? Palette.yellow : Palette.green))
        case .network:
            item(0, "DOWNLOAD", speed(m?.down), Palette.green)
            item(1, "UPLOAD", speed(m?.up), Palette.blue)
            item(2, "INTERFACES", m?.interfaces?.joined(separator: " ") ?? "—", Palette.text)
            item(3, "SCOPE", "Physical en*", Palette.muted)
        case .thermal:
            item(0, "CPU AVG", number(m?.thermal, " °C"), Palette.yellow)
            item(1, "GPU AVG", number(m?.gpu_thermal, " °C"), Palette.blue)
            title("CPU HISTORY 60s", in: zones[2])
            graph(m?.thermal_history ?? [], min: 25, max: 105, in: NSRect(x: zones[2].minX + 7, y: 13, width: zones[2].width - 14, height: 14), color: Palette.yellow)
            let peak = m?.thermal_history.compactMap { $0 }.max()
            item(3, "CPU PEAK 60s", number(peak, " °C"), Palette.yellow)
        default: break
        }
        symbol("waveform.path", zones[4], Palette.text)
        bind(zones[4], label: "Activity Monitor") { _ in
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
        }
    }

    private func drawDashboard(_ rect: NSRect) {
        let zones = columns(rect, [1.05, 1, 1.15, 1.05])
        zones.dropFirst().forEach { separator($0.minX) }
        let readings = metrics
        let powerColor = Palette.blue
        let memoryColor: NSColor
        switch latestPressureEvent ?? readings?.pressure {
        case "critical": memoryColor = Palette.red
        case "warning": memoryColor = Palette.yellow
        case "normal": memoryColor = Palette.green
        default: memoryColor = Palette.violet
        }
        reading("CPU LOAD", readings.map { String(format: "%.0f%%", $0.cpu) } ?? "—",
                zone: zones[0], color: powerColor)
        graph(readings?.cpu_history ?? [], min: 0, max: 100, in: graphRect(zones[0]), color: powerColor)

        let memory = readings?.used.map { String(format: "%.1f GB", $0 / 1_000_000_000) } ?? "—"
        reading("MEMORY", memory, zone: zones[1], color: memoryColor)
        let fraction = readings.flatMap { sample in sample.used.map { $0 / sample.total } }
        segments(fraction, in: graphRect(zones[1]), color: memoryColor)
        let pressure = latestPressureEvent ?? readings?.pressure
        let state = ["normal": "OK", "warning": "HIGH", "critical": "CRIT"][pressure ?? ""] ?? "—"
        let stateBox = graphRect(zones[1])
        label(state, in: NSRect(x: stateBox.minX, y: 3, width: stateBox.width, height: 9),
              size: 7.5, centered: true, mono: true, color: memoryColor)

        title("NETWORK", in: zones[2])
        let network = zones[2].insetBy(dx: 7, dy: 0)
        let net = columns(NSRect(x: network.minX, y: 13, width: network.width, height: 15), [1, 1])
        let stacked = network.width < 135
        if stacked {
            let indicator = NSRect(x: network.minX + min(56, network.width * 0.45), y: 2,
                                   width: network.width * 0.55, height: 12)
            label("↓ " + speed(readings?.down), in: indicator, size: 8, mono: true, color: Palette.green)
            label("↑ " + speed(readings?.up), in: indicator.offsetBy(dx: 0, dy: 14),
                  size: 8, mono: true, color: Palette.blue)
        } else {
            label("↓ " + speed(readings?.down), in: net[0], size: 9, mono: true, color: Palette.green)
            label("↑ " + speed(readings?.up), in: net[1], size: 9, mono: true, color: Palette.blue)
        }

        let temperature = readings?.thermal.map { String(format: "%.0f °C", $0) } ?? "—"
        reading("THERMAL", temperature, zone: zones[3], color: Palette.yellow)
        graph(readings?.thermal_history ?? [], min: 25, max: 105, in: graphRect(zones[3]), color: Palette.yellow)
        let details: [Overlay] = [.cpu, .memory, .network, .thermal]
        for (index, zone) in zones.enumerated() {
            bind(zone, label: ["CPU", "Memory", "Network", "Thermal"][index]) { [weak self] _ in
                self?.setOverlay(details[index])
            }
        }
    }

    private func drawMedia(_ rect: NSRect) {
        let fixed: CGFloat = 36
        let button = min(64, max(23, (rect.width - fixed - 145) / 6))
        let art = NSRect(x: rect.minX, y: 0, width: fixed, height: bounds.height)
        let normalTrack = NSRect(x: art.maxX, y: 0, width: rect.width - fixed - 6 * button, height: bounds.height)
        let systemZone = NSRect(x: normalTrack.maxX + 3 * button, y: 0, width: button, height: bounds.height)
        let spotifyZone = NSRect(x: normalTrack.maxX + 4 * button, y: 0, width: button, height: bounds.height)
        let repeatZone = NSRect(x: normalTrack.maxX + 5 * button, y: 0, width: button, height: bounds.height)
        if !systemExpanded {
            symbol("music.note", spotifyZone, volumeExpanded ? Palette.green : Palette.muted)
            bind(spotifyZone, label: "Spotify volume") { [weak self] _ in
                guard let self, playback.volume != nil else { return }
                systemExpanded = false
                volumeExpanded.toggle()
                needsDisplay = true
            }
            symbol("speaker.wave.2", systemZone, systemExpanded ? Palette.blue : Palette.text)
            systemButtonFrame = systemZone
            symbol("repeat", repeatZone, playback.repeatTrack ? Palette.green : Palette.text)
            bind(repeatZone, label: "repeat") { [weak self] _ in self?.mediaCommand("repeat") }
        }
        let track = NSRect(x: normalTrack.minX, y: 0, width: max(1, normalTrack.width - (volumeExpanded ? button : 0)), height: bounds.height)
        let coverRect = NSRect(x: art.midX - 13, y: 2, width: 26, height: 26)
        if let cover {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: coverRect, xRadius: 3, yRadius: 3).addClip()
            cover.draw(in: coverRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            Palette.surface.setFill()
            NSBezierPath(roundedRect: coverRect, xRadius: 3, yRadius: 3).fill()
            symbol("music.note", art, Palette.muted)
        }
        bind(art, label: "Open Spotify") { [weak self] _ in self?.mediaCommand("open") }

        let titleText: String
        switch playback.state {
        case "closed": titleText = "Spotify closed"
        case "unavailable": titleText = "Spotify unavailable"
        case "stopped": titleText = "Spotify stopped"
        default: titleText = playback.title.isEmpty ? "Spotify" : playback.title
        }
        let canSeek = playback.duration.isFinite && playback.duration > 0 && track.width >= 100
        let current = seekPreview ?? playback.progress
        let textWidth = max(1, track.width - (canSeek ? 82 : 12))
        label(titleText, in: NSRect(x: track.minX + 6, y: 0, width: textWidth, height: 12), size: 11)
        label(playback.artist, in: NSRect(x: track.minX + 6, y: 11, width: textWidth, height: 11), size: 9.5, color: Palette.muted)
        if canSeek {
            label("\(formatTime(current)) / \(formatTime(playback.duration))",
                  in: NSRect(x: track.maxX - 77, y: 2, width: 72, height: 18), size: 9, centered: true, mono: true)
            let rail = NSRect(x: track.minX + 6, y: 23, width: max(1, track.width - 12), height: 3)
            drawRail(fraction: current / playback.duration, in: rail, color: Palette.green)
            seekFrame = NSRect(x: rail.minX, y: 0, width: rail.width, height: bounds.height)
        }
        if systemExpanded {
            // Keep artwork and track geometry identical to the normal player.
            // The six transport/control slots become one local volume panel.
            let panel = NSRect(x: normalTrack.maxX, y: 0,
                               width: 6 * button, height: bounds.height)
            let close = NSRect(x: panel.maxX - button, y: 0,
                               width: button, height: panel.height)
            let captionWidth: CGFloat = min(52, button)
            let caption = systemValue.map { "\(Int($0.rounded()))%" } ?? "FIXED"
            label(caption, in: NSRect(x: panel.minX, y: 0, width: captionWidth,
                  height: panel.height), size: 11, centered: true, mono: true)
            symbol("speaker.wave.2", close, Palette.blue)
            systemButtonFrame = close
            if let value = systemValue {
                let control = NSRect(x: panel.minX + captionWidth, y: 1,
                    width: max(1, close.minX - panel.minX - captionWidth),
                    height: max(1, panel.height - 2))
                drawRail(fraction: value / 100,
                    in: NSRect(x: control.minX + 10, y: 12,
                               width: max(1, control.width - 20), height: 6),
                    color: Palette.text)
                systemFrame = control
            }
            return
        }
        if volumeExpanded {
            let panel = NSRect(x: track.maxX, y: 0, width: 4 * button, height: bounds.height)
            let value = volumePreview ?? playback.volume.map(Double.init)
            label(value.map { "\(Int($0.rounded()))%" } ?? "FIXED", in: NSRect(x: panel.minX, y: 0, width: 45, height: panel.height), size: 10, centered: true, mono: true)
            volumeFrame = NSRect(x: panel.minX + 49, y: 1, width: max(1, panel.width - 55), height: max(1, panel.height - 2))
            return
        }
        let actions = [
            ("backward.end.fill", "previous", false),
            (playback.state == "playing" ? "pause.fill" : "play.fill", "toggle", false),
            ("forward.end.fill", "next", false)
        ]
        for (index, item) in actions.enumerated() {
            let zone = NSRect(x: track.maxX + CGFloat(index) * button, y: 0, width: button, height: bounds.height)
            let color = item.2 ? Palette.green : (playback.volume == nil ? Palette.muted : Palette.text)
            symbol(item.0, zone, color)
            bind(zone, label: item.1) { [weak self] _ in self?.mediaCommand(item.1) }
        }
    }

    private func drawRail(fraction: Double, in rect: NSRect, color: NSColor) {
        let f = CGFloat(max(0, min(1, fraction)))
        Palette.rule.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2).fill()
        if f > 0 {
            color.setFill()
            NSBezierPath(roundedRect: NSRect(x: rect.minX, y: rect.minY,
                         width: rect.width * f, height: rect.height), xRadius: 2, yRadius: 2).fill()
        }
        Palette.text.setFill()
        let x = min(rect.maxX - 3, max(rect.minX + 3, rect.minX + rect.width * f))
        NSBezierPath(ovalIn: NSRect(x: x - 3, y: rect.midY - 3, width: 6, height: 6)).fill()
    }

    private func syncMediaControls() {
        syncQuickControls()
        let pid = edInt("pid"), buf = edInt("buf"), total = max(1,edInt("total"))
        nvimButtons = rangeButtons(nvimButtons, frame: nvimRail, label: "Editor position", begin: { [weak self] f in
            guard let self, edInt("pid") == pid, edInt("buf") == buf else { return false }
            nvimDragging = true; nvimPreview = f; needsDisplay = true; return true
        }, move: { [weak self] f in self?.nvimPreview = f; self?.needsDisplay = true }, end: { [weak self] f, up in
            guard let self else { return }; let v = up ? f : (nvimPreview ?? f); nvimPreview = nil; nvimDragging = false; needsDisplay = true
            if edInt("pid") == pid && edInt("buf") == buf { edAction("jump",["line":1+Int(v*Double(total-1)),"col":0]) }
        }, tap: { [weak self] f in
            guard let self, edInt("pid") == pid, edInt("buf") == buf else { return }
            edAction("jump",["line":1+Int(f*Double(total-1)),"col":0])
        })
        nvimButtons.first?.finishTracking = { [weak self] in
            guard let self, nvimDragging else { return }; nvimDragging = false
            let f = nvimPreview; nvimPreview = nil; needsDisplay = true
            if let f, edInt("pid") == pid, edInt("buf") == buf { edAction("jump",["line":1+Int(f*Double(total-1)),"col":0]) }
        }
        guard inMedia else {
            volumeSlider?.removeFromSuperview(); volumeSlider = nil
            seekButtons.forEach { $0.removeFromSuperview() }; seekButtons.removeAll()
            systemButtons.forEach { $0.removeFromSuperview() }; systemButtons.removeAll()
            systemButton?.removeFromSuperview(); systemButton = nil
            return
        }
        syncSeekRanges()
        syncSystemRanges()
        if let frame = volumeFrame {
            let slider = volumeSlider ?? makeSlider(label: "Spotify volume", color: Palette.text, commit: { [weak self] value in
                self?.commitVolume(value)
            }, preview: { [weak self] value in self?.volumePreview = value; self?.needsDisplay = true })
            volumeSlider = slider
            if !slider.tracking {
                slider.frame = frame; slider.maxValue = 100
                slider.doubleValue = volumePreview ?? Double(playback.volume ?? 0)
            }
        } else if volumeSlider?.tracking != true { volumeSlider?.removeFromSuperview(); volumeSlider = nil }
        if let frame = systemButtonFrame {
            let button = systemButton ?? makeRangeButton(frame: frame)
            systemButton = button
            // Keep the original icon as the touch-down target, but give the
            // native tracking cell the entire usable bar for the ongoing drag.
            button.frame = volumeTrackingFrame
            button.startRegion = frame
            button.setAccessibilityLabel("Mac system output volume")
            button.fallback = { [weak self] in self?.toggleSystemVolume() }
            button.begin = { [weak self] x in self?.beginSystemHold(x) ?? false }
            button.move = { [weak self] x in self?.moveSystemHold(x) }
            button.end = { [weak self] x, up in self?.endSystemHold(x, up: up) }
            button.finishTracking = { [weak self] in
                guard let self, systemHolding else { return }
                endSystemHold(systemStartX, up: false)
            }
        }
    }

    private var volumeTrackingFrame: NSRect {
        NSRect(x: bounds.minX, y: bounds.minY,
               width: max(1, bounds.width - 48), height: bounds.height)
    }

    private func makeRangeButton(frame: NSRect) -> RangeTapButton {
        let button = RangeTapButton(frame: frame)
        button.cell = RangeTrackingCell(textCell: "")
        button.title = ""; button.isBordered = false
        button.setButtonType(.momentaryPushIn)
        button.target = button; button.action = #selector(RangeTapButton.fallbackAction(_:))
        button.touchActivity = { [weak self] began in self?.trackOverlayTouch(began) }
        button.tapActivity = { [weak self] in self?.noteOverlayInteraction() }
        addSubview(button)
        return button
    }

    // Native target/action is a fallback even when the BTT host emits a tap
    // without forwarding a coordinate or a dragged event.
    private func rangeButtons(_ old: [RangeTapButton], frame: NSRect?, label: String,
                              begin: @escaping (Double) -> Bool,
                              move: @escaping (Double) -> Void,
                              end: @escaping (Double, Bool) -> Void,
                              tap: @escaping (Double) -> Void) -> [RangeTapButton] {
        guard let frame, frame.width > 0 else { old.forEach { $0.removeFromSuperview() }; return [] }
        var buttons = old
        // One continuous native hit region, not a row of short tracking cells.
        let count = 1
        while buttons.count > count { buttons.removeLast().removeFromSuperview() }
        let width = frame.width / CGFloat(count)
        func fraction(_ x: CGFloat) -> Double {
            let inset: CGFloat = label == "Mac volume" ? 10 : 0
            return Double(max(0, min(1, (x - frame.minX - inset) / max(1, frame.width - 2 * inset))))
        }
        for i in 0..<count {
            let zone = NSRect(x: frame.minX + CGFloat(i) * width, y: frame.minY,
                              width: width, height: frame.height)
            let button: RangeTapButton
            if i < buttons.count { button = buttons[i] }
            else { button = makeRangeButton(frame: zone); buttons.append(button) }
            // The visual rail remains local. Its native tracking frame is
            // wider, while the initial hit region and value mapping stay local.
            let wide = label == "Mac volume" || label == "Quick brightness" || label == "Quick volume"
            button.frame = wide ? volumeTrackingFrame : zone
            button.startRegion = wide ? zone : nil
            button.setAccessibilityLabel(label)
            button.fallback = { [weak button] in
                if let button, let event = NSApp.currentEvent, event.window === button.window,
                   event.type == .leftMouseUp || event.type == .leftMouseDown {
                    let point = button.convert(event.locationInWindow, from: nil)
                    let parent = button.convert(point, to: button.superview)
                    let allowed = !label.hasPrefix("Quick ") || zone.contains(parent)
                    if allowed && button.bounds.contains(point) { tap(fraction(parent.x)); return }
                }
                // Without a coordinate, do not jump to an arbitrary position.
            }
            button.begin = { x in begin(fraction(x)) }
            button.move = { x in move(fraction(x)) }
            button.end = { x, up in end(fraction(x), up) }
            button.finishTracking = label == "Seek" ? { [weak self] in
                guard let self, seekDragging, seekIdentity == trackIdentity else { return }
                seekDragging = false
                let finalFraction = (seekPreview ?? playback.progress) / max(0.1, playback.duration)
                seekIdentity = nil
                seekToFraction(finalFraction)
            } : (label == "Mac volume" ? { [weak self] in
                guard let self, systemHolding else { return }
                if let value = systemValue { updateSystemVolume(value, final: true) }
                systemHolding = false
                needsDisplay = true
            } : nil)
        }
        return buttons
    }

    private func syncSeekRanges() {
        let identity = trackIdentity
        seekButtons = rangeButtons(seekButtons, frame: seekFrame, label: "Seek", begin: { [weak self] f in
            guard let self, playback.duration > 0, trackIdentity == identity else { return false }
            seekDragging = true; seekIdentity = identity
            previewSeek(f); return true
        }, move: { [weak self] f in self?.previewSeek(f) }, end: { [weak self] f, up in
            guard let self else { return }
            seekDragging = false
            if seekIdentity == trackIdentity {
                let finalFraction = up ? f : (seekPreview ?? playback.progress) / playback.duration
                seekToFraction(finalFraction)
            } else { seekPreview = nil; needsDisplay = true }
            seekIdentity = nil
        }, tap: { [weak self] f in
            guard let self, trackIdentity == identity else { return }
            seekToFraction(f)
        })
    }

    private func previewSeek(_ fraction: Double) {
        guard playback.duration > 0, seekIdentity == trackIdentity else { return }
        seekPreview = max(0, min(playback.duration - 0.1, fraction * playback.duration))
        needsDisplay = true; displayIfNeeded()
    }

    private func seekToFraction(_ fraction: Double) {
        guard inMedia, playback.duration.isFinite, playback.duration > 0 else { return }
        let seconds = max(0, min(max(0, playback.duration - 0.1), fraction * playback.duration))
        seekPreview = seconds
        let cache = root.appendingPathComponent("cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try? "\(Date()) UI requested=\(seconds)s\n".write(to: cache.appendingPathComponent("last-seek.txt"), atomically: true, encoding: .utf8)
        mediaCommand("seek", [String(Int(seconds.rounded(.down)))])
        needsDisplay = true
    }

    private func refreshSystemVolume() {
        systemControl = SystemOutputVolume.active()
        systemValue = systemControl?.read()
    }

    private func toggleSystemVolume() {
        guard inMedia else { return }
        volumeExpanded = false
        systemExpanded.toggle()
        if systemExpanded { refreshSystemVolume() }
        needsDisplay = true
    }

    private func beginSystemHold(_ x: CGFloat) -> Bool {
        guard inMedia else { return false }
        if systemExpanded { return false } // a normal click closes it
        refreshSystemVolume()
        volumeExpanded = false; systemExpanded = true
        systemHolding = true
        systemStartX = x; systemStartValue = systemValue ?? 0
        systemDragMoved = false
        needsDisplay = true; displayIfNeeded()
        return true
    }

    private func moveSystemHold(_ x: CGFloat) {
        guard systemHolding, systemControl != nil else { return }
        let delta = x - systemStartX
        if abs(delta) >= 2 { systemDragMoved = true }
        if systemDragMoved {
            // The initial gesture starts on a narrow icon. Use relative motion
            // with a short travel; the expanded rail uses absolute coordinates.
            let change = Double(delta) * 0.65
            updateSystemVolume(systemStartValue + change, final: false)
        }
    }

    private func endSystemHold(_ x: CGFloat, up: Bool) {
        guard systemHolding else { return }
        if up { moveSystemHold(x) }
        if systemDragMoved, let value = systemValue { updateSystemVolume(value, final: true) }
        systemHolding = false
        // A tap keeps the local rail available; a completed drag closes it.
        // If the host ends tracking early, preserve the rail for another touch.
        systemExpanded = !systemDragMoved || !up
        needsDisplay = true
    }

    private func syncSystemRanges() {
        systemButtons = rangeButtons(systemButtons, frame: systemFrame, label: "Mac volume", begin: { [weak self] f in
            guard let self, systemControl != nil else { return false }
            systemHolding = true; updateSystemVolume(f * 100, final: false); return true
        }, move: { [weak self] f in self?.updateSystemVolume(f * 100, final: false) }, end: { [weak self] f, up in
            guard let self else { return }
            if up { updateSystemVolume(f * 100, final: true) }
            else if let value = systemValue { updateSystemVolume(value, final: true) }
            systemHolding = false
            if up { systemExpanded = false }
            needsDisplay = true
        }, tap: { [weak self] f in
            guard let self else { return }
            updateSystemVolume(f * 100, final: true)
            systemExpanded = false
            needsDisplay = true
        })
    }

    private func updateSystemVolume(_ raw: Double, final: Bool) {
        guard inMedia, let control = systemControl else { return }
        let value = max(0, min(100, raw.rounded()))
        systemValue = value
        // CoreAudio HAL calls directly, not a queued osascript per event.
        let now = Date()
        if final || now.timeIntervalSince(lastSystemWrite) >= 0.035 {
            lastSystemWrite = now
            if !control.write(value) { systemValue = control.read() }
        }
        needsDisplay = true; displayIfNeeded()
    }

    private func commitVolume(_ value: Double) {
        let v = max(0, min(100, Int(value.rounded())))
        volumePreview = Double(v)
        mediaCommand("volume", [String(v)])
        needsDisplay = true
    }

    private func makeSlider(label: String, color: NSColor, commit: @escaping (Double) -> Void,
                            preview: @escaping (Double) -> Void) -> InlineSlider {
        let slider = InlineSlider(frame: .zero)
        let cell = InlineSliderCell(); cell.railColor = color
        slider.cell = cell; slider.minValue = 0; slider.maxValue = 100
        slider.isContinuous = true; slider.preview = preview; slider.commit = commit
        slider.touchActivity = { [weak self] began in self?.trackOverlayTouch(began) }
        slider.tapActivity = { [weak self] in self?.noteOverlayInteraction() }
        slider.target = slider; slider.action = #selector(InlineSlider.changed(_:))
        slider.setAccessibilityLabel(label)
        addSubview(slider)
        return slider
    }

    private func columns(_ rect: NSRect, _ weights: [CGFloat]) -> [NSRect] {
        let unit = rect.width / weights.reduce(0, +)
        var x = rect.minX
        return weights.map { weight in
            let result = NSRect(x: x, y: rect.minY, width: unit * weight, height: rect.height)
            x += result.width
            return result
        }
    }

    private func label(_ text: String, in rect: NSRect, size: CGFloat, centered: Bool = false,
                       mono: Bool = false, color: NSColor = Palette.text) {
        let style = NSMutableParagraphStyle()
        style.alignment = centered ? .center : .left
        style.lineBreakMode = .byTruncatingTail
        let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: .medium) :
            NSFont.systemFont(ofSize: size, weight: .medium)
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        let line = NSRect(x: rect.minX, y: rect.midY - lineHeight / 2,
                          width: rect.width, height: lineHeight + 1)
        (text as NSString).draw(in: line, withAttributes: [
            .paragraphStyle: style, .foregroundColor: color, .font: font
        ])
    }

    private func separator(_ x: CGFloat) {
        Palette.rule.setFill()
        NSRect(x: x, y: 5, width: 0.5, height: bounds.height - 10).fill()
    }

    private func symbol(_ name: String, _ rect: NSRect, _ color: NSColor) {
        guard let source = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .bold)) else { return }
        let image = NSImage(size: source.size, flipped: false) { target in
            source.draw(in: target)
            color.setFill()
            target.fill(using: .sourceIn)
            return true
        }
        let size = image.size
        image.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                              width: size.width, height: size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func spotifyMark(in rect: NSRect, color: NSColor) {
        let circle = NSRect(x: rect.midX - 8.5, y: rect.midY - 8.5, width: 17, height: 17)
        color.setFill()
        NSBezierPath(ovalIn: circle).fill()
        Palette.background.setStroke()
        for (index, width) in [10.1, 8.2, 6.5].enumerated() {
            let y = rect.midY - 3 + CGFloat(index) * 2.7
            let path = NSBezierPath()
            path.lineWidth = 1.1
            path.lineCapStyle = .round
            path.move(to: CGPoint(x: rect.midX - width / 2, y: y))
            path.curve(to: CGPoint(x: rect.midX + width / 2, y: y + 1),
                       controlPoint1: CGPoint(x: rect.midX - 1, y: y - 1.5),
                       controlPoint2: CGPoint(x: rect.midX + 2, y: y - 0.8))
            path.stroke()
        }
    }

    private func title(_ name: String, in rect: NSRect) {
        label(name, in: NSRect(x: rect.minX + 7, y: 2, width: min(100, rect.width - 7), height: 11),
              size: 9, mono: true, color: Palette.muted)
    }

    private func reading(_ name: String, _ value: String, zone: NSRect, color: NSColor) {
        title(name, in: zone)
        label(value, in: NSRect(x: zone.minX + 7, y: 12, width: zone.width * 0.55 - 7, height: 16),
              size: 13, mono: true, color: color)
    }

    private func graphRect(_ zone: NSRect) -> NSRect {
        let split = zone.width * 0.55
        return NSRect(x: zone.minX + split, y: 7, width: max(1, zone.width - split - 7), height: 17)
    }

    private func graph(_ data: [Double?], min minimum: Double, max maximum: Double,
                       in rect: NSRect, color: NSColor) {
        var visible: [CGPoint] = []
        func strokeRun() {
            guard let first = visible.first, let last = visible.last else { return }
            let stroke = NSBezierPath()
            stroke.move(to: first)
            visible.dropFirst().forEach { stroke.line(to: $0) }
            let fill = stroke.copy() as! NSBezierPath
            fill.line(to: CGPoint(x: last.x, y: rect.maxY))
            fill.line(to: CGPoint(x: first.x, y: rect.maxY))
            fill.close()
            color.withAlphaComponent(0.30).setFill()
            fill.fill()
            color.setStroke()
            stroke.lineWidth = 2.0
            stroke.stroke()
            visible.removeAll(keepingCapacity: true)
        }
        Palette.rule.setFill()
        NSRect(x: rect.minX, y: rect.maxY, width: rect.width, height: 0.5).fill()
        for (index, value) in data.suffix(60).enumerated() {
            guard let value else { strokeRun(); continue }
            let progress = CGFloat(60 - min(60, data.count) + index) / 59
            let fraction = min(1, max(0, (value - minimum) / (maximum - minimum)))
            visible.append(CGPoint(x: rect.minX + progress * rect.width, y: rect.maxY - fraction * rect.height))
        }
        strokeRun()
    }

    private func segments(_ value: Double?, in rect: NSRect, color: NSColor) {
        let count = 10
        let step = rect.width / CGFloat(count)
        let active = Int((min(1, max(0, value ?? 0)) * Double(count)).rounded())
        for index in 0..<count {
            (index < active ? color : Palette.rule).setFill()
            NSRect(x: rect.minX + CGFloat(index) * step, y: rect.maxY - 7,
                   width: max(0.5, step - 1), height: 6).fill()
        }
    }

    private func progressLine(_ progress: Double, _ rect: NSRect, _ color: NSColor) {
        Palette.rule.setFill()
        rect.fill()
        color.setFill()
        NSRect(x: rect.minX, y: rect.minY, width: rect.width * min(1, max(0, progress)), height: rect.height).fill()
    }

    private func speed(_ bytes: Double?) -> String {
        guard let bytes else { return "—" }
        return bytes >= 1_000_000 ?
            String(format: "%.1f MB/s", bytes / 1_000_000) :
            String(format: "%.0f KB/s", bytes / 1000)
    }

    private func formatTime(_ seconds: Double) -> String {
        let value = max(0, Int(seconds))
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}

private final class WeakPressureSource {
    weak var value: (any DispatchSourceMemoryPressure)?
    init(_ value: any DispatchSourceMemoryPressure) { self.value = value }
}

// Preserve the parent view's custom graphics while using the same native
// target/action mechanism as the successful diagnostic buttons.
private final class BarTapButton: NSButton {
    var callback: (() -> Void)?
    var touchActivity: ((Bool) -> Void)?
    override func mouseDown(with event: NSEvent) {
        touchActivity?(true)
        defer { touchActivity?(false) }
        super.mouseDown(with: event)
    }
    override func draw(_ dirtyRect: NSRect) {
        // Native tracking remains active; the parent supplies all artwork.
    }
}

// Native slider tracking; keep the rail and knob within the actual control bounds.
private final class InlineSliderCell: NSSliderCell {
    var railColor = Palette.green
    override func drawBar(inside rect: NSRect, flipped: Bool) {
        let rail = NSRect(x: rect.minX, y: rect.midY - 1.5, width: rect.width, height: 3)
        Palette.rule.setFill(); NSBezierPath(roundedRect: rail, xRadius: 1.5, yRadius: 1.5).fill()
        let fraction = CGFloat(max(0, min(1, (doubleValue - minValue) / max(1, maxValue - minValue))))
        railColor.setFill(); NSBezierPath(roundedRect: NSRect(x: rail.minX, y: rail.minY, width: rail.width * fraction, height: rail.height), xRadius: 1.5, yRadius: 1.5).fill()
    }
    override func drawKnob(_ knobRect: NSRect) {
        let diameter: CGFloat = 6
        Palette.text.setFill()
        NSBezierPath(ovalIn: NSRect(x: knobRect.midX - diameter/2, y: knobRect.midY - diameter/2, width: diameter, height: diameter)).fill()
    }
}

private final class InlineSlider: NSSlider {
    var tracking = false
    var touchActivity: ((Bool) -> Void)?
    var tapActivity: (() -> Void)?
    var preview: ((Double) -> Void)?
    var commit: ((Double) -> Void)?
    @objc func changed(_ sender: NSSlider) {
        tapActivity?()
        preview?(doubleValue)
        if !tracking { commit?(doubleValue) }
    }
    override func mouseDown(with event: NSEvent) {
        touchActivity?(true)
        defer { touchActivity?(false) }
        tracking = true
        super.mouseDown(with: event)
        preview?(doubleValue)
        tracking = false
        commit?(doubleValue)
    }
}

// Uses AppKit's own tracking loop. No nextEvent timeout or synthetic events.
private final class RangeTapButton: NSButton {
    var fallback: (() -> Void)?
    var touchActivity: ((Bool) -> Void)?
    var tapActivity: (() -> Void)?
    var begin: ((CGFloat) -> Bool)?
    var move: ((CGFloat) -> Void)?
    var end: ((CGFloat, Bool) -> Void)?
    var handled = false
    var finishTracking: (() -> Void)?
    // Parent-coordinate region where a new gesture may begin. Once tracking
    // starts, the full native control bounds are available to AppKit.
    var startRegion: NSRect?
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let region = startRegion, !region.contains(point) { return nil }
        return super.hitTest(point)
    }
    override func draw(_ dirtyRect: NSRect) {}
    override func mouseDown(with event: NSEvent) {
        touchActivity?(true)
        defer { touchActivity?(false) }
        handled = false
        super.mouseDown(with: event)
        finishTracking?()
        handled = false
    }
    @objc func fallbackAction(_ sender: NSButton) { tapActivity?(); if !handled { fallback?() } }
    func parentX(_ point: NSPoint) -> CGFloat { convert(point, to: superview).x }
}

private final class RangeTrackingCell: NSButtonCell {
    override func trackMouse(with event: NSEvent, in cellFrame: NSRect,
                             of controlView: NSView, untilMouseUp flag: Bool) -> Bool {
        super.trackMouse(with: event, in: cellFrame, of: controlView, untilMouseUp: true)
    }
    override func startTracking(at startPoint: NSPoint, in controlView: NSView) -> Bool {
        _ = super.startTracking(at: startPoint, in: controlView)
        guard let button = controlView as? RangeTapButton else { return false }
        let parentPoint = button.convert(startPoint, to: button.superview)
        let allowed = button.startRegion?.contains(parentPoint) ?? true
        button.handled = allowed && controlView.bounds.contains(startPoint) && (button.begin?(parentPoint.x) == true)
        return true
    }
    override func continueTracking(last lastPoint: NSPoint, current currentPoint: NSPoint,
                                   in controlView: NSView) -> Bool {
        if let button = controlView as? RangeTapButton, button.handled {
            button.move?(button.parentX(currentPoint))
        }
        return true
    }
    override func stopTracking(last lastPoint: NSPoint, current stopPoint: NSPoint,
                               in controlView: NSView, mouseIsUp flag: Bool) {
        if let button = controlView as? RangeTapButton, button.handled {
            button.end?(button.parentX(stopPoint), flag)
            // Seek commits even if the host reports a non-mouse-up termination.
            if !flag && button.finishTracking == nil { button.handled = false }
        }
        super.stopTracking(last: lastPoint, current: stopPoint, in: controlView, mouseIsUp: flag)
    }
}

// Current default output device, not Spotify's app-specific sound volume.
// Only the virtual/master scalar is changed; never change channel balance.
private struct SystemOutputVolume {
    let device: AudioDeviceID
    let selector: AudioObjectPropertySelector

    static func defaultDevice() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var device: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == 0,
              device != 0 else { return nil }
        return device
    }
    static func active() -> SystemOutputVolume? {
        guard let device = defaultDevice() else { return nil }
        for selector in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyVolumeScalar] {
            let control = SystemOutputVolume(device: device, selector: selector)
            var address = control.address
            var settable = DarwinBoolean(false)
            if AudioObjectHasProperty(device, &address),
               AudioObjectIsPropertySettable(device, &address, &settable) == 0,
               settable.boolValue, control.read() != nil { return control }
        }
        return nil
    }
    private var address: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: 0)
    }
    func read() -> Double? {
        var address = self.address
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == 0, value.isFinite else { return nil }
        return max(0, min(100, Double(value) * 100))
    }
    func write(_ percent: Double) -> Bool {
        guard percent.isFinite, Self.defaultDevice() == device else { return false }
        var address = self.address
        var value = Float32(max(0, min(1, percent / 100)))
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == 0
    }
}

// A single persistent worker survives view rebuilds; no shell or iTerm input.
private final class SerialWorker {
    static let shared = SerialWorker()
    private let queue = DispatchQueue(label: "local.dynamicbar.serial", qos: .utility)
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var buffered = Data()
    func request(_ request: [String: Any], completion: @escaping ([String: Any]) -> Void) {
        queue.async {
            var result: [String: Any] = ["error": "Serial worker unavailable"]
            do {
                if self.process?.isRunning != true {
                    let task = Process(), stdin = Pipe(), stdout = Pipe()
                    task.executableURL = root.appendingPathComponent("venv/bin/python3")
                    task.arguments = [root.appendingPathComponent("scripts/terminal.py").path, "serial-worker"]
                    task.standardInput = stdin; task.standardOutput = stdout; task.standardError = FileHandle.nullDevice
                    try task.run()
                    self.process = task; self.input = stdin.fileHandleForWriting; self.output = stdout.fileHandleForReading; self.buffered = Data()
                }
                var data = try JSONSerialization.data(withJSONObject: request); data.append(10)
                guard let input = self.input, let output = self.output else { throw CocoaError(.fileReadUnknown) }
                try input.write(contentsOf: data)
                let deadline = ProcessInfo.processInfo.systemUptime + 5
                while self.buffered.firstIndex(of: 10) == nil {
                    let remaining = deadline - ProcessInfo.processInfo.systemUptime
                    guard remaining > 0 else { throw NSError(domain: "SerialWorker", code: 1, userInfo: [NSLocalizedDescriptionKey: "Serial response timeout"]) }
                    var descriptor = pollfd(fd: output.fileDescriptor, events: Int16(POLLIN), revents: 0)
                    let ready = Darwin.poll(&descriptor, 1, Int32(ceil(remaining * 1000)))
                    if ready < 0 && errno == EINTR { continue }
                    guard ready > 0 else { throw NSError(domain: "SerialWorker", code: 2, userInfo: [NSLocalizedDescriptionKey: ready == 0 ? "Serial response timeout" : "Serial pipe poll failed"]) }
                    var bytes = [UInt8](repeating: 0, count: 4096)
                    let count = bytes.withUnsafeMutableBytes { Darwin.read(output.fileDescriptor, $0.baseAddress, $0.count) }
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0, self.buffered.count + count <= 262144 else { throw NSError(domain: "SerialWorker", code: 3, userInfo: [NSLocalizedDescriptionKey: "Serial pipe closed or response too large"]) }
                    self.buffered.append(contentsOf: bytes.prefix(count))
                }
                if let end = self.buffered.firstIndex(of: 10) {
                    let line = Data(self.buffered[..<end]); self.buffered.removeSubrange(...end)
                    result = (try JSONSerialization.jsonObject(with: line)) as? [String: Any] ?? result
                }
            } catch {
                try? self.input?.close(); try? self.output?.close()
                if let task = self.process, task.isRunning { task.terminate() }
                self.process = nil; self.input = nil; self.output = nil
                result = ["error": error.localizedDescription]
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
}

// Built-in panel brightness via optional macOS private DisplayServices symbols.
// A missing symbol or nonzero result leaves the existing CLI fallback available.
private enum NativeDisplayBrightness {
    private typealias Getter = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias Setter = @convention(c) (UInt32, Float) -> Int32
    private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY | RTLD_LOCAL)
    private static let getter: Getter? = handle.flatMap { dlsym($0,"DisplayServicesGetBrightness") }.map { unsafeBitCast($0,to:Getter.self) }
    private static let setter: Setter? = handle.flatMap { dlsym($0,"DisplayServicesSetBrightness") }.map { unsafeBitCast($0,to:Setter.self) }
    static func read(_ id: UInt32) -> Double? {
        guard CGDisplayIsBuiltin(id) != 0, let getter, setter != nil else { return nil }
        var value: Float = 0
        guard getter(id,&value) == 0, value.isFinite, value >= 0, value <= 1 else { return nil }
        return Double(value)*100
    }
    static func write(_ id: UInt32, _ percent: Double) -> Bool {
        guard CGDisplayIsBuiltin(id) != 0, let setter, percent.isFinite else { return false }
        return setter(id,Float(max(10,min(100,percent))/100)) == 0
    }
}
