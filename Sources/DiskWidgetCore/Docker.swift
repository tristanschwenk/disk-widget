import Foundation

public enum DockerStatus: Equatable {
    case running, notRunning, notInstalled
}

public func dockerStatus(runner: CommandRunning) async -> DockerStatus {
    do {
        let r = try await runner.run("docker", ["info", "--format", "{{.ServerVersion}}"], timeout: 15)
        return r.exitCode == 0 ? .running : .notRunning
    } catch CommandError.notFound {
        return .notInstalled
    } catch {
        return .notRunning
    }
}

/// Docker prints decimal units ("1.919GB", "12kB", "258.2MB (6%)"). Returns bytes, or nil if unreadable.
public func parseDockerSize(_ s: String) -> Int64? {
    let head = s.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
    let units: [(String, Double)] = [
        ("TB", 1e12), ("GB", 1e9), ("MB", 1e6), ("kB", 1e3), ("KB", 1e3), ("B", 1),
    ]
    for (suffix, factor) in units where head.hasSuffix(suffix) {
        let number = String(head.dropLast(suffix.count))
        guard let value = Double(number), value.isFinite, value >= 0 else { return nil }
        let bytes = (value * factor).rounded()
        guard bytes.isFinite, bytes < 9.2e18 else { return nil }
        return Int64(bytes)
    }
    return nil
}

public struct DockerDF: Equatable {
    public let buildCacheReclaimable: Int64
    public let containersReclaimable: Int64
}

private struct DFLine: Decodable {
    let type: String
    let reclaimable: String

    enum CodingKeys: String, CodingKey {
        case type = "Type"
        case reclaimable = "Reclaimable"
    }
}

public func parseDockerDF(_ jsonLines: String) -> DockerDF {
    var cache: Int64 = 0
    var containers: Int64 = 0
    for line in jsonLines.split(whereSeparator: \.isNewline) {
        guard let row = try? JSONDecoder().decode(DFLine.self, from: Data(line.utf8)) else { continue }
        let size = parseDockerSize(row.reclaimable) ?? 0
        switch row.type {
        case "Build Cache": cache = size
        case "Containers": containers = size
        default: break
        }
    }
    return DockerDF(buildCacheReclaimable: cache, containersReclaimable: containers)
}

public struct DockerImage: Equatable, Sendable {
    public let id: String
    public let repository: String
    public let tag: String
    public let uniqueSize: Int64
    public var inUseBy: [String]

    /// Stable identity of a row: several tags can share one image ID.
    public var rowID: String { "\(id)|\(repository)|\(tag)" }

    /// Untagged and used by no container: what `docker image prune` removes.
    public var isDangling: Bool { repository == "<none>" && inUseBy.isEmpty }
}

/// Keeps every image, or only those no container uses when `showInUse` is false, and counts the others.
public func listedImages(_ images: [DockerImage], showInUse: Bool) -> (shown: [DockerImage], hiddenCount: Int) {
    let shown = showInUse ? images : images.filter { $0.inUseBy.isEmpty }
    return (shown, images.count - shown.count)
}

/// The argument for `docker image rm`: `repository:tag` for a tagged row (removes only that tag),
/// the image ID for an untagged row. Never used with --force.
public func removeArgument(for image: DockerImage) -> String {
    let untagged = image.repository.isEmpty || image.repository == "<none>" || image.tag.isEmpty || image.tag == "<none>"
    return untagged ? image.id : "\(image.repository):\(image.tag)"
}

private struct VerboseDF: Decodable {
    struct Image: Decodable {
        let id: String
        let repository: String
        let tag: String
        let uniqueSize: String

        enum CodingKeys: String, CodingKey {
            case id = "ID", repository = "Repository", tag = "Tag", uniqueSize = "UniqueSize"
        }
    }
    let images: [Image]

    enum CodingKeys: String, CodingKey { case images = "Images" }
}

private struct PSRow: Decodable {
    let image: String
    let names: String

    enum CodingKeys: String, CodingKey { case image = "Image", names = "Names" }
}

public func parseDockerImages(dfVerbose: String, psAll: String) -> [DockerImage] {
    guard let df = try? JSONDecoder().decode(VerboseDF.self, from: Data(dfVerbose.utf8)) else { return [] }
    let containers = psAll.split(whereSeparator: \.isNewline).compactMap {
        try? JSONDecoder().decode(PSRow.self, from: Data($0.utf8))
    }
    func bare(_ id: String) -> String { id.hasPrefix("sha256:") ? String(id.dropFirst(7)) : id }
    // Match by name:tag, or by image ID where the shorter ID is a prefix of the longer (12 characters minimum).
    func uses(_ c: PSRow, _ img: VerboseDF.Image) -> Bool {
        let ref = img.tag == "latest" ? img.repository : "\(img.repository):\(img.tag)"
        if c.image == "\(img.repository):\(img.tag)" || c.image == ref { return true }
        let a = bare(c.image), b = bare(img.id)
        return min(a.count, b.count) >= 12 && (a.hasPrefix(b) || b.hasPrefix(a))
    }
    // Several tags can point at one image ID: every row of that image shows the union of its containers.
    var byID: [String: [String]] = [:]
    for img in df.images {
        let names = containers.filter { uses($0, img) }.map(\.names)
        let key = bare(img.id)
        byID[key, default: []] += names.filter { !(byID[key] ?? []).contains($0) }
    }
    let images = df.images.map { img in
        DockerImage(id: img.id, repository: img.repository, tag: img.tag,
                    uniqueSize: parseDockerSize(img.uniqueSize) ?? 0, inUseBy: byID[bare(img.id)] ?? [])
    }
    return images.sorted { $0.uniqueSize > $1.uniqueSize }
}

/// Bytes held by untagged images no container uses.
public func danglingSize(_ images: [DockerImage]) -> Int64 {
    images.filter(\.isDangling).reduce(0) { $0 + $1.uniqueSize }
}

/// Image list from `docker system df -v` and `docker ps -a`, or nil when either command fails or Docker is unavailable.
public func loadDockerImages(runner: CommandRunning) async -> [DockerImage]? {
    guard let dfv = try? await runner.run("docker", ["system", "df", "-v", "--format", "{{json .}}"], timeout: 30),
          dfv.exitCode == 0,
          let ps = try? await runner.run("docker", ["ps", "-a", "--no-trunc", "--format", "{{json .}}"], timeout: 30),
          ps.exitCode == 0 else { return nil }
    return parseDockerImages(dfVerbose: dfv.stdout, psAll: ps.stdout)
}

public enum DockerImageError: Error, Equatable, LocalizedError {
    case notRunning
    case notFound(String)
    case inUse([String])
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .notRunning: return "Docker is not running"
        case .notFound(let id): return "No image with ID \(id)"
        case .inUse(let containers): return "In use by \(containers.joined(separator: ", "))"
        case .failed(let message): return message
        }
    }
}

/// Removes one image row with `docker image rm`, never with --force. Refuses an image a container uses.
public func removeDockerImage(_ image: DockerImage, runner: CommandRunning) async throws {
    guard image.inUseBy.isEmpty else { throw DockerImageError.inUse(image.inUseBy) }
    let r = try await runner.run("docker", ["image", "rm", removeArgument(for: image)], timeout: 600)
    guard r.exitCode == 0 else {
        let text = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        throw DockerImageError.failed(text.isEmpty ? "docker image rm failed" : text)
    }
}
