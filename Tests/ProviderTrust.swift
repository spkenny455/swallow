import Foundation
@main struct ProviderTrust {
 static func main() {
    let own = URL(fileURLWithPath:CommandLine.arguments[0])
    precondition(!TrustedProviders.valid(own,id:"codex"))
    precondition(!TrustedProviders.valid(own,id:"unknown"))
    for path in CommandLine.arguments.dropFirst() {
        let file = URL(fileURLWithPath:path)
        let id = Bundle(url:file)?.bundleIdentifier ?? "codex"
        precondition(TrustedProviders.valid(file,id:id), "Provider verification failed for \(id)")
        precondition(!TrustedProviders.valid(file,id:id == "codex" ? "com.openai.codex" : "codex"))
        print("Verified",id)
    }
 }
}
