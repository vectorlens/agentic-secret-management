import Foundation

/// One `otpauth` address per distinct secret among what a page shows, in the form 1Password makes codes from.
func setupAddresses(_ candidates: [String], host: String) -> [String] {
    var seen = Set<String>()
    return candidates.compactMap { candidate in
        guard let secret = setupSecret(candidate), seen.insert(secret).inserted else { return nil }
        return candidate.hasPrefix("otpauth:") ? candidate : "otpauth://totp/\(host)?secret=\(secret)"
    }
}

private func setupSecret(_ candidate: String) -> String? {
    var secret = candidate
    if let parts = URLComponents(string: candidate), let scheme = parts.scheme {
        guard scheme == "otpauth", parts.host == "totp" else { return nil }
        secret = parts.queryItems?.first { $0.name == "secret" }?.value ?? ""
    }
    secret = secret.filter { !$0.isWhitespace && $0 != "=" && $0 != "-" }.uppercased()
    return secret.wholeMatch(of: /[A-Z2-7]{16,128}/) == nil ? nil : secret
}

/// Whom the site made the secret for: "octocat" in "otpauth://totp/GitHub:octocat?..." and in "otpauth://totp/octocat?...". Nil when it does not say, or names only itself.
func account(inSetupAddress address: String, host: String) -> String? {
    guard let parts = URLComponents(string: address) else { return nil }
    let label = parts.path.dropFirst()
    // Without a colon the label is the account, or only the site's name.
    let account = line(label.firstIndex(of: ":").map { String(label[label.index(after: $0)...]) } ?? String(label), limit: 200)
    let issuer = parts.queryItems?.first { $0.name == "issuer" }?.value ?? ""
    return ["", issuer.lowercased(), host.lowercased()].contains(account.lowercased()) ? nil : account
}
