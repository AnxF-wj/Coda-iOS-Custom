import Foundation

/// One entry in the recommended-source list: a friendly name and the publish
/// address a downloader can re-fetch later to pick up new versions.
struct SourceCatalogEntry: Codable, Identifiable, Hashable, Sendable {
    var id: String { url }
    let name: String
    let url: String
    var note: String?

    private enum CodingKeys: String, CodingKey {
        case name, url, link, note, description
    }

    init(name: String, url: String, note: String? = nil) {
        self.name = name
        self.url = url
        self.note = note
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        url = try container.decodeIfPresent(String.self, forKey: .url)
            ?? container.decodeIfPresent(String.self, forKey: .link) ?? ""
        note = try container.decodeIfPresent(String.self, forKey: .note)
            ?? container.decodeIfPresent(String.self, forKey: .description)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(url, forKey: .url)
        try container.encodeIfPresent(note, forKey: .note)
    }
}

/// The community list shown in the batch-import sheet. The remote manifest
/// lives in this app's repository so it can be corrected without shipping a
/// new build; the bundled copy keeps the sheet useful offline and on first
/// launch. All entries are publish links, so each imported source can be
/// refreshed later from the same address.
enum SourceCatalog {
    private struct Manifest: Codable {
        let version: Int?
        let updated: String?
        let sources: [SourceCatalogEntry]
    }

    /// jsDelivr first (often reachable where GitHub is not), then raw GitHub.
    private static let manifestURLs: [URL] = [
        URL(string: "https://cdn.jsdelivr.net/gh/AnxF-wj/Coda-iOS-Custom@main/sources.json"),
        URL(string: "https://raw.githubusercontent.com/AnxF-wj/Coda-iOS-Custom/main/sources.json"),
    ].compactMap { $0 }

    static let bundled: [SourceCatalogEntry] = [
        SourceCatalogEntry(name: "长青", url: raw("changqing"), note: "长青 SVIP 音源 · 聚合"),
        SourceCatalogEntry(name: "非常刀", url: raw("feichangdao"), note: "聚合音源"),
        SourceCatalogEntry(name: "野花", url: raw("flower"), note: "轻量多平台"),
        SourceCatalogEntry(name: "野草", url: raw("grass"), note: "轻量多平台"),
        SourceCatalogEntry(name: "幻音", url: raw("huanyin"), note: "多平台聚合"),
        SourceCatalogEntry(name: "Huibq", url: raw("huibq"), note: "网易/QQ/酷狗/酷我"),
        SourceCatalogEntry(name: "HYW 公益版", url: raw("hyw"), note: "多平台，带更新检测"),
        SourceCatalogEntry(name: "杰翔聚合", url: raw("jiexiang"), note: "多平台，含无损/母带"),
        SourceCatalogEntry(name: "聚合 API", url: raw("juhe"), note: "Cloudflare 聚合接口"),
        SourceCatalogEntry(name: "全豆要", url: raw("qdy"), note: "多链路自动回退"),
        SourceCatalogEntry(name: "轻量音源", url: raw("qingliang"), note: "四平台多源并发"),
        SourceCatalogEntry(name: "fish_music", url: raw("fish"), note: "多平台聚合"),
        SourceCatalogEntry(name: "溯音", url: raw("suyin"), note: "多平台聚合"),
        SourceCatalogEntry(name: "星海", url: raw("xinghai"), note: "星海音乐源 · 多平台"),
        SourceCatalogEntry(name: "星澜聚合", url: raw("xinglan"), note: "星澜聚合音源（StellarWave）"),
        SourceCatalogEntry(name: "玉宁熙 Pro", url: raw("yuningxi"), note: "lx-玉宁熙-Pro · 多平台"),
        SourceCatalogEntry(name: "HelloWorld", url: raw("helloworld"), note: "多平台聚合"),
    ]

    private static func raw(_ folder: String) -> String {
        "https://raw.githubusercontent.com/pdone/lx-music-source/main/\(folder)/latest.js"
    }

    /// The bundled list, refreshed from the manifest when reachable.
    static func load() async -> (entries: [SourceCatalogEntry], isRemote: Bool, updated: String?) {
        for address in manifestURLs {
            var request = URLRequest(url: address, timeoutInterval: 10)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else { continue }
            let entries = manifest.sources.filter { entry in
                guard let url = CustomSourceLink.url(entry.url), let scheme = url.scheme?.lowercased() else { return false }
                return ["http", "https"].contains(scheme) && url.host != nil
            }
            if !entries.isEmpty { return (entries, true, manifest.updated) }
        }
        return (bundled, false, nil)
    }
}
