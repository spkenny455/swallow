import AppKit
import Security

// Verify the signed identity, not just the bundle ID returned by Launch Services.
// The full CLI check runs on the worker immediately before launching it.
enum TrustedProviders {
    private static let teams = [
        "com.openai.codex": "2DC432GLL2",
        "com.anthropic.claudefordesktop": "Q6L2SF6YDW",
        "com.anysphere.sand": "DCNK4UB866",
        "com.todesktop.230313mzl4w4u92": "VDXQ22DGB9"
    ]
    private static func requirement(_ id:String) -> SecRequirement? {
        guard let team = teams[id == "codex" ? "com.openai.codex" : id] else { return nil }
        var result:SecRequirement?
        let rule = "anchor apple generic and identifier \"\(id)\" and certificate leaf[subject.OU] = \"\(team)\""
        guard SecRequirementCreateWithString(rule as CFString, [], &result) == errSecSuccess else { return nil }
        return result
    }
    static func valid(_ file:URL, id:String) -> Bool {
        guard let rule = requirement(id) else { return false }
        var code:SecStaticCode?
        guard SecStaticCodeCreateWithPath(file as CFURL, [], &code) == errSecSuccess, let code else { return false }
        // Check executable identity without synchronously hashing the entire app's resources.
        let flags = id == "codex" ? SecCSFlags() : SecCSFlags(rawValue:kSecCSDoNotValidateResources)
        return SecStaticCodeCheckValidity(code, flags, rule) == errSecSuccess
    }
    static func app(_ id:String) -> URL? {
        guard teams[id] != nil, let file = NSWorkspace.shared.urlForApplication(withBundleIdentifier:id)?.resolvingSymlinksInPath(),
              valid(file,id:id) else { return nil }
        return file
    }
    static func running(_ app:NSRunningApplication, id:String) -> Bool {
        var code:SecCode?
        let attrs = [kSecGuestAttributePid as String:app.processIdentifier] as CFDictionary
        guard app.bundleIdentifier == id, let rule = requirement(id),
              SecCodeCopyGuestWithAttributes(nil,attrs,[],&code) == errSecSuccess, let code else { return false }
        return SecCodeCheckValidity(code,[],rule) == errSecSuccess
    }
}
