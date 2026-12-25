#if os(Windows)
import COVSDL
import Foundation

// Windows' own file dialog, through SDL.

/// What the file dialog asks for.
public struct SystemFileDialog {
    public enum Kind: Sendable { case openFile, openFolder, save }
    public var kind: Kind
    public var allowsMultiple = false
    public var title: String
    public var acceptLabel: String?
    /// The folder to start in; for `.save` with the suggested file name.
    public var location: URL
    /// The only files to show (empty: every file).
    public var extensions: [String] = []

    public init(kind: Kind, title: String, location: URL) {
        self.kind = kind
        self.title = title
        self.location = location
    }
}

/// An open dialog: the filter strings SDL reads until it calls back, and who gets the answer.
private final class OpenDialog: @unchecked Sendable {
    let finish: @MainActor ([URL]?) -> Void
    let filter: UnsafeMutablePointer<SDL_DialogFileFilter>
    init(_ d: SystemFileDialog, finish: @escaping @MainActor ([URL]?) -> Void) {
        self.finish = finish
        filter = .allocate(capacity: 1)
        filter.initialize(to: SDL_DialogFileFilter(name: _strdup(d.extensions.map { "*." + $0 }.joined(separator: ", ")),
                                                      pattern: _strdup(d.extensions.joined(separator: ";"))))
    }
    deinit {
        free(UnsafeMutablePointer(mutating: filter.pointee.name))
        free(UnsafeMutablePointer(mutating: filter.pointee.pattern))
        filter.deallocate()
    }
}

/// SDL calls this on a thread of its own; a closure in the method below would belong to the main actor and trap there.
private func answered(data: UnsafeMutableRawPointer?, files: UnsafePointer<UnsafePointer<CChar>?>?, filter: Int32) {
    let open = Unmanaged<OpenDialog>.fromOpaque(data!).takeRetainedValue()
    var urls: [URL] = []
    var next = files
    while let file = next?.pointee {
        urls.append(URL(fileURLWithPath: String(cString: file)))
        next = next?.advanced(by: 1)
    }
    DispatchQueue.main.async { [urls] in MainActor.assumeIsolated { open.finish(urls.isEmpty ? nil : urls) } }
}

extension SDLBackend {
    /// Shows the dialog over `parent`; the app goes on meanwhile. `finish` gets the chosen files, nil when it was cancelled or failed.
    public func showFileDialog(_ d: SystemFileDialog, parent: PlatformWindowID?, finish: @escaping @MainActor ([URL]?) -> Void) {
        let open = OpenDialog(d, finish: finish)
        let p = sdl.CreateProperties()
        defer { sdl.DestroyProperties(p) }
        if let w = windows.first(where: { $0.id == parent }) as? SDLWindow {
            _ = sdl.SetPointerProperty(p, SDL_PROP_FILE_DIALOG_WINDOW_POINTER, UnsafeMutableRawPointer(w.handle))
        }
        var path = d.location.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? ""
        if d.kind != .save, !path.isEmpty, !path.hasSuffix("\\") { path += "\\" } // else SDL takes its last part for a file
        _ = sdl.SetStringProperty(p, SDL_PROP_FILE_DIALOG_LOCATION_STRING, path)
        _ = sdl.SetStringProperty(p, SDL_PROP_FILE_DIALOG_TITLE_STRING, d.title)
        if let a = d.acceptLabel { _ = sdl.SetStringProperty(p, SDL_PROP_FILE_DIALOG_ACCEPT_STRING, a) }
        _ = sdl.SetBooleanProperty(p, SDL_PROP_FILE_DIALOG_MANY_BOOLEAN, d.allowsMultiple)
        if !d.extensions.isEmpty {
            _ = sdl.SetPointerProperty(p, SDL_PROP_FILE_DIALOG_FILTERS_POINTER, open.filter)
            _ = sdl.SetNumberProperty(p, SDL_PROP_FILE_DIALOG_NFILTERS_NUMBER, 1)
        }
        let type = switch d.kind {
        case .openFile: SDL_FILEDIALOG_OPENFILE
        case .openFolder: SDL_FILEDIALOG_OPENFOLDER
        case .save: SDL_FILEDIALOG_SAVEFILE
        }
        sdl.ShowFileDialogWithProperties(type, answered, Unmanaged.passRetained(open).toOpaque(), p)
    }
}
#endif
