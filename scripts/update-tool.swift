// Signs updates. Run with: swift scripts/update-tool.swift <command>
//   keygen <private-key-file>        makes an Ed25519 signing key (the file is yours alone: keep it in the release signing folder,
//                                    outside the project) and prints the public key that release builds embed
//   public <private-key-file>        prints the public key of a key file
//   sign <private-key-file> <file>   prints the signature of a file's bytes; sign the update list (feed.json) and publish it as feed.json.sig
//   verify <private-key-file> <file> <sig-file>
//                                    exits 0 when the signature file matches the file under that key's public half.
//                                    A second sign is not a check: the signature need not be the same bytes twice.
// The key file holds the 32-byte seed in base64, mode 600. Public keys and signatures are base64 of the raw bytes.
import CryptoKit
import Foundation

let a = CommandLine.arguments
let usage = "usage: update-tool.swift keygen <key-file> | public <key-file> | sign <key-file> <file> | verify <key-file> <file> <sig-file>"
func fail(_ m: String) -> Never { FileHandle.standardError.write(Data((m + "\n").utf8)); exit(1) }
func loadKey(_ path: String) -> Curve25519.Signing.PrivateKey {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8), let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)), let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { fail("cannot read the key file") }
    return key
}
guard a.count >= 3 else { fail(usage) }
switch a[1] {
case "keygen" where a.count == 3:
    guard !FileManager.default.fileExists(atPath: a[2]) else { fail("\(a[2]) already exists; it is not overwritten") }
    let key = Curve25519.Signing.PrivateKey()
    guard FileManager.default.createFile(atPath: a[2], contents: Data(key.rawRepresentation.base64EncodedString().utf8), attributes: [.posixPermissions: 0o600]) else { fail("cannot write \(a[2])") }
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "public" where a.count == 3:
    print(loadKey(a[2]).publicKey.rawRepresentation.base64EncodedString())
case "sign" where a.count == 4:
    guard let file = try? Data(contentsOf: URL(fileURLWithPath: a[3]), options: .alwaysMapped), let sig = try? loadKey(a[2]).signature(for: file) else { fail("cannot sign \(a[3])") }
    print(sig.base64EncodedString())
case "verify" where a.count == 5:
    guard let file = try? Data(contentsOf: URL(fileURLWithPath: a[3]), options: .alwaysMapped), let sigText = try? String(contentsOfFile: a[4], encoding: .utf8), let sig = Data(base64Encoded: sigText.trimmingCharacters(in: .whitespacesAndNewlines)) else { fail("cannot read the file or the signature") }
    guard loadKey(a[2]).publicKey.isValidSignature(sig, for: file) else { fail("signature does not verify") }
default: fail(usage)
}
