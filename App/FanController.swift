//
//  FanController.swift
//  FanGuard
//
//  Samples metrics every tick, asks FanPolicy whether fans should be at max, and acts on
//  the answer through the helper. While engaged, heartbeat the helper.
//

import AppKit
import Observation
import ServiceManagement

enum ControlMode: String, CaseIterable, Identifiable {
    case thresholds = "Thresholds"
    case alwaysMax = "Always max"
    case off = "Off"
    var id: String { rawValue }
}

enum FanState: Equatable {
    case automatic
    case engaging
    case max
    case releasing
}

/// The readings part of the menu, reduced to what is displayed so that a sample which
/// would look the same compares equal and does not redraw anything.
struct MenuReadings: Equatable {
    struct Fan: Equatable, Identifiable {
        let id: Int
        let rpm: Int
        let maxRPM: Int
    }

    var cpuUsage: Int?
    var gpuUsage: Int?
    var cpuTemp: Int?
    var gpuTemp: Int?
    var fans: [Fan] = []
    var triggers: [String] = []
    var countdown: String?
}

extension MenuReadings {
    init(metrics m: Metrics, triggers: [String], countdown: String?) {
        self.init(
            cpuUsage: m.cpuUsage.map { Int($0) },
            gpuUsage: m.gpuUsage.map { Int($0) },
            cpuTemp: m.cpuTemp.map { Int($0.rounded()) },
            gpuTemp: m.gpuTemp.map { Int($0.rounded()) },
            fans: m.fans.map { Fan(id: $0.id, rpm: Int($0.rpm), maxRPM: Int($0.maxRPM)) },
            triggers: triggers,
            countdown: countdown
        )
    }
}

@MainActor
@Observable
final class FanController {
    // MARK: Settings (persisted)

    var mode: ControlMode { didSet { save(mode.rawValue, "mode"); evaluate() } }
    var cpuEnabled: Bool { didSet { save(cpuEnabled, "cpuEnabled") } }
    var cpuThreshold: Double { didSet { save(cpuThreshold, "cpuThreshold") } }
    var gpuEnabled: Bool { didSet { save(gpuEnabled, "gpuEnabled") } }
    var gpuThreshold: Double { didSet { save(gpuThreshold, "gpuThreshold") } }
    var tempEnabled: Bool { didSet { save(tempEnabled, "tempEnabled") } }
    var tempThreshold: Double { didSet { save(tempThreshold, "tempThreshold") } }
    var usageGateEnabled: Bool { didSet { save(usageGateEnabled, "usageGateEnabled") } }
    var usageMinTemp: Double { didSet { save(usageMinTemp, "usageMinTemp") } }
    var engageDelay: Double { didSet { save(engageDelay, "engageDelay") } }
    var releaseDelay: Double { didSet { save(releaseDelay, "releaseDelay") } }

    var usageMargin: Double { policySettings.usageMargin }
    var tempMargin: Double { policySettings.tempMargin }

    private var policySettings: FanPolicy.Settings {
        FanPolicy.Settings(
            cpuEnabled: cpuEnabled, cpuThreshold: cpuThreshold,
            gpuEnabled: gpuEnabled, gpuThreshold: gpuThreshold,
            tempEnabled: tempEnabled, tempThreshold: tempThreshold,
            usageGateEnabled: usageGateEnabled, usageMinTemp: usageMinTemp,
            engageDelay: engageDelay, releaseDelay: releaseDelay
        )
    }

    // MARK: Live state

    // Views must not observe anything that changes on every tick: SwiftUI keeps a
    // MenuBarExtra window's content alive after it closes, and leaks an observation
    // registration each time that content is invalidated. So the raw samples are not
    // observable, and the copies the menu shows are only updated while it is open.
    @ObservationIgnored private var metrics = Metrics()
    @ObservationIgnored private var decision = FanPolicy.Decision(wantMax: false, triggers: [], countdown: nil)
    @ObservationIgnored private var menuOpen = false

    /// Hottest sensor in whole degrees, for the menu bar label.
    private(set) var labelTemp: Int?
    /// What the open menu shows. Stale while it is closed.
    private(set) var menuReadings = MenuReadings()
    private(set) var fanState: FanState = .automatic
    private(set) var lastError: String?
    private(set) var helperStatus: SMAppService.Status = .notRegistered
    /// Whether the helper answered our most recent XPC call. The SMAppService status query
    /// can fail (error 22) while the daemon is registered and working, so it isn't trusted alone.
    private(set) var helperResponding = false

    /// The helper can be used: registered as enabled, or demonstrably answering calls.
    var helperActive: Bool { helperStatus == .enabled || helperResponding }

    var fansMaxed: Bool { fanState == .max || fanState == .releasing }

    /// Cached, because asking SMAppService is a round trip to another process.
    private(set) var launchAtLogin = false

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            lastError = "Launch at login: \(error.localizedDescription)"
        }
        refreshLaunchAtLogin()
    }

    private func refreshLaunchAtLogin() {
        let enabled = SMAppService.mainApp.status == .enabled
        if enabled != launchAtLogin { launchAtLogin = enabled }
    }

    // MARK: Internals

    private let sampler = MetricsSampler()
    let helper = HelperClient()
    private let interval: TimeInterval = 2
    private let leaseSeconds = 20
    private var timer: Timer?
    private var policy = FanPolicy()
    private var suspended = false   // system asleep
    private(set) var helperBusy = false   // install/uninstall in progress: no fan control
    private var lastHelperProbe = Date.distantPast
    @ObservationIgnored private var lastStatusRefresh = Date.distantPast
    #if DEBUG
    /// Test hook: pretend the SMAppService status query fails, as seen in the field.
    var debugFailStatusQuery = false
    #endif

    init() {
        let d = UserDefaults.standard
        mode = ControlMode(rawValue: d.string(forKey: "mode") ?? "") ?? .thresholds
        cpuEnabled = d.object(forKey: "cpuEnabled") as? Bool ?? true
        cpuThreshold = d.object(forKey: "cpuThreshold") as? Double ?? 85
        gpuEnabled = d.object(forKey: "gpuEnabled") as? Bool ?? true
        gpuThreshold = d.object(forKey: "gpuThreshold") as? Double ?? 85
        tempEnabled = d.object(forKey: "tempEnabled") as? Bool ?? true
        // Hottest-of-~35-sensors runs 70–75 °C at light load on M1 Pro, so default high.
        tempThreshold = d.object(forKey: "tempThreshold") as? Double ?? 90
        usageGateEnabled = d.object(forKey: "usageGateEnabled") as? Bool ?? true
        usageMinTemp = d.object(forKey: "usageMinTemp") as? Double ?? 70
        engageDelay = d.object(forKey: "engageDelay") as? Double ?? 10
        releaseDelay = d.object(forKey: "releaseDelay") as? Double ?? 60

        refreshHelperStatus()
        // A never-registered daemon reports .notFound (status 3), not .notRegistered.
        // Only auto-install once, so an explicit Uninstall sticks across relaunches.
        if CodeSigning.hasTeam, !d.bool(forKey: "didAutoInstallHelper"),
           helperStatus == .notRegistered || helperStatus == .notFound {
            d.set(true, forKey: "didAutoInstallHelper")
            // First launch: register right away so the user gets the Login Items prompt
            // even if the menu bar icon is hidden behind the notch.
            installHelper()
        }
        checkHelperVersion()

        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.willSleep() }
        }
        nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.didWake() }
        }

        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        tick()
    }

    // MARK: Menu

    func menuDidOpen() {
        menuOpen = true
        refreshHelperStatus()
        refreshLaunchAtLogin()
        if !CodeSigning.hasTeam { probeHelperIfNeeded(force: true) }
        publish()
    }

    func menuDidClose() { menuOpen = false }

    /// Copy the latest sample into the observable state, touching it only when it changed.
    private func publish() {
        let temp = metrics.maxTemp.map { Int($0) }
        if temp != labelTemp { labelTemp = temp }
        guard menuOpen else { return }
        let readings = MenuReadings(metrics: metrics, triggers: decision.triggers,
                                    countdown: mode == .thresholds ? decision.countdown : nil)
        if readings != menuReadings { menuReadings = readings }
    }

    // MARK: Tick

    private func tick() {
        metrics = sampler.sample()
        if helperStatus != .enabled {
            // The status query is a round trip to another process, and an unsigned build
            // never reports .enabled, so don't repeat it every tick while nobody is looking.
            if menuOpen || Date().timeIntervalSince(lastStatusRefresh) >= 30 { refreshHelperStatus() }
            probeHelperIfNeeded()
        }
        evaluate()
        if fanState == .max && !helperBusy {
            helper.heartbeat { [weak self] engaged in
                guard let self else { return }
                self.noteHelperReachable(engaged != nil)
                guard self.fanState == .max else { return }
                if engaged != true {
                    // Helper restarted or lease lapsed while we still want max — re-engage now.
                    fgLog("FanGuard: helper lost engaged state, re-engaging")
                    self.fanState = .automatic
                    if !self.suspended && self.mode != .off { self.engage() }
                }
            }
        }
    }

    private func evaluate() {
        let now = Date()
        decision = policy.evaluate(cpu: metrics.cpuUsage, gpu: metrics.gpuUsage, temp: metrics.maxTemp,
                                   settings: policySettings, fansMaxed: fansMaxed, now: now)
        defer { publish() }

        let wantMax: Bool
        switch mode {
        case .off:
            wantMax = false
        case .alwaysMax:
            wantMax = true
        case .thresholds:
            wantMax = decision.wantMax
        }

        guard !suspended, !helperBusy else { return }
        if wantMax && fanState == .automatic {
            if helperActive { engage() }
        } else if !wantMax && fanState == .max {
            // Never gate release on the helper status: if the status query fails while fans
            // are maxed, they must still come back down. A failed restore is retried next tick,
            // and if the helper is truly unreachable its lease expires and it restores itself.
            release()
        }
    }

    // MARK: Actions

    private var metricsSummary: String {
        func value(_ v: Double?, _ unit: String) -> String { v.map { "\(Int($0))\(unit)" } ?? "n/a" }
        return "cpu=\(value(metrics.cpuUsage, "%")) gpu=\(value(metrics.gpuUsage, "%")) temp=\(value(metrics.maxTemp, "°C"))"
    }

    private func engage() {
        let reason: String
        if mode == .alwaysMax {
            reason = "mode Always max"
        } else if decision.triggers.isEmpty {
            reason = "re-engaging after helper lost state"
        } else {
            reason = "\(decision.triggers.joined(separator: ", ")) for \(Int(policy.overDuration(now: Date())))s"
        }
        fgLog("FanGuard: engaging max: \(reason) [\(metricsSummary)]")
        fanState = .engaging
        helper.engageMax(leaseSeconds: leaseSeconds) { [weak self] ok, msg in
            guard let self else { return }
            self.noteHelperReachable(msg != HelperClient.unreachable)
            if ok {
                self.fanState = .max
                self.lastError = nil
            } else {
                self.fanState = .automatic
                self.lastError = "Engage failed: \(msg)"
                fgLog("FanGuard: engage failed: \(msg)")
                // Back off so we don't hammer the helper every tick.
                self.policy.restartEngageTimer(now: Date())
            }
        }
    }

    private func release() {
        let reason = mode == .off ? "mode Off" : "calm for \(Int(policy.calmDuration(now: Date())))s"
        fgLog("FanGuard: releasing fans: \(reason) [\(metricsSummary)]")
        fanState = .releasing
        helper.restoreAutomatic { [weak self] ok, msg in
            guard let self else { return }
            self.noteHelperReachable(msg != HelperClient.unreachable)
            self.fanState = ok ? .automatic : .max
            if !ok { fgLog("FanGuard: restore failed: \(msg)") }
            self.lastError = ok ? nil : "Restore failed: \(msg)"
            self.policy.resetCalm()
        }
    }

    private func willSleep() {
        suspended = true
        if fansMaxed || fanState == .engaging {
            fanState = .automatic
            _ = helper.restoreAutomaticSync(timeout: 2)
        }
    }

    private func didWake() {
        suspended = false
        policy.reset()
    }

    /// Called from applicationWillTerminate.
    func shutdown() {
        timer?.invalidate()
        if fanState != .automatic {
            helper.restoreAutomaticSync()
        }
    }

    // MARK: Helper management

    func refreshHelperStatus() {
        lastStatusRefresh = Date()
        var status = helper.status
        #if DEBUG
        if debugFailStatusQuery { status = .notFound }
        #endif
        if status != helperStatus {
            fgLog("FanGuard: helper status \(helperStatus.name) -> \(status.name)")
            helperStatus = status
        }
    }

    /// While the status query says the helper isn't enabled, check whether it answers anyway.
    /// Rate-limited, since each call keeps an otherwise idle helper alive.
    func probeHelperIfNeeded(force: Bool = false) {
        guard !helperBusy, force || Date().timeIntervalSince(lastHelperProbe) >= 30 else { return }
        lastHelperProbe = Date()
        helper.version { [weak self] running in
            self?.noteHelperReachable(running != nil)
        }
    }

    private func noteHelperReachable(_ reachable: Bool) {
        guard reachable != helperResponding else { return }
        helperResponding = reachable
        fgLog("FanGuard: helper \(reachable ? "responding" : "unreachable") (status \(helperStatus.name))")
    }

    func installHelper() {
        // An unsigned build cannot register with SMAppService; its helper is installed by hand.
        guard CodeSigning.hasTeam else {
            probeHelperIfNeeded(force: true)
            return
        }
        fgLog("FanGuard: install requested (status=\(helperStatus.name))")
        do {
            try helper.register()
            lastError = nil
        } catch {
            fgLog("FanGuard: register failed: \(error)")
            lastError = "Install failed: \(error.localizedDescription)"
        }
        refreshHelperStatus()
        fgLog("FanGuard: status after install = \(helperStatus.name)")
        if helperStatus == .requiresApproval { helper.openLoginItems() }
    }

    /// Restore fans, then unregister the daemon. Control is paused (`helperBusy`) for the
    /// whole sequence so the tick loop can't re-engage the fans mid-uninstall.
    func uninstallHelper(then: (() -> Void)? = nil) {
        guard CodeSigning.hasTeam, !helperBusy else { return }
        helperBusy = true
        fgLog("FanGuard: uninstall requested (fanState=\(fanState), status=\(helperStatus.name))")
        helper.restoreAutomatic { [weak self] ok, msg in
            guard let self else { return }
            fgLog("FanGuard: pre-uninstall restore ok=\(ok) (\(msg))")
            self.fanState = .automatic
            // Even if restore failed, unregistering SIGTERMs the helper, which restores on exit.
            self.helper.unregister { error in
                if let error {
                    fgLog("FanGuard: unregister failed: \(error)")
                    self.lastError = "Uninstall failed: \(error.localizedDescription)"
                } else {
                    fgLog("FanGuard: helper unregistered")
                    self.lastError = nil
                }
                self.helperBusy = false
                self.noteHelperReachable(false)
                self.refreshHelperStatus()
                fgLog("FanGuard: status after uninstall = \(self.helperStatus.name)")
                then?()
            }
        }
    }

    func openLoginItems() { helper.openLoginItems() }

    /// Re-register if the bundled helper is newer than the running one.
    private func checkHelperVersion() {
        guard helperStatus == .enabled else { return }
        helper.version { [weak self] running in
            guard let self, let running, running != FanGuardIDs.helperVersion else { return }
            fgLog("FanGuard: helper \(running) != bundled \(FanGuardIDs.helperVersion), re-registering")
            self.uninstallHelper { [weak self] in self?.installHelper() }
        }
    }

    // MARK: Persistence

    private func save(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }
}

extension SMAppService.Status {
    var name: String {
        switch self {
        case .notRegistered: return "notRegistered"
        case .enabled: return "enabled"
        case .requiresApproval: return "requiresApproval"
        case .notFound: return "notFound"
        @unknown default: return "unknown(\(rawValue))"
        }
    }
}
