//
//  FanGuardApp.swift
//  FanGuard
//

import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var controller: FanController?

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { Self.controller?.shutdown() }
    }

    #if DEBUG
    /// Debug-only test hooks: `open fanguard://helper/install` / `open fanguard://helper/uninstall`,
    /// `fanguard://helper/unregister-only` (skip the restore call),
    /// `fanguard://helper/fail-status` / `fanguard://helper/restore-status` (simulate the status
    /// query failing), and `fanguard://mode/thresholds|max|off`.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            for url in urls where url.scheme == "fanguard" {
                fgLog("FanGuard: debug URL \(url.absoluteString)")
                guard let controller = Self.controller else { continue }
                switch (url.host, url.path) {
                case ("helper", "/install"): controller.installHelper()
                case ("helper", "/uninstall"): controller.uninstallHelper()
                case ("helper", "/unregister-only"):
                    // Unregister without asking the helper to restore first, for when it can't be
                    // spawned (e.g. its launchd job belongs to an earlier install).
                    controller.helper.unregister { error in
                        fgLog("FanGuard: unregister-only: \(error.map { "\($0)" } ?? "ok")")
                        controller.refreshHelperStatus()
                    }
                case ("helper", "/fail-status"): controller.debugFailStatusQuery = true; controller.refreshHelperStatus()
                case ("helper", "/restore-status"): controller.debugFailStatusQuery = false; controller.refreshHelperStatus()
                case ("mode", "/thresholds"): controller.mode = .thresholds
                case ("mode", "/max"): controller.mode = .alwaysMax
                case ("mode", "/off"): controller.mode = .off
                default: break
                }
            }
        }
    }
    #endif
}

@main
struct FanGuardApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var controller: FanController

    init() {
        let c = FanController()
        _controller = State(initialValue: c)
        AppDelegate.controller = c
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView(controller: controller)
        } label: {
            MenuBarLabel(controller: controller)
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuBarLabel: View {
    let controller: FanController

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: controller.fansMaxed ? "fan.fill" : "fan")
            if let t = controller.metrics.maxTemp {
                Text("\(Int(t))°")
            }
        }
    }
}
