import Foundation

/// The newest published release on GitHub.
public struct LatestRelease: Sendable, Equatable {
    /// `tag_name` without its leading `v`.
    public let version: String
    /// The release page, where the zip is downloaded by hand.
    public let url: URL

    public init(version: String, url: URL) {
        self.version = version
        self.url = url
    }
}

public enum UpdateCheckError: Error, Equatable {
    case badStatus(Int)
    case badResponse
}

/// Time between two automatic checks: one day.
public let updateCheckInterval: TimeInterval = 86_400

let latestReleaseURL = URL(string: "https://api.github.com/repos/tristanschwenk/disk-widget/releases/latest")!

/// Reads `tag_name` and `html_url` from the JSON of GitHub's "latest release" endpoint.
public func parseLatestRelease(_ data: Data) throws -> LatestRelease {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let tag = object["tag_name"] as? String, !tag.isEmpty,
          let page = object["html_url"] as? String, let url = URL(string: page), url.scheme != nil
    else { throw UpdateCheckError.badResponse }
    return LatestRelease(version: stripV(tag), url: url)
}

/// True when `remote` is a higher dotted numeric version than `local` (`1.10.0` > `1.9.0`, `1.3` == `1.3.0`).
/// A leading `v` is ignored. When either side is not numeric (for example `dev`), it is never newer.
public func isNewer(_ remote: String, than local: String) -> Bool {
    guard let r = numericParts(remote), let l = numericParts(local) else { return false }
    for i in 0..<max(r.count, l.count) {
        let a = i < r.count ? r[i] : 0
        let b = i < l.count ? l[i] : 0
        if a != b { return a > b }
    }
    return false
}

/// Fetches the latest release and returns it only when it is newer than `current`.
public func checkForUpdate(current: String, fetch: @Sendable () async throws -> (Data, Int)) async throws -> LatestRelease? {
    let (data, status) = try await fetch()
    guard status == 200 else { throw UpdateCheckError.badStatus(status) }
    let release = try parseLatestRelease(data)
    return isNewer(release.version, than: current) ? release : nil
}

/// Calls GitHub's "latest release" endpoint, without a token. Returns the body and HTTP status.
public func fetchLatestRelease(current: String) async throws -> (Data, Int) {
    var request = URLRequest(url: latestReleaseURL, timeoutInterval: 15)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue("Disk-Widget/\(current)", forHTTPHeaderField: "User-Agent")
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw UpdateCheckError.badResponse }
    return (data, http.statusCode)
}

/// Time to wait after a failed automatic check before trying again: one hour.
public let updateRetryInterval: TimeInterval = 3_600

/// True when automatic checks are on and a check should run now.
/// - The last successful check must be a day old (or missing, or in the future), except at launch,
///   where a check always runs so a known update shows again after a restart.
/// - A failed check waits one hour before the next try, so an offline Mac or a rate limit
///   does not cause a request on every refresh tick.
public func updateCheckDue(enabled: Bool, lastCheck: Date?, lastFailure: Date? = nil, now: Date, atLaunch: Bool = false) -> Bool {
    guard enabled else { return false }
    if let failed = lastFailure {
        let sinceFailure = now.timeIntervalSince(failed)
        if sinceFailure >= 0, sinceFailure < updateRetryInterval { return false }
    }
    if atLaunch { return true }
    guard let last = lastCheck else { return true }
    let elapsed = now.timeIntervalSince(last)
    return elapsed < 0 || elapsed >= updateCheckInterval
}

private func stripV(_ s: String) -> String {
    s.hasPrefix("v") || s.hasPrefix("V") ? String(s.dropFirst()) : s
}

private func numericParts(_ s: String) -> [Int]? {
    let parts = stripV(s).split(separator: ".", omittingEmptySubsequences: false)
    guard !parts.isEmpty else { return nil }
    var out: [Int] = []
    for p in parts {
        guard !p.isEmpty, p.allSatisfy(\.isASCII), let n = Int(p), n >= 0 else { return nil }
        out.append(n)
    }
    return out
}
