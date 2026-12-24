#if os(Linux)
import Foundation
import SwiftUI
import YcodeIDEShell
import YcodeRemoteViewer
import YcodeSimControl

/// Device Hub's fleet items on Linux (docs/beta7/b7-pool.md §6), as on
/// macOS: a device's Pause or Resume, Save State…, Restore State ▸, Resource
/// Limits… and Return to Pool (after Open in New Window), and the sidebar's
/// Pools section. Ycode-only UI: HIG with Liquid Glass (a material card
/// with a hairline rim, continuous corners).
struct DeviceHubFleetItems: View {
    var device: DeviceHubDevice
    var fleet = DeviceHubFleet.shared

    var body: some View {
        ForEach(Array(fleet.items(for: device).enumerated()), id: \.offset) { pair in
            let i = pair.element
            if i.separated { Divider() }
            if i.children.isEmpty {
                Button(tr(i.title)) { if let a = i.action { fleet.perform(a, on: device) } }
                    .disabled(!i.enabled || fleet.busy)
            } else {
                Menu(tr(i.title)) {
                    ForEach(Array(i.children.enumerated()), id: \.offset) { c in
                        Button(tr(c.element.title)) { if let a = c.element.action { fleet.perform(a, on: device) } }
                            .disabled(!c.element.enabled || fleet.busy)
                    }
                }
                .disabled(!i.enabled)
            }
        }
    }
}

/// The sidebar's Pools section: each pool's name, type and OS, a dot per
/// device (ready green, leased blue, busy orange, paused grey, failed red),
/// its summary and memory, and Take Device.
struct DeviceHubPoolsSection: View {
    var model: DeviceHubShellModel
    var dark: Bool
    var fleet = DeviceHubFleet.shared
    typealias P = DeviceChromePalette

    var body: some View {
        let rows = fleet.poolRows
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(verbatim: tr(FleetHubText.poolsSection)).font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(chromeHex: P.secondaryLabel(dark: dark)))
                Spacer(minLength: 0)
                if fleet.busy { ProgressView().controlSize(.small) }
            }
            .padding(.leading, 8)
            .frame(height: 28)
            if rows.isEmpty {
                Text(verbatim: tr(FleetHubText.noPools)).font(.system(size: 11)).foregroundStyle(Color(chromeHex: P.secondaryLabel(dark: dark)))
                    .padding(.horizontal, 8)
                    .shellTarget("hub pools empty")
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { pair in
                card(pair.element.host, pair.element.row)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .onAppear {
            fleet.banner = { [weak model] in model?.showBanner($0, seconds: 3) }
            fleet.startPolling()
        }
        .onDisappear { fleet.stopPolling() }
        .shellTarget("hub pools")
    }

    func card(_ host: String, _ r: FleetHubText.PoolRow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(verbatim: r.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(chromeHex: P.label(dark: dark))).lineLimit(1)
                Spacer(minLength: 4)
                Button(tr(FleetHubText.takeFromPool)) { fleet.take(pool: r.name, host: host) }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11, weight: .medium))
                    .disabled(!r.canTake || fleet.busy)
                    .shellTarget("hub pool \(r.name) take")
            }
            Text(verbatim: tr(r.subtitle)).font(.system(size: 11)).foregroundStyle(Color(chromeHex: P.secondaryLabel(dark: dark))).lineLimit(1)
            HStack(spacing: 4) {
                ForEach(Array(r.dots.enumerated()), id: \.offset) { d in
                    Circle().fill(Self.color(d.element.kind)).frame(width: 8, height: 8).help(tr(d.element.help))
                }
                Spacer(minLength: 4)
                Text(verbatim: tr(r.memory)).font(.system(size: 10)).foregroundStyle(Color(chromeHex: P.secondaryLabel(dark: dark)))
            }
            Text(verbatim: tr(r.summary)).font(.system(size: 11)).foregroundStyle(Color(chromeHex: P.secondaryLabel(dark: dark))).lineLimit(1)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Material.regular))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(chromeHex: P.capsuleRim(dark: dark)), lineWidth: 0.5))
        .shellTarget("hub pool \(r.name)")
    }

    static func color(_ k: FleetHubText.DotKind) -> Color {
        switch k {
        case .ready: Color(chromeHex: 0x34C759)
        case .leased: Color(chromeHex: 0x007AFF)
        case .busy: Color(chromeHex: 0xFF9F0A)
        case .paused: Color(chromeHex: 0x8E8E93)
        case .failed: Color(chromeHex: 0xFF3B30)
        }
    }
}

/// Save State… and Resource Limits…: small glass sheets over the hub.
struct DeviceHubFleetSheets: View {
    var dark: Bool
    var fleet = DeviceHubFleet.shared
    @State private var name = ""
    @State private var memory = 0
    @State private var cpus = 0
    typealias P = DeviceChromePalette

    var body: some View {
        if let d = fleet.savingDevice {
            sheet(title: "Save State of \(d.name)", target: "hub save state") {
                TextField("Name", text: $name).textFieldStyle(.roundedBorder).shellTarget("hub save state name")
                Text(verbatim: tr("The device's data and its last saved run are kept under this name. Restore puts them back into a shut-down device of the same type and OS."))
                    .font(.system(size: 11)).foregroundStyle(Color(chromeHex: P.secondaryLabel(dark: dark)))
                HStack {
                    Spacer()
                    Button("Cancel") { fleet.savingDevice = nil }.shellTarget("hub save state cancel")
                    Button("Save") {
                        let n = name
                        fleet.savingDevice = nil
                        fleet.perform(.saveState, on: d, stateName: n)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(name.isEmpty)
                    .shellTarget("hub save state save")
                }
            }
            .onAppear { name = "" }
        } else if let d = fleet.limitsDevice {
            sheet(title: "Resource Limits of \(d.name)", target: "hub limits") {
                HStack {
                    Text(verbatim: tr("Memory")).font(.system(size: 13)).foregroundStyle(Color(chromeHex: P.label(dark: dark)))
                    Spacer(minLength: 8)
                    Picker("Memory", selection: $memory) {
                        ForEach(Array(FleetHubText.memoryChoices.enumerated()), id: \.offset) { Text(tr(FleetHubText.memoryTitle($0.element))).tag($0.offset) }
                    }
                    .labelsHidden()
                    .shellTarget("hub limits memory")
                }
                HStack {
                    Text(verbatim: tr("CPUs")).font(.system(size: 13)).foregroundStyle(Color(chromeHex: P.label(dark: dark)))
                    Spacer(minLength: 8)
                    Picker("CPUs", selection: $cpus) {
                        ForEach(Array(FleetHubText.cpuChoices.enumerated()), id: \.offset) { Text(tr(FleetHubText.cpuTitle($0.element))).tag($0.offset) }
                    }
                    .labelsHidden()
                    .shellTarget("hub limits cpus")
                }
                Text(verbatim: tr(fleet.limitsSummary(of: d))).font(.system(size: 11)).foregroundStyle(Color(chromeHex: P.secondaryLabel(dark: dark)))
                HStack {
                    Spacer()
                    Button("Cancel") { fleet.limitsDevice = nil }.shellTarget("hub limits cancel")
                    Button("Apply") {
                        fleet.setLimits(.init(memory: FleetHubText.memoryChoices[memory], cpus: FleetHubText.cpuChoices[cpus]), for: d)
                    }
                    .buttonStyle(.borderedProminent)
                    .shellTarget("hub limits apply")
                }
            }
            .onAppear {
                let l = fleet.limits(of: d)
                memory = FleetHubText.memoryChoices.firstIndex(of: l.memory) ?? 0
                cpus = FleetHubText.cpuChoices.firstIndex(of: l.cpus) ?? 0
            }
        }
    }

    func sheet<C: View>(title: String, target: String, @ViewBuilder _ content: () -> C) -> some View {
        ZStack {
            Color.black.opacity(0.18)
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: tr(title)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(chromeHex: P.label(dark: dark)))
                content()
            }
            .padding(16)
            .frame(width: 340)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Material.ultraThick))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color(chromeHex: P.capsuleRim(dark: dark)), lineWidth: 0.5))
            .shellTarget(target)
        }
    }
}
#endif
