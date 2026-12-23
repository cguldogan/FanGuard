//
//  MenuView.swift
//  FanGuard
//

import SwiftUI
import ServiceManagement

struct MenuView: View {
    @Bindable var controller: FanController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            MenuHeader(controller: controller)
            Divider()
            MenuReadingsView(controller: controller)
            Divider()
            Picker("Mode", selection: $controller.mode) {
                ForEach(ControlMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if controller.mode == .thresholds {
                thresholds
            }
            Divider()
            helperSection
            if let error = controller.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 330)
        .onAppear { controller.menuDidOpen() }
        .onDisappear { controller.menuDidClose() }
    }

    // MARK: Sections

    private var thresholds: some View {
        VStack(alignment: .leading, spacing: 8) {
            ThresholdRow(title: "CPU usage", unit: "%", enabled: $controller.cpuEnabled,
                         value: $controller.cpuThreshold, range: 30...100)
            ThresholdRow(title: "GPU usage", unit: "%", enabled: $controller.gpuEnabled,
                         value: $controller.gpuThreshold, range: 30...100)
            ThresholdRow(title: "Temperature", unit: "°C", enabled: $controller.tempEnabled,
                         value: $controller.tempThreshold, range: 50...105)
            ThresholdRow(title: "Usage needs temperature of", unit: "°C", enabled: $controller.usageGateEnabled,
                         value: $controller.usageMinTemp, range: 40...100)
            HStack {
                Stepper("Max after \(Int(controller.engageDelay))s",
                        value: $controller.engageDelay, in: 0...120, step: 5)
                Spacer()
            }
            HStack {
                Stepper("Release after \(Int(controller.releaseDelay))s calm",
                        value: $controller.releaseDelay, in: 10...600, step: 10)
                Spacer()
            }
            Text(captionText)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
    }

    private var captionText: String {
        let trigger = controller.usageGateEnabled
            ? "Temperature triggers max on its own; usage only at \(Int(controller.usageMinTemp))°C or hotter."
            : "Any enabled threshold triggers max."
        return "\(trigger) Release needs all metrics below threshold − \(Int(controller.usageMargin))% / \(Int(controller.tempMargin))°C."
    }

    @ViewBuilder
    private var helperSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if controller.helperActive {
                    Label("Helper active", systemImage: "checkmark.shield").foregroundStyle(.green)
                    Spacer()
                    if CodeSigning.hasTeam {
                        Button("Uninstall") { controller.uninstallHelper() }.disabled(controller.helperBusy)
                    }
                } else if controller.helperStatus == .requiresApproval {
                    Label("Approve helper in Login Items", systemImage: "exclamationmark.shield").foregroundStyle(.orange)
                    Spacer()
                    Button("Open") { controller.openLoginItems() }
                } else {
                    Label("Helper not installed", systemImage: "xmark.shield").foregroundStyle(.secondary)
                    Spacer()
                    if CodeSigning.hasTeam {
                        Button("Install") { controller.installHelper() }.disabled(controller.helperBusy)
                    } else {
                        Button("Check again") { controller.probeHelperIfNeeded(force: true) }
                    }
                }
            }
            .font(.callout)
            if !CodeSigning.hasTeam {
                // Unsigned build: macOS will not register the helper, so it is installed by hand.
                Text(controller.helperActive
                     ? "To remove the helper, open Terminal in the FanGuard folder and run:\nsudo ./uninstall-helper.sh"
                     : "This unsigned build cannot install the helper itself. Open Terminal in the FanGuard folder and run:\nsudo ./install-helper.sh\nThen press Check again.")
                    .textSelection(.enabled)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var footer: some View {
        HStack {
            Toggle("Launch at login", isOn: Binding(
                get: { controller.launchAtLogin },
                set: { controller.setLaunchAtLogin($0) }
            ))
            .toggleStyle(.checkbox)
            Spacer()
            Button("Quit") { NSApplication.shared.terminate(nil) }
        }
        .font(.callout)
    }

}

// The parts that change while the menu is open are separate views, each observing as little as
// possible, so a new sample does not invalidate the settings controls.

private struct MenuHeader: View {
    let controller: FanController

    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: controller.fansMaxed ? "fan.fill" : "fan")
                .font(.title2)
                .foregroundStyle(controller.fansMaxed ? .orange : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(stateTitle).font(.headline)
                MenuStatusLine(controller: controller)
            }
            Spacer()
        }
    }

    private var stateTitle: String {
        switch controller.fanState {
        case .automatic: return "Fans: automatic"
        case .engaging: return "Fans: spinning up…"
        case .max: return "Fans: MAX"
        case .releasing: return "Fans: releasing…"
        }
    }
}

private struct MenuStatusLine: View {
    let controller: FanController

    var body: some View {
        let m = controller.menuReadings
        if let countdown = m.countdown {
            Text(countdown).font(.caption).foregroundStyle(.secondary)
        } else if !m.triggers.isEmpty {
            Text(m.triggers.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct MenuReadingsView: View {
    let controller: FanController

    var body: some View {
        let m = controller.menuReadings
        return Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
            GridRow {
                reading("CPU", percent(m.cpuUsage))
                reading("GPU", percent(m.gpuUsage))
            }
            GridRow {
                reading("CPU temp", degrees(m.cpuTemp))
                reading("GPU temp", degrees(m.gpuTemp))
            }
            ForEach(m.fans) { fan in
                GridRow {
                    reading("Fan \(fan.id + 1)", "\(fan.rpm) / \(fan.maxRPM) rpm")
                        .gridCellColumns(2)
                }
            }
        }
    }

    private func reading(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
        .font(.callout)
    }

    private func percent(_ v: Int?) -> String { v.map { "\($0)%" } ?? "–" }
    private func degrees(_ v: Int?) -> String { v.map { "\($0)°C" } ?? "–" }
}

struct ThresholdRow: View {
    let title: String
    let unit: String
    @Binding var enabled: Bool
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Toggle(title, isOn: $enabled).toggleStyle(.checkbox)
                Spacer()
                Text("\(Int(value))\(unit)").monospacedDigit().foregroundStyle(enabled ? .primary : .secondary)
            }
            Slider(value: $value, in: range, step: 1)
                .disabled(!enabled)
        }
    }
}
