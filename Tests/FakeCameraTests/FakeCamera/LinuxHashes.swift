#if !canImport(CryptoKit)
import Foundation
@testable import CamKit

// On a Mac the fake camera checks logins with Apple's own hashes, so that a mistake in CamKit's cannot hide itself.
// Linux has no CryptoKit: there the fake camera borrows CamKit's hashes, under the same names, so that the tests
// can run on the system the server ships on. The independent check is the Mac run.
enum Insecure {
    enum MD5 { static func hash(data: Data) -> [UInt8] { md5([UInt8](data)) } }
    enum SHA1 { static func hash(data: Data) -> [UInt8] { sha1([UInt8](data)) } }
}
enum SHA256 { static func hash(data: Data) -> [UInt8] { sha256([UInt8](data)) } }
#endif
