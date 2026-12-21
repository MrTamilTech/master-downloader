import AppKit
import Foundation
import IOKit.ps

/// What the UI shows about the engine: power source and which networks hit their monthly cap.
@MainActor
public final class EngineState: ObservableObject {
    public static let shared = EngineState()
    @Published public internal(set) var onBattery = false
    @Published public internal(set) var capReached: Set<String> = []
    /// Bytes used this period per network.
    @Published public internal(set) var usage: [String: Int64] = [:]
}

/// Engine: single-instance lock, battery mode, data caps.
@MainActor
public enum EngineExtras {
    private static var lockFD: Int32 = -1
    private static var ticks = 0
    private static var lastBatteryCap: Int64 = -1

    public static var onBattery: Bool { EngineState.shared.onBattery }

    /// Called first thing at app launch. Return false if another engine already runs (the app then quits).
    public static func appDidLaunch() -> Bool {
        let path = Paths.appSupport.appendingPathComponent("engine.lock").path
        let fd = open(path, O_RDWR | O_CREAT, 0o644)
        guard fd >= 0 else { return true }   // can't lock: don't block the app
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            activateOtherInstance()
            return false
        }
        lockFD = fd   // held for the life of the process
        ftruncate(fd, 0)
        _ = "\(getpid())".withCString { write(fd, $0, strlen($0)) }
        return true
    }

    private static func activateOtherInstance() {
        let me = ProcessInfo.processInfo.processIdentifier
        let apps = NSWorkspace.shared.runningApplications.filter { $0.processIdentifier != me }
        if let id = Bundle.main.bundleIdentifier, let other = apps.first(where: { $0.bundleIdentifier == id }) {
            other.activate(options: [.activateAllWindows])
            return
        }
        // Debug binary: no bundle id, so match by executable name.
        if let exe = Bundle.main.executableURL?.lastPathComponent,
           let other = apps.first(where: { $0.executableURL?.lastPathComponent == exe }) {
            other.activate(options: [.activateAllWindows])
        }
    }

    /// Called every second from DownloadManager.tick().
    public static func tick() {
        ticks += 1
        let state = EngineState.shared
        if ticks % 10 == 1 {
            let b = powerOnBattery()
            if state.onBattery != b { state.onBattery = b }
        }
        // Battery mode: cap the total speed while unplugged.
        let s = SettingsStore.shared.current
        let cap: Int64 = (s.batteryMode && state.onBattery) ? max(s.batterySpeedLimit, 1) : 0
        if cap != lastBatteryCap {
            lastBatteryCap = cap
            Limiters.setBatteryCap(cap)
        }
        // Data caps.
        let usage = DataCap.shared.allUsage()
        let reached = Set(usage.keys.filter { DataCap.shared.capReached($0) })
        if state.usage != usage { state.usage = usage }
        if state.capReached != reached { state.capReached = reached }
        if ticks % 5 == 0 { DataCap.shared.flush() }
    }

    nonisolated static func powerOnBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return false }
        return type == kIOPSBatteryPowerValue
    }
}
