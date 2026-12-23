//
//  HelperClient.swift
//  FanGuard
//
//  Installs (SMAppService) and talks to (XPC) the privileged helper.
//

import Foundation
import os
import ServiceManagement

final class HelperClient {
    /// Message passed to engage/restore replies when the XPC call itself failed.
    static let unreachable = "helper unreachable"

    private var connection: NSXPCConnection?
    private let lock = NSLock()
    private let service = SMAppService.daemon(plistName: FanGuardIDs.helperPlist)

    var status: SMAppService.Status { service.status }

    // MARK: Install / uninstall

    func register() throws {
        try service.register()
    }

    /// Completion is delivered on the main queue.
    func unregister(_ completion: @escaping (Error?) -> Void) {
        dropConnection()
        service.unregister { error in
            DispatchQueue.main.async { completion(error) }
        }
    }

    func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }

    // MARK: Calls (replies are delivered on the main queue)

    func version(_ reply: @escaping (String?) -> Void) {
        call(onError: { reply(nil) }) { $0.version { v in DispatchQueue.main.async { reply(v) } } }
    }

    func engageMax(leaseSeconds: Int, _ reply: @escaping (Bool, String) -> Void) {
        call(onError: { reply(false, Self.unreachable) }) {
            $0.engageMax(leaseSeconds: leaseSeconds) { ok, msg in DispatchQueue.main.async { reply(ok, msg) } }
        }
    }

    func heartbeat(_ reply: @escaping (Bool?) -> Void) {
        call(onError: { reply(nil) }) {
            $0.heartbeat { engaged in DispatchQueue.main.async { reply(engaged) } }
        }
    }

    func restoreAutomatic(_ reply: @escaping (Bool, String) -> Void) {
        call(onError: { reply(false, Self.unreachable) }) {
            $0.restoreAutomatic { ok, msg in DispatchQueue.main.async { reply(ok, msg) } }
        }
    }

    /// Blocking restore for app termination (main thread is about to exit).
    @discardableResult
    func restoreAutomaticSync(timeout: TimeInterval = 3) -> Bool {
        guard let conn = currentConnection() else { return false }
        let done = DispatchSemaphore(value: 0)
        let result = OSAllocatedUnfairLock(initialState: false)
        let proxy = conn.remoteObjectProxyWithErrorHandler { _ in done.signal() } as? FanHelperProtocol
        guard let proxy else { return false }
        proxy.restoreAutomatic { ok, _ in
            result.withLock { $0 = ok }
            done.signal()
        }
        _ = done.wait(timeout: .now() + timeout)
        return result.withLock { $0 }
    }

    /// Closes the active XPC connection so the helper daemon can exit when idle.
    func disconnect() {
        dropConnection()
    }

    // MARK: Connection

    private func call(onError: @escaping () -> Void, _ body: (FanHelperProtocol) -> Void) {
        guard let conn = currentConnection(),
              let proxy = conn.remoteObjectProxyWithErrorHandler({ error in
                  fgLog("FanGuard: XPC error \(error.localizedDescription)")
                  DispatchQueue.main.async { onError() }
              }) as? FanHelperProtocol
        else {
            DispatchQueue.main.async { onError() }
            return
        }
        body(proxy)
    }

    private func currentConnection() -> NSXPCConnection? {
        lock.lock()
        defer { lock.unlock() }
        if let connection { return connection }

        let conn = NSXPCConnection(machServiceName: FanGuardIDs.helper, options: .privileged)
        conn.remoteObjectInterface = NSXPCInterface(with: FanHelperProtocol.self)
        if let requirement = CodeSigning.requirement(forIdentifier: FanGuardIDs.helper) {
            conn.setCodeSigningRequirement(requirement) // only talk to our own helper
        }
        let id = ObjectIdentifier(conn)
        conn.invalidationHandler = { [weak self] in self?.clear(id) }
        conn.interruptionHandler = { fgLog("FanGuard: helper connection interrupted") }
        conn.resume()
        connection = conn
        return conn
    }

    private func clear(_ id: ObjectIdentifier) {
        lock.lock()
        defer { lock.unlock() }
        if let connection, ObjectIdentifier(connection) == id { self.connection = nil }
    }

    private func dropConnection() {
        lock.lock()
        let conn = connection
        connection = nil
        lock.unlock()
        conn?.invalidate()
    }
}
