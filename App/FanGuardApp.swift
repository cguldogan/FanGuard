//
//  FanGuardApp.swift
//  FanGuard
//

import AppKit
import SwiftUI

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var controller: FanController?
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var lastTitle: String?
    private var lastTitleLengthBucket: Int?
    private var lastMaxed: Bool?

    private let normalIcon: NSImage? = {
        let img = NSImage(systemSymbolName: "fan", accessibilityDescription: "FanGuard")
        img?.isTemplate = true
        return img
    }()

    private let maxedIcon: NSImage? = {
        let img = NSImage(systemSymbolName: "fan.fill", accessibilityDescription: "FanGuard (fans at max)")
        img?.isTemplate = true
        return img
    }()

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = FanController()
        self.controller = controller

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = normalIcon
            button.imagePosition = .imageLeading
            button.font = .monospacedDigitSystemFont(ofSize: 0, weight: .regular)
            button.target = self
            button.action = #selector(togglePopover(_:))
        }
        statusItem = item

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        self.popover = popover

        controller.onStatusBarChange = { [weak self] temp, maxed in
            self?.updateStatusButton(temp: temp, maxed: maxed)
        }
        updateStatusButton(temp: controller.labelTemp, maxed: controller.fansMaxed)
    }

    func applicationWillTerminate(_ notification: Notification) {
        popover?.contentViewController = nil
        controller?.shutdown()
    }

    // MARK: Status item & popover

    private func updateStatusButton(temp: Int?, maxed: Bool) {
        guard let statusItem, let button = statusItem.button else { return }
        if lastMaxed != maxed {
            lastMaxed = maxed
            button.image = maxed ? maxedIcon : normalIcon
        }
        let title = temp.map { "\($0)°" } ?? ""
        if lastTitle != title {
            lastTitle = title
            // Keep a fixed status-item length per digit count so title changes don't trigger
            // AppKit _adjustLength / NSStatusItemScene relayouts on every temperature update.
            let bucket = title.count
            if lastTitleLengthBucket != bucket {
                lastTitleLengthBucket = bucket
                button.title = bucket == 0 ? "" : String(repeating: "8", count: max(bucket - 1, 1)) + "°"
                statusItem.length = ceil(button.fittingSize.width)
            }
            button.title = title
        }
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let popover, let button = statusItem?.button, let controller else { return }
        if popover.isShown {
            popover.performClose(sender)
            return
        }
        controller.menuDidOpen()
        let hosting = NSHostingController(rootView: MenuView(controller: controller))
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        // Tear down the SwiftUI hierarchy completely while closed so no hidden views,
        // display lists, or observation registrations stay resident in memory.
        popover?.contentViewController = nil
        controller?.menuDidClose()
    }

    #if DEBUG
    /// Debug-only test hooks: `open fanguard://helper/install` / `open fanguard://helper/uninstall`,
    /// `fanguard://helper/unregister-only` (skip the restore call),
    /// `fanguard://helper/fail-status` / `fanguard://helper/restore-status` (simulate the status
    /// query failing), and `fanguard://mode/thresholds|max|off`.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "fanguard" {
            fgLog("FanGuard: debug URL \(url.absoluteString)")
            guard let controller else { continue }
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
    #endif
}
