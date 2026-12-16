import Foundation

/// Turns what people actually paste — a link copied from GitHub's file page, a
/// chat message that wrapped it in brackets, a link through a GitHub proxy, a
/// link with a Chinese file name, or one without `https://` — into a URL the
/// app can download from.
///
/// Live sources are often published on GitHub, whose normal page URL serves
/// HTML; the raw form serves the script, so that rewrite happens here instead
/// of failing later with "not a script". Links that already point at a proxy
/// are unwrapped back to the canonical raw URL so updates stay stable, and
/// `mirrors(for:)` lists fallbacks (jsDelivr, proxies) for when GitHub itself
/// is slow or unreachable.
enum CustomSourceLink {
    /// Hosts that mirror GitHub raw files by prepending their own origin.
    private static let proxyHosts: Set<String> = [
        "ghproxy.net", "gh-proxy.org", "gh.llkk.cc", "github.moeyy.xyz",
        "ghproxy.cn", "gh.api.99988866.333.xyz", "gh.api.99988866.xyz", "ghp.ci",
        "ghfast.top", "gh-proxy.com",
    ]
    /// Public mirrors tried after the canonical address fails.
    private static let mirrorPrefixes: [String] = [
        "https://ghproxy.cn/", "https://ghproxy.net/", "https://gh-proxy.org/",
    ]

    static func url(_ address: String) -> URL? {
        guard var text = clean(address), !text.isEmpty else { return nil }
        text = addingScheme(text)
        text = unwrapProxy(text)
        text = rawGitHub(text)
        guard hasHost(text) else { return nil }
        if let direct = URL(string: text), direct.host != nil { return direct }
        // Non-ASCII file names and stray characters are legal in a link but not
        // in URL(string:), so encode what is left.
        var allowed = CharacterSet.urlQueryAllowed
        allowed.insert(charactersIn: "/:?&=#%+,;@[]!$'()*~-._")
        guard let escaped = text.addingPercentEncoding(withAllowedCharacters: allowed),
              let url = URL(string: escaped), url.host != nil else { return nil }
        return url
    }

    /// Alternative addresses that serve the same file when the canonical host
    /// cannot be reached (raw.githubusercontent.com is blocked in some places).
    static func mirrors(for url: URL) -> [URL] {
        guard let host = url.host?.lowercased() else { return [] }
        var mirrors: [URL] = []
        guard host == "raw.githubusercontent.com" || host == "github.com" else { return [] }
        func addProxy(_ prefix: String) {
            if let mirror = URL(string: prefix + url.absoluteString), !mirrors.contains(mirror), mirror != url {
                mirrors.append(mirror)
            }
        }
        // First proxy, then jsDelivr (very reachable, though branch files are
        // cached for a while), then the remaining proxies.
        if let first = mirrorPrefixes.first { addProxy(first) }
        if host == "raw.githubusercontent.com" {
            let parts = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            if parts.count >= 4 {
                let owner = parts[0]
                let repo = parts[1]
                let branch = parts[2]
                let path = parts[3...].joined(separator: "/")
                let encodedPath = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
                if let jsdelivr = URL(string: "https://cdn.jsdelivr.net/gh/\(owner)/\(repo)@\(branch)/\(encodedPath)"),
                   jsdelivr != url {
                    mirrors.append(jsdelivr)
                }
            }
        }
        for prefix in mirrorPrefixes.dropFirst() { addProxy(prefix) }
        return mirrors
    }

    /// Trims wrappers the clipboard adds: whitespace, quotes, markdown links and
    /// trailing Chinese punctuation. Newlines inside a pasted block of several
    /// links are cut at the first one.
    private static func clean(_ address: String) -> String? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
        if let start = text.firstIndex(where: { !"\"'`“”‘’<《「".contains($0) }) {
            text = String(text[start...])
        }
        if let range = text.range(of: "]("), let end = text[range.upperBound...].firstIndex(of: ")") {
            text = String(text[range.upperBound..<end])
        }
        if let newline = text.firstIndex(where: { $0.isNewline }) {
            text = String(text[text.startIndex..<newline])
        }
        text = text.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\t", with: "")
        while let last = text.last, "\"'`”’>」》。，,；;）)]】".contains(last) {
            text.removeLast()
        }
        return text
    }

    private static func addingScheme(_ text: String) -> String {
        if text.hasPrefix("//") { return "https:" + text }
        let lower = text.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return text }
        // A bare host such as raw.githubusercontent.com/… only needs the scheme.
        guard let first = text.first, first.isLetter || first.isNumber else { return text }
        let head = text.split(separator: "/", maxSplits: 1).first.map(String.init) ?? text
        guard head.contains("."), !head.contains(":") else { return text }
        return "https://" + text
    }

    private static func hasHost(_ text: String) -> Bool {
        guard let url = URL(string: text), let host = url.host, !host.isEmpty else { return false }
        return true
    }

    /// `https://ghproxy.net/https://raw.githubusercontent.com/...` → the raw URL
    /// underneath, so the stored link is the canonical one.
    private static func unwrapProxy(_ text: String) -> String {
        guard let components = URLComponents(string: text), let host = components.host?.lowercased(),
              proxyHosts.contains(host) else { return text }
        var inner = components.path
        while inner.hasPrefix("/") { inner.removeFirst() }
        if let range = inner.range(of: "https://") ?? inner.range(of: "http://") {
            inner = String(inner[range.lowerBound...])
        } else if inner.hasPrefix("raw.githubusercontent.com") || inner.hasPrefix("github.com") {
            inner = "https://" + inner
        } else {
            return text
        }
        if let decoded = inner.removingPercentEncoding { inner = decoded }
        return inner.contains(".") ? inner : text
    }

    /// github.com/<owner>/<repo>/blob/<ref>/<path> → raw.githubusercontent.com/…
    /// gist.github.com/<owner>/<id> → its /raw form.
    private static func rawGitHub(_ text: String) -> String {
        guard var components = URLComponents(string: text), let host = components.host?.lowercased() else { return text }
        let parts = components.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if host == "github.com", parts.count >= 5, parts[2] == "blob" {
            components.host = "raw.githubusercontent.com"
            components.path = "/" + ([parts[0], parts[1]] + parts[3...]).joined(separator: "/")
            components.query = nil
            return components.string ?? text
        }
        if host == "github.com", parts.count >= 5, parts[2] == "raw" {
            components.host = "raw.githubusercontent.com"
            components.path = "/" + ([parts[0], parts[1]] + parts[3...]).joined(separator: "/")
            components.query = nil
            return components.string ?? text
        }
        if host == "gist.github.com", parts.count >= 2, !parts.contains("raw") {
            components.path = "/" + parts.joined(separator: "/") + "/raw"
            components.query = nil
            return components.string ?? text
        }
        return text
    }
}
