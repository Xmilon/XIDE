// XIDE: this module's atomic writes on Windows, in place of Foundation's (why: WindowsFile).
// Disfavored: the module's own code still takes it, its tests, which see both, take Foundation's.
#if os(Windows)
import Foundation
import YcodeSubprocess

extension Data {
    @_disfavoredOverload func write(to url: URL, options: WritingOptions = []) throws { try WindowsFile.write(self, to: url, options) }
}
#endif
