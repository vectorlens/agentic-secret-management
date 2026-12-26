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

/// Whom the site made the secret for: "octocat" in "otpauth://totp/GitHub:octocat?...". Nil when it does not say.
func account(inSetupAddress address: String) -> String? {
    guard let label = URLComponents(string: address)?.path.dropFirst(), let colon = label.firstIndex(of: ":") else { return nil }
    let account = line(String(label[label.index(after: colon)...]), limit: 200)
    return account.isEmpty ? nil : account
}
