import Crypto
import _CryptoExtras
import Foundation
import YcodeSigning

/// Reads a PKCS #12 file (RFC 7292): the certificates and the private key,
/// paired by their local key identifier. The integrity MAC is checked.
/// Supported protection: PBES2 with PBKDF2 and AES-CBC or 3DES (OpenSSL 3,
/// macOS 15 and later), and the PKCS #12 PBE schemes with SHA-1 and 3DES or
/// RC2 (Keychain exports, LibreSSL). Ycode reads a file the user chose;
/// it never copies it, keeps the password, or writes key material.
public struct PKCS12Contents: Sendable {
    /// Every certificate (DER), the key's own first when it is known.
    public var certificates: [[UInt8]]
    /// The private key as PKCS #8 `PrivateKeyInfo` (DER).
    public var privateKey: [UInt8]?
    /// The friendly name of the key or its certificate, when present.
    public var friendlyName: String?
}

public enum PKCS12Error: Error, Equatable, CustomStringConvertible {
    case malformed(String)
    case unsupported(String)
    case wrongPassword
    case noKey

    public var description: String {
        switch self {
        case .malformed(let what): "The file is not a valid PKCS #12 file (\(what))."
        case .unsupported(let what): "The PKCS #12 file uses \(what), which XIDE cannot read."
        case .wrongPassword: "The password is wrong, or the file is damaged."
        case .noKey: "The file has no private key."
        }
    }
}

public enum PKCS12 {
    static let keyBag = "1.2.840.113549.1.12.10.1.1"
    static let shroudedKeyBag = "1.2.840.113549.1.12.10.1.2"
    static let certBag = "1.2.840.113549.1.12.10.1.3"
    static let pbes2 = "1.2.840.113549.1.5.13"
    static let pbkdf2 = "1.2.840.113549.1.5.12"
    static let hmacSHA1 = "1.2.840.113549.2.7"
    static let hmacSHA256 = "1.2.840.113549.2.9"
    static let aes128CBC = "2.16.840.1.101.3.4.1.2"
    static let aes192CBC = "2.16.840.1.101.3.4.1.22"
    static let aes256CBC = "2.16.840.1.101.3.4.1.42"
    static let desEDE3CBC = "1.2.840.113549.3.7"
    static let pbeSHA1RC2_128 = "1.2.840.113549.1.12.1.5"
    static let pbeSHA1RC2_40 = "1.2.840.113549.1.12.1.6"
    static let pbeSHA1TripleDES = "1.2.840.113549.1.12.1.3"
    static let pbeSHA1TwoKeyDES = "1.2.840.113549.1.12.1.4"

    /// Opens a PKCS #12 file with its password.
    public static func open(_ data: Data, password: String) throws -> PKCS12Contents {
        let pfx: ASN1Node
        do { pfx = try ASN1Node([UInt8](data)) } catch { throw PKCS12Error.malformed("\(error)") }
        guard pfx.tag == 0x30, pfx.children.count >= 2, pfx.children[0].intValue == 3 else { throw PKCS12Error.malformed("PFX header") }
        let authSafe = pfx.children[1]
        guard try authSafe.child(0, "content type").oid == OID.data else { throw PKCS12Error.unsupported("public-key integrity mode") }
        let authBytes = try authSafe.child(1, "auth safe").child(0, "auth safe octets").octets
        // Which password encoding works: OpenSSL treats an empty password
        // as either an empty BMPString or none at all, and LibreSSL (macOS's
        // /usr/bin/openssl) widens each UTF-8 byte of a non-ASCII password
        // instead of converting it to UTF-16. A non-ASCII password may also
        // have been composed (NFC) or decomposed (NFD) when the file was
        // made, so both are tried.
        var candidates: [Password] = password.isEmpty ? [Password(""), Password(nil)] : [Password(password)]
        if !password.isEmpty, !password.allSatisfy(\.isASCII) {
            for form in [password.precomposedStringWithCanonicalMapping, password.decomposedStringWithCanonicalMapping] {
                candidates += [Password(form), Password(form, bytewise: true)]
            }
        }
        var chosen: Password?
        if pfx.children.count >= 3 {
            for p in candidates where try verifyMAC(pfx.children[2], content: authBytes, password: p) { chosen = p; break }
            guard chosen != nil else { throw PKCS12Error.wrongPassword }
        } else {
            chosen = candidates[0]
        }
        let pass = chosen!
        var certs: [(der: [UInt8], keyID: [UInt8]?, name: String?)] = []
        var key: (der: [UInt8], keyID: [UInt8]?, name: String?)?
        let safes = try ASN1Node(authBytes)
        for info in safes.children {
            let type = try info.child(0, "content type").oid
            let contents: [UInt8]
            if type == OID.data {
                contents = try info.child(1, "data").child(0, "octets").octets
            } else if type == OID.encryptedData {
                let encrypted = try info.child(1, "encrypted data").child(0, "EncryptedData")
                let eci = try encrypted.child(1, "encrypted content info")
                let algorithm = try eci.child(1, "content encryption algorithm")
                let body = try eci.child(2, "encrypted content")
                contents = try decrypt(body.octets, algorithm: algorithm, password: pass)
            } else {
                throw PKCS12Error.unsupported("content type \(type ?? "?")")
            }
            let bags: ASN1Node
            do { bags = try ASN1Node(contents) } catch { throw PKCS12Error.wrongPassword }
            for bag in bags.children {
                let id = try bag.child(0, "bag id").oid
                let value = try bag.child(1, "bag value").child(0, "bag value")
                let (keyID, name) = attributes(bag.children.count > 2 ? bag.children[2] : nil)
                switch id {
                case certBag:
                    guard try value.child(0, "cert type").oid == OID.x509Certificate else { continue }
                    certs.append((try value.child(1, "cert").child(0, "cert octets").octets, keyID, name))
                case keyBag:
                    key = (value.encoded, keyID, name)
                case shroudedKeyBag:
                    let algorithm = try value.child(0, "key encryption algorithm")
                    let der = try decrypt(try value.child(1, "encrypted key").octets, algorithm: algorithm, password: pass)
                    key = (der, keyID, name)
                default:
                    continue
                }
            }
        }
        // The key's certificate first.
        if let keyID = key?.keyID, let i = certs.firstIndex(where: { $0.keyID == keyID }), i > 0 {
            certs.insert(certs.remove(at: i), at: 0)
        }
        return PKCS12Contents(certificates: certs.map(\.der), privateKey: key?.der, friendlyName: key?.name ?? certs.first?.name)
    }

    static func attributes(_ set: ASN1Node?) -> (keyID: [UInt8]?, name: String?) {
        var keyID: [UInt8]?
        var name: String?
        for attribute in set?.children ?? [] {
            guard attribute.children.count == 2, let value = attribute.children[1].children.first else { continue }
            switch attribute.children[0].oid {
            case OID.localKeyID: keyID = value.octets
            case OID.friendlyName:
                // BMPString: UTF-16 big-endian.
                let b = value.octets
                let units = stride(from: 0, to: b.count - 1, by: 2).map { UInt16(b[$0]) << 8 | UInt16(b[$0 + 1]) }
                name = String(decoding: units, as: UTF16.self)
            default: break
            }
        }
        return (keyID, name)
    }

    /// A password in the forms the key derivations take: `bmp` for the
    /// PKCS #12 KDF (a BMPString with a final NUL; empty for no password),
    /// `utf8` for PBKDF2.
    struct Password {
        var bmp: [UInt8]
        var utf8: [UInt8]

        init(_ text: String?, bytewise: Bool = false) {
            utf8 = Array((text ?? "").utf8)
            guard let text else {
                bmp = []
                return
            }
            bmp = bytewise ? Array(text.utf8).flatMap { [0, $0] } + [0, 0]
                : text.utf16.flatMap { [UInt8($0 >> 8), UInt8(truncatingIfNeeded: $0)] } + [0, 0]
        }
    }

    /// The PKCS #12 key derivation function (RFC 7292 appendix B.2).
    static func kdf(password: [UInt8], salt: [UInt8], id: UInt8, iterations: Int, length: Int, sha256: Bool) -> [UInt8] {
        let u = sha256 ? 32 : 20, v = 64
        func hash(_ b: [UInt8]) -> [UInt8] { sha256 ? Array(SHA256.hash(data: b)) : Array(Insecure.SHA1.hash(data: b)) }
        let d = [UInt8](repeating: id, count: v)
        func stretch(_ b: [UInt8]) -> [UInt8] {
            guard !b.isEmpty else { return [] }
            let n = v * ((b.count + v - 1) / v)
            return (0..<n).map { b[$0 % b.count] }
        }
        var i = stretch(salt) + stretch(password)
        var out: [UInt8] = []
        while out.count < length {
            var a = hash(d + i)
            for _ in 1..<max(iterations, 1) { a = hash(a) }
            out += a
            let bBlock = (0..<v).map { a[$0 % u] }
            for j in stride(from: 0, to: i.count, by: v) {
                var carry = 1
                for k in stride(from: v - 1, through: 0, by: -1) {
                    let sum = Int(i[j + k]) + Int(bBlock[k]) + carry
                    i[j + k] = UInt8(sum & 0xFF)
                    carry = sum >> 8
                }
            }
        }
        return Array(out.prefix(length))
    }

    static func verifyMAC(_ macData: ASN1Node, content: [UInt8], password: Password) throws -> Bool {
        let digestInfo = try macData.child(0, "MAC digest")
        let algorithm = try digestInfo.child(0, "MAC algorithm").child(0, "MAC algorithm id").oid
        let expected = try digestInfo.child(1, "MAC value").octets
        let salt = try macData.child(1, "MAC salt").octets
        let iterations = macData.children.count > 2 ? (macData.children[2].intValue ?? 1) : 1
        switch algorithm {
        case OID.sha1:
            let key = kdf(password: password.bmp, salt: salt, id: 3, iterations: iterations, length: 20, sha256: false)
            return Array(HMAC<Insecure.SHA1>.authenticationCode(for: content, using: SymmetricKey(data: key))) == expected
        case OID.sha256:
            let key = kdf(password: password.bmp, salt: salt, id: 3, iterations: iterations, length: 32, sha256: true)
            return Array(HMAC<SHA256>.authenticationCode(for: content, using: SymmetricKey(data: key))) == expected
        default:
            throw PKCS12Error.unsupported("MAC algorithm \(algorithm ?? "?")")
        }
    }

    static func decrypt(_ data: [UInt8], algorithm: ASN1Node, password: Password) throws -> [UInt8] {
        let oid = try algorithm.child(0, "algorithm").oid
        let params = try algorithm.child(1, "algorithm parameters")
        do {
            switch oid {
            case pbeSHA1TripleDES, pbeSHA1TwoKeyDES, pbeSHA1RC2_40, pbeSHA1RC2_128:
                let salt = try params.child(0, "salt").octets
                let iterations = try params.child(1, "iterations").intValue ?? 1
                let p = password.bmp
                switch oid {
                case pbeSHA1RC2_40, pbeSHA1RC2_128:
                    let keyLength = oid == pbeSHA1RC2_40 ? 5 : 16
                    let key = kdf(password: p, salt: salt, id: 1, iterations: iterations, length: keyLength, sha256: false)
                    let iv = kdf(password: p, salt: salt, id: 2, iterations: iterations, length: 8, sha256: false)
                    return try RC2.decrypt(data, key: key, effectiveBits: keyLength * 8, iv: iv)
                default:
                    let keyLength = oid == pbeSHA1TripleDES ? 24 : 16
                    let key = kdf(password: p, salt: salt, id: 1, iterations: iterations, length: keyLength, sha256: false)
                    let iv = kdf(password: p, salt: salt, id: 2, iterations: iterations, length: 8, sha256: false)
                    return try DES.tripleDecrypt(data, key: key, iv: iv)
                }
            case pbes2:
                let kdfAlgorithm = try params.child(0, "key derivation")
                guard try kdfAlgorithm.child(0, "kdf").oid == pbkdf2 else { throw PKCS12Error.unsupported("a key derivation other than PBKDF2") }
                let kdfParams = try kdfAlgorithm.child(1, "PBKDF2 parameters")
                let salt = try kdfParams.child(0, "salt").octets
                let iterations = try kdfParams.child(1, "iterations").intValue ?? 1
                var prf = hmacSHA1
                for c in kdfParams.children.dropFirst(2) where c.tag == 0x30 { prf = try c.child(0, "prf").oid ?? prf }
                let scheme = try params.child(1, "encryption scheme")
                let cipher = try scheme.child(0, "cipher").oid
                let iv = try scheme.child(1, "iv").octets
                let keyLength = [aes128CBC: 16, aes192CBC: 24, aes256CBC: 32, desEDE3CBC: 24][cipher ?? ""]
                guard let keyLength else { throw PKCS12Error.unsupported("cipher \(cipher ?? "?")") }
                let hash: KDF.Insecure.PBKDF2.HashFunction
                switch prf {
                case hmacSHA256: hash = .sha256
                case hmacSHA1: hash = .insecureSHA1
                default: throw PKCS12Error.unsupported("PBKDF2 with \(prf)")
                }
                // PBES2 passwords are the UTF-8 bytes.
                let key = try KDF.Insecure.PBKDF2.deriveKey(from: password.utf8, salt: salt, using: hash,
                                                            outputByteCount: keyLength, unsafeUncheckedRounds: iterations)
                let keyBytes = key.withUnsafeBytes { Array($0) }
                if cipher == desEDE3CBC { return try DES.tripleDecrypt(data, key: keyBytes, iv: iv) }
                return Array(try AES._CBC.decrypt(data, using: key, iv: AES._CBC.IV(ivBytes: iv)))
            default:
                throw PKCS12Error.unsupported("encryption \(oid ?? "?")")
            }
        } catch let e as PKCS12Error {
            throw e
        } catch is LegacyCipherError {
            throw PKCS12Error.wrongPassword
        } catch {
            throw PKCS12Error.wrongPassword
        }
    }
}
