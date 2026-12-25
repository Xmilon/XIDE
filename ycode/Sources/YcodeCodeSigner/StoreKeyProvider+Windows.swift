#if os(Windows)
import Crypto
import Foundation
import WinSDK

extension StoreKeyProvider {
    /// A key file that only this Windows user can open: Windows seals it with the user's sign-in (DPAPI).
    public static func windowsUser(_ url: URL) -> StoreKeyProvider {
        StoreKeyProvider(name: "a file that only your Windows account can open", load: {
            guard let sealed = FileManager.default.contents(atPath: url.path) else { return nil }
            guard let key = crypt(sealed, { CryptUnprotectData($0, nil, nil, nil, nil, DWORD(CRYPTPROTECT_UI_FORBIDDEN), $1) }), key.count == 32 else {
                throw YcodeIdentityStore.StoreError.damaged(url.lastPathComponent)
            }
            return SymmetricKey(data: key)
        }, save: { key in
            guard let sealed = crypt(key.withUnsafeBytes { Data($0) }, { CryptProtectData($0, nil, nil, nil, nil, DWORD(CRYPTPROTECT_UI_FORBIDDEN), $1) }) else {
                throw YcodeIdentityStore.StoreError.noStoreKey("Windows could not seal it (error \(GetLastError()))")
            }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try sealed.write(to: url, options: .atomic)
        })
    }

    private static func crypt(_ input: Data, _ call: (UnsafeMutablePointer<DATA_BLOB>, UnsafeMutablePointer<DATA_BLOB>) -> Bool) -> Data? {
        var bytes = [UInt8](input), out = DATA_BLOB()
        let done = bytes.withUnsafeMutableBufferPointer { b -> Bool in
            var blob = DATA_BLOB(cbData: DWORD(b.count), pbData: b.baseAddress)
            return call(&blob, &out)
        }
        guard done, let p = out.pbData else { return nil }
        defer { LocalFree(p) }
        return Data(bytes: p, count: Int(out.cbData))
    }
}
#endif
