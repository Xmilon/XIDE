import Foundation
import SwiftUI
import YcodeIDECore
import YcodeIDEShell
import YcodeXcodebuild

/// The Distribute App / Validate App sheet (`specs/ide/distribution.md`
/// §4), laid out as the macOS IDE's `DistributeAppSheetController`: the
/// page header, a line, the page, a line, and Cancel at the left with Back
/// and Next (Distribute, Export, Upload, Validate, Done) at the right.
struct DistributeAppSheet: View {
    var model: DistributionShellModel
    @Environment(\.colorScheme) private var scheme

    static let size = CGSize(width: 720, height: 500)

    var body: some View {
        let c = ShellColors(scheme)
        let f = model.flow
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: tr(f.title)).font(.system(size: 17, weight: .semibold)).foregroundStyle(c.label)
                .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 14)
                .shellTarget("distribute title")
            Hairline(color: c.separator)
            page(f, c)
                .padding(.horizontal, 24).padding(.vertical, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Hairline(color: c.separator)
            buttons(f, c).frame(height: 52)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(c.content)
        .shellTarget("distribute sheet")
    }

    @ViewBuilder
    func page(_ f: DistributionFlow, _ c: ShellColors) -> some View {
        switch f.page {
        case .methods: methods(f, c)
        case .customMethod:
            radios(f.customMethods.map { ($0.method, $0.title, "") }, selected: f.customMethod, c) { m in model.update { $0.customMethod = m } }
        case .destination:
            radios([("upload", "Upload", "Upload your app to App Store Connect."), ("export", "Export", "Sign and export without uploading.")],
                   selected: f.destination, c) { d in model.update { $0.destination = d } }
        case .options: options(f, c)
        case .resign: resign(f, c)
        case .review: review(f, c)
        case .progress: progress(f, c)
        case .result: result(f, c)
        }
    }

    func methods(_ f: DistributionFlow, _ c: ShellColors) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(f.rows, id: \.title) { row in
                let on = row.preset == f.preset
                HStack(spacing: 14) {
                    Image(systemName: row.symbol).font(.system(size: 22)).foregroundStyle(on ? Color.white : c.accent).frame(width: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: tr(row.title)).font(.system(size: 13, weight: .semibold)).foregroundStyle(on ? Color.white : c.label)
                        Text(verbatim: tr(row.detail)).font(ShellFonts.small).foregroundStyle(on ? Color.white.opacity(0.85) : c.secondaryLabel).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .frame(height: 54)
                .background { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? c.accent : Color.clear) }
                .contentShape(Rectangle())
                .onTapGesture { model.choose(row.preset) }
                .accessibilityLabel(tr(row.title))
                .shellTarget("distribute method \(row.title)")
            }
        }
    }

    func radios(_ items: [(id: String, title: String, detail: String)], selected: String, _ c: ShellColors, choose: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(items, id: \.id) { item in
                Button { choose(item.id) } label: {
                    HStack(spacing: 8) {
                        // A radio button: a ring, filled with the accent and a white dot when on.
                        ZStack {
                            // Off: a field-filled ring in light, a raised gray disc in dark (as macOS).
                            Circle().fill(item.id == selected ? c.accent : (c.dark ? c.segmentPill : c.fieldFill))
                            Circle().stroke(item.id == selected ? c.accent : (c.dark ? c.tertiaryLabel : c.fieldStroke), lineWidth: 1)
                            if item.id == selected { Circle().fill(Color.white).frame(width: 6, height: 6) }
                        }
                        .frame(width: 14, height: 14)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: tr(item.title)).font(.system(size: 13, weight: .medium)).foregroundStyle(c.label)
                            if !item.detail.isEmpty { Text(verbatim: tr(item.detail)).font(ShellFonts.small).foregroundStyle(c.secondaryLabel) }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .shellTarget("distribute choice \(item.id)")
            }
        }
    }

    func check(_ title: String, _ on: Bool, enabled: Bool = true, _ c: ShellColors, _ set: @escaping (inout DistributionFlow, Bool) -> Void) -> some View {
        Toggle(tr(title), isOn: Binding(get: { on }, set: { v in model.update { set(&$0, v) } }))
            .toggleStyle(.checkbox)
            .font(ShellFonts.row)
            .disabled(!enabled)
            .shellTarget("distribute option \(title)")
    }

    @ViewBuilder
    func options(_ f: DistributionFlow, _ c: ShellColors) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if f.isAppStore {
                check("Upload your app's symbols to receive symbolicated reports from Apple", f.uploadSymbols, c) { $0.uploadSymbols = $1 }
                check("Manage Version and Build Number", f.manageVersionAndBuildNumber, c) { $0.manageVersionAndBuildNumber = $1 }
                check("Strip Swift symbols", f.stripSwiftSymbols, c) { $0.stripSwiftSymbols = $1 }
                check("TestFlight internal testing only", f.testFlightInternalOnly, enabled: false, c) { $0.testFlightInternalOnly = $1 }
                Text(verbatim: tr("App Store Connect's public API cannot mark a build internal-only; mark it in App Store Connect after the upload."))
                    .font(ShellFonts.small).foregroundStyle(c.secondaryLabel)
            } else {
                let values = [DistributionValues.thinningNone, DistributionValues.thinningAllVariants] + ArchiveExporter.thinningModels
                let titles = ["None", "All compatible device variants"] + ArchiveExporter.thinningModels
                HStack(spacing: 8) {
                    Text(verbatim: tr("App Thinning:")).font(ShellFonts.row).foregroundStyle(c.label)
                    Menu {
                        ForEach(Array(values.enumerated()), id: \.offset) { p in
                            Button(tr(titles[p.offset])) { model.update { $0.thinning = p.element } }
                        }
                    } label: {
                        Text(verbatim: tr(titles[values.firstIndex(of: f.thinning) ?? 0])).font(ShellFonts.row).foregroundStyle(c.label)
                            .padding(.horizontal, 10).frame(height: 22)
                            .background { RoundedRectangle(cornerRadius: 5, style: .continuous).fill(c.popUpFill) }
                    }
                    .menuStyle(.borderlessButton)
                    .shellTarget("distribute thinning")
                }
                check("Include manifest for over-the-air installation", f.includeManifest, c) { $0.includeManifest = $1 }
                if f.includeManifest {
                    field("App URL:", f.manifestAppURL, c) { v in model.update { $0.manifestAppURL = v } }
                    field("Display Image URL:", f.manifestDisplayImageURL, c) { v in model.update { $0.manifestDisplayImageURL = v } }
                    field("Full Size Image URL:", f.manifestFullSizeImageURL, c) { v in model.update { $0.manifestFullSizeImageURL = v } }
                }
                check("Strip Swift symbols", f.stripSwiftSymbols, c) { $0.stripSwiftSymbols = $1 }
            }
        }
    }

    func field(_ label: String, _ value: String, _ c: ShellColors, set: @escaping (String) -> Void) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: tr(label)).font(ShellFonts.row).foregroundStyle(c.label).frame(width: 130, alignment: .trailing)
            TextField("https://", text: Binding(get: { value }, set: set))
                .textFieldStyle(.roundedBorder).frame(width: 420)
                .shellTarget("distribute field \(label)")
        }
    }

    @ViewBuilder
    func resign(_ f: DistributionFlow, _ c: ShellColors) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            radios([("automatic", "Automatically manage signing", "Ycode picks an installed certificate and profile for each item."),
                    ("manual", "Manually manage signing", "Choose the certificate and the profiles.")],
                   selected: f.automaticSigning ? "automatic" : "manual", c) { s in
                model.update { $0.automaticSigning = s == "automatic"; if s == "automatic" { $0.manualCertificate = nil } }
            }
            if !f.automaticSigning {
                let certs = model.certificates
                HStack(spacing: 8) {
                    Text(verbatim: tr("Distribution certificate:")).font(ShellFonts.row).foregroundStyle(c.label)
                    Menu {
                        ForEach(certs, id: \.hash) { cert in Button(cert.name) { model.update { $0.manualCertificate = cert.hash } } }
                    } label: {
                        Text(verbatim: certs.first { $0.hash == f.manualCertificate }?.name ?? tr(certs.isEmpty ? "No certificates" : "Choose a certificate"))
                            .font(ShellFonts.row).foregroundStyle(c.label).padding(.horizontal, 10).frame(height: 22)
                            .background { RoundedRectangle(cornerRadius: 5, style: .continuous).fill(c.popUpFill) }
                    }
                    .menuStyle(.borderlessButton)
                    .shellTarget("distribute certificate")
                }
                Text(verbatim: tr("Profiles: the newest installed profile of the method's type that contains the certificate."))
                    .font(ShellFonts.small).foregroundStyle(c.secondaryLabel)
            }
        }
    }

    @ViewBuilder
    func review(_ f: DistributionFlow, _ c: ShellColors) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                switch model.review {
                case .success(let items)?:
                    ForEach(Array(items.enumerated()), id: \.offset) { p in
                        let item = p.element
                        Text(verbatim: item.name).font(.system(size: 13, weight: .bold)).foregroundStyle(c.label).padding(.top, p.offset == 0 ? 0 : 10)
                        ForEach([("Bundle Identifier", item.bundleIdentifier), ("Version", item.version), ("Certificate", item.certificate),
                                 ("Team", item.team), ("Profile", item.profile)], id: \.0) { l in
                            HStack(spacing: 6) {
                                Text(verbatim: "\(l.0):").font(.system(size: 12)).foregroundStyle(c.secondaryLabel)
                                Text(verbatim: l.1).font(.system(size: 12)).foregroundStyle(c.label)
                            }
                            .padding(.leading, 12)
                        }
                        if !item.entitlements.isEmpty {
                            Text(verbatim: tr("Entitlements:")).font(.system(size: 12)).foregroundStyle(c.secondaryLabel).padding(.leading, 12)
                            ForEach(item.entitlements, id: \.0) { e in
                                Text(verbatim: "\(e.0): \(e.1)").font(.system(size: 12)).foregroundStyle(c.label).padding(.leading, 24)
                            }
                        }
                    }
                    Text(verbatim: tr(summary(f))).font(.system(size: 12)).foregroundStyle(c.secondaryLabel).padding(.top, 12)
                case .failure(let e)?:
                    Text(verbatim: tr(e.message)).font(.system(size: 13, weight: .bold)).foregroundStyle(c.label)
                    if let r = e.recovery { Text(verbatim: tr(r)).font(.system(size: 12)).foregroundStyle(c.secondaryLabel) }
                case nil:
                    EmptyView()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .shellTarget("distribute review")
    }

    func summary(_ f: DistributionFlow) -> String {
        var opts = ["Method: \(f.method)", "Destination: \(f.uploads ? "Upload" : "Export")"]
        if f.isAppStore { opts.append("Symbols: \(f.uploadSymbols ? "Upload" : "Don't upload")") } else {
            opts.append("Thinning: \(f.thinning)")
            if f.includeManifest { opts.append("Manifest: \(f.manifestAppURL)") }
        }
        return opts.joined(separator: "   ·   ")
    }

    func progress(_ f: DistributionFlow, _ c: ShellColors) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Spacer(minLength: 0).frame(height: 110)
            Text(verbatim: tr(f.progressLines.last ?? (f.uploads ? "Preparing…" : "Packaging…"))).font(ShellFonts.row).foregroundStyle(c.label)
            ProgressView(value: f.progressFraction).frame(width: Self.size.width - 48)
        }
        .shellTarget("distribute progress")
    }

    @ViewBuilder
    func result(_ f: DistributionFlow, _ c: ShellColors) -> some View {
        let failed: Bool = { if case .failed = f.outcome { return true }; return false }()
        VStack(spacing: 12) {
            Spacer(minLength: 0).frame(height: 60)
            Image(systemName: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 44)).foregroundStyle(failed ? c.warning : c.success)
            Text(verbatim: tr(f.outcome?.message ?? "")).font(ShellFonts.row).foregroundStyle(c.label).multilineTextAlignment(.center)
                .frame(maxWidth: Self.size.width - 120)
                .shellTarget("distribute result message")
            switch f.outcome {
            case .failed(let errors)?:
                ForEach(Array(errors.dropFirst().enumerated()), id: \.offset) { e in
                    Text(verbatim: tr("• " + e.element)).font(ShellFonts.small).foregroundStyle(c.label).frame(maxWidth: Self.size.width - 120, alignment: .leading)
                }
            case .exported(let url)?:
                Button { DesktopFiles.reveal(url) { _ in } } label: {
                    Text(verbatim: tr(OrganizerState.showInFilesTitle)).font(ShellFonts.row).foregroundStyle(c.label)
                        .padding(.horizontal, 12).frame(height: 23)
                        .background { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(c.capsuleFill) }
                }
                .buttonStyle(.plain)
                .shellTarget("distribute show in files")
            case .validated(let warnings)?:
                ForEach(Array(warnings.enumerated()), id: \.offset) { w in
                    Text(verbatim: tr("• " + w.element)).font(ShellFonts.small).foregroundStyle(c.secondaryLabel).frame(maxWidth: Self.size.width - 120, alignment: .leading)
                }
            default:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity)
    }

    func buttons(_ f: DistributionFlow, _ c: ShellColors) -> some View {
        HStack(spacing: 10) {
            if f.page != .result {
                pill("Cancel", enabled: f.page != .progress, prominent: false, c) { model.cancel() }.shellTarget("distribute cancel")
            }
            Text(verbatim: tr(f.page == .progress ? "" : (model.blocker ?? ""))).font(ShellFonts.small).foregroundStyle(c.secondaryLabel).lineLimit(1)
                .shellTarget("distribute blocker")
            Spacer(minLength: 0)
            let showBack = !(f.page == .methods || (f.mode == .validate && f.page == .resign) || f.page == .result)
            if showBack { pill("Back", enabled: f.canGoBack, prominent: false, c) { model.back() }.shellTarget("distribute back") }
            pill(f.nextTitle, enabled: model.blocker == nil, prominent: true, c) { model.advance() }.shellTarget("distribute next")
        }
        .padding(.horizontal, 20)
    }

    func pill(_ title: String, enabled: Bool, prominent: Bool, _ c: ShellColors, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: tr(title)).font(ShellFonts.row).foregroundStyle(prominent ? Color.white : c.label)
                .padding(.horizontal, 14).frame(minWidth: 90, minHeight: 24)
                .background { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(prominent ? c.accent : c.capsuleFill) }
                .opacity(enabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}
