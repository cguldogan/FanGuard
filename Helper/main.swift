//
//  main.swift
//  FanGuard Helper
//
//  Privileged launchd daemon. Owns all SMC writes. A signed build registers it via
//  SMAppService; an unsigned build installs it by hand with install-helper.sh.
//
//  Safety rules:
//   * Fans are only forced while a client keeps renewing a lease (heartbeat).
//   * Lease expiry, client disconnect, SIGTERM, or helper restart => fans back to automatic.
//

import Foundation

final class FanService: NSObject, NSXPCListenerDelegate, FanHelperProtocol {
    private let queue = DispatchQueue(label: "app.fanguard.helper.smc")
    private let smc = SMC()
    /// Signed build: the app signed by our own team. Unsigned build: the one app binary whose
    /// code-directory hash install-helper.sh wrote into our launchd plist.
    private let clientRequirement: String? = {
        if let requirement = CodeSigning.requirement(forIdentifier: FanGuardIDs.app) { return requirement }
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--client-cdhash"), i + 1 < args.count else { return nil }
        return CodeSigning.requirement(forCDHash: args[i + 1])
    }()

    // State below is only touched on `queue`.
    private var engaged = false
    private var leaseSeconds: TimeInterval = 20
    private var leaseDeadline = Date.distantPast
    private var connections = Set<ObjectIdentifier>()
    private var lastActivity = Date()
    private var fanMaxRPMs: [Double] = []
    private var timer: DispatchSourceTimer?
    private var sigterm: DispatchSourceSignal?

    func start() {
        queue.sync {
            let count = smc.fanCount
            fanMaxRPMs = (0..<count).map { smc.fanMax($0) }
            // If we died while engaged last time, don't leave fans pinned.
            if (0..<count).contains(where: { smc.fanIsForced($0) }) {
                _ = restoreLocked(reason: "stale forced mode at helper start")
            }
        }

        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(200))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t

        signal(SIGTERM, SIG_IGN)
        let s = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
        s.setEventHandler { [weak self] in
            _ = self?.restoreLocked(reason: "SIGTERM")
            exit(0)
        }
        s.resume()
        sigterm = s
    }

    private func tick() {
        let now = Date()
        if engaged && now > leaseDeadline {
            _ = restoreLocked(reason: "lease expired (client stopped sending heartbeats)")
        }
        // launchd relaunches us on demand; don't linger when idle.
        if !engaged && connections.isEmpty && now.timeIntervalSince(lastActivity) > 60 {
            fgLog("FanGuard helper: idle, exiting")
            exit(0)
        }
    }

    // MARK: NSXPCListenerDelegate

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard let requirement = clientRequirement else {
            fgLog("FanGuard helper: no team ID and no pinned client hash; refusing connections")
            return false
        }
        // Messages from a peer that doesn't satisfy this are rejected and the connection invalidated.
        connection.setCodeSigningRequirement(requirement)
        connection.exportedInterface = NSXPCInterface(with: FanHelperProtocol.self)
        connection.exportedObject = self

        let id = ObjectIdentifier(connection)
        connection.invalidationHandler = { [weak self] in
            guard let self else { return }
            self.queue.async {
                self.connections.remove(id)
                self.lastActivity = Date()
                if self.connections.isEmpty && self.engaged {
                    _ = self.restoreLocked(reason: "client disconnected")
                }
            }
        }
        queue.sync {
            connections.insert(id)
            lastActivity = Date()
        }
        connection.resume()
        return true
    }

    // MARK: FanHelperProtocol

    func version(reply: @escaping (String) -> Void) {
        queue.async {
            self.lastActivity = Date()
            reply(FanGuardIDs.helperVersion)
        }
    }

    func engageMax(leaseSeconds: Int, reply: @escaping (Bool, String) -> Void) {
        queue.async {
            self.lastActivity = Date()
            self.leaseSeconds = TimeInterval(min(max(leaseSeconds, 5), 120))
            let count = self.fanMaxRPMs.count
            guard count > 0 else {
                reply(false, "no fans found")
                return
            }
            var failures: [String] = []
            for id in 0..<count {
                let maxRPM = self.fanMaxRPMs[id]
                if !self.smc.setFanForced(id) {
                    failures.append("fan \(id): could not enter forced mode")
                } else if !self.smc.setFanTarget(id, rpm: maxRPM) {
                    failures.append("fan \(id): could not set \(Int(maxRPM)) RPM")
                }
            }
            if failures.isEmpty {
                self.engaged = true
                self.leaseDeadline = Date().addingTimeInterval(self.leaseSeconds)
                fgLog("FanGuard helper: fans engaged at max (lease \(Int(self.leaseSeconds))s)")
                reply(true, "fans at max")
            } else {
                _ = self.restoreLocked(reason: "engage failed")
                reply(false, failures.joined(separator: "; "))
            }
        }
    }

    func heartbeat(reply: @escaping (Bool) -> Void) {
        queue.async {
            self.lastActivity = Date()
            guard self.engaged else {
                reply(false)
                return
            }
            self.leaseDeadline = Date().addingTimeInterval(self.leaseSeconds)
            // Re-assert in case the system took a fan back.
            for (id, maxRPM) in self.fanMaxRPMs.enumerated() {
                if !self.smc.fanIsForced(id) {
                    _ = self.smc.setFanForced(id)
                    _ = self.smc.setFanTarget(id, rpm: maxRPM)
                } else if self.smc.fanTarget(id) < maxRPM - 50 {
                    _ = self.smc.setFanTarget(id, rpm: maxRPM)
                }
            }
            reply(true)
        }
    }

    func restoreAutomatic(reply: @escaping (Bool, String) -> Void) {
        queue.async {
            self.lastActivity = Date()
            let ok = self.restoreLocked(reason: "client request")
            reply(ok, ok ? "fans automatic" : "restore failed")
        }
    }

    // MARK: Private (call on queue)

    private func restoreLocked(reason: String) -> Bool {
        var ok = true
        for id in self.fanMaxRPMs.indices where !smc.setFanAutomatic(id) {
            ok = false
        }
        if !smc.resetFanControl() { ok = false }
        engaged = false
        fgLog("FanGuard helper: fans restored to automatic (\(reason)) ok=\(ok)")
        return ok
    }
}

// `--cdhash-of <path>`: print the code-directory hash of a binary and exit (used by install-helper.sh).
if let i = CommandLine.arguments.firstIndex(of: "--cdhash-of") {
    guard i + 1 < CommandLine.arguments.count,
          let hash = CodeSigning.cdhash(ofPath: CommandLine.arguments[i + 1]) else {
        FileHandle.standardError.write(Data("no code-directory hash found\n".utf8))
        exit(1)
    }
    print(hash)
    exit(0)
}

let service = FanService()
let listener = NSXPCListener(machServiceName: FanGuardIDs.helper)
listener.delegate = service
service.start()
listener.resume()
dispatchMain()
