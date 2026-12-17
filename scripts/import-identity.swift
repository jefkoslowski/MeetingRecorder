// Imports the certificate and private key of a .p12 into one keychain file, for scripts/make-dmg.sh --notarize.
//   MEETING_RECORDER_P12_PASSWORD=<the .p12's password> swift scripts/import-identity.swift <keychain> <p12>
// `security import` takes a .p12's password only as a command-line argument, where other programs can read it,
// so this reads it from the environment instead. The keychain must exist and be unlocked.
import Foundation
import Security

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let args = CommandLine.arguments
guard args.count == 3 else {
    FileHandle.standardError.write(Data("usage: MEETING_RECORDER_P12_PASSWORD=… swift scripts/import-identity.swift <keychain> <p12>\n".utf8))
    exit(2)
}
guard let password = ProcessInfo.processInfo.environment["MEETING_RECORDER_P12_PASSWORD"] else { fail("set MEETING_RECORDER_P12_PASSWORD") }
guard let data = FileManager.default.contents(atPath: args[2]) else { fail("cannot read \(args[2])") }

var keychain: SecKeychain?
guard SecKeychainOpen(args[1], &keychain) == errSecSuccess, let keychain else { fail("cannot open the keychain \(args[1])") }

// codesign uses the private key without asking only when it is on the key's access list. The release script also sets
// the key's partition list, which macOS checks as well.
var codesign: SecTrustedApplication?
guard SecTrustedApplicationCreateFromPath("/usr/bin/codesign", &codesign) == errSecSuccess, let codesign else {
    fail("cannot name /usr/bin/codesign on the key's access list")
}
var access: SecAccess?
guard SecAccessCreate("Meeting Recorder release signing" as CFString, [codesign] as CFArray, &access) == errSecSuccess, let access else {
    fail("cannot create the key's access list")
}

// The parameters hold unretained references, so the passphrase must be one object that outlives the import; a string
// bridged inline is released before SecItemImport reads it.
let passphrase = password as CFString
var params = SecItemImportExportKeyParameters()
params.version = UInt32(SEC_KEY_IMPORT_EXPORT_PARAMS_VERSION)
params.passphrase = Unmanaged.passUnretained(passphrase)
params.accessRef = Unmanaged.passUnretained(access)
var format = SecExternalFormat.formatPKCS12
var type = SecExternalItemType.itemTypeAggregate
var items: CFArray?
let status = withExtendedLifetime((passphrase, access)) {
    SecItemImport(data as CFData, "p12" as CFString, &format, &type, [], &params, keychain, &items)
}
guard status == errSecSuccess else {
    // -25264 (errSecPkcs12VerifyFailure) is a wrong password; the rest are named by SecCopyErrorMessageString.
    let words = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
    fail("could not import the .p12: \(words) (\(status))")
}
let identities = (items as? [Any] ?? []).filter { CFGetTypeID($0 as CFTypeRef) == SecIdentityGetTypeID() }
guard identities.count == 1 else { fail("the .p12 holds \(identities.count) certificates with a private key; it must hold exactly one") }
print("imported one identity")
