import AppKit
import YcodeIDECore

/// Device Hub ▸ Add Device ▸ Apple TV… (b7-tvos; `device-hub.md` §2.3 the
/// New Simulator form, §I.11 the Vision Pro's form it follows): with a tvOS
/// runtime set up in Settings ▸ Components ▸ Simulator Host, it creates an
/// Apple TV of Ycode's (Name, OS Version "tvOS 27.2", Model "Apple TV 4K
/// (3rd generation) (at 1080p)" or "Apple TV 4K (3rd generation)"). Its row
/// is a tvOS device with the TV glyph; Start boots it with
/// `--device-type <id>` on the tvOS runtime root.
extension DevicesController {
    /// Whether Add Device can create Apple TVs (a tvOS runtime root is set up).
    public var canCreateTVDevices: Bool { pairing.createDevice != nil && !(pairing.runtimeChoices?("tvOS") ?? []).isEmpty }

    @objc public func newTVDeviceChosen(_ sender: Any?) { presentNewTVDevice() }

    /// Add Device ▸ Apple TV…: a new Apple TV simulator of Ycode's on the
    /// host. Its directory is made when it first starts.
    @discardableResult
    public func presentNewTVDevice() -> HubDeviceForm {
        let form = HubDeviceForm(kind: .newTV, title: "New Apple TV Simulator",
                                 message: "An Apple TV simulator of XIDE's. Start it to boot it to its home screen; the remote is beside it.",
                                 button: "Create", phoneChoices: [], watchRuntimeChoices: [],
                                 visionRuntimeChoices: pairing.runtimeChoices?("tvOS") ?? [])
        present(form) { [weak self] ok in
            guard ok, let self, let row = self.create(form.vision) else { return }
            if let i = self.rows.firstIndex(where: { $0.identifier == row.identifier }) { self.select(row: i) }
        }
        return form
    }
}
