// Signs a release, so that Whir will install it by itself.
//
//   swift Scripts/sign-update.swift new-key            once; prints the public half
//   swift Scripts/sign-update.swift <version> <zip>    prints whir.json
//
// The private half stays in ~/.config/whir/update-key, readable only by you.
// Keep a copy somewhere safe, and never in the repository: whoever has it can
// put software on the Mac of everyone who uses Whir.
import CryptoKit
import Foundation

let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/whir/update-key")
let words = Array(CommandLine.arguments.dropFirst())

func stop(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

if words == ["new-key"] {
    guard !FileManager.default.fileExists(atPath: file.path) else { stop("there is a key already, at \(file.path)") }
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let key = Curve25519.Signing.PrivateKey()
    guard FileManager.default.createFile(atPath: file.path, contents: Data(key.rawRepresentation.base64EncodedString().utf8), attributes: [.posixPermissions: 0o600])
    else { stop("couldn't write \(file.path)") }
    print(key.publicKey.rawRepresentation.base64EncodedString())
} else if words.count == 2 {
    guard let text = try? String(contentsOf: file, encoding: .utf8), let data = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data) else { stop("no key at \(file.path); make one with new-key") }
    guard let zip = try? Data(contentsOf: URL(fileURLWithPath: words[1])) else { stop("couldn't read \(words[1])") }
    let sha256 = SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined()
    let signature = try key.signature(for: Data("whir-update\n\(words[0])\n\(sha256)".utf8)).base64EncodedString()
    print("{ \"version\": \"\(words[0])\", \"sha256\": \"\(sha256)\", \"signature\": \"\(signature)\" }")
} else {
    stop("usage: swift Scripts/sign-update.swift new-key | <version> <zip>")
}
