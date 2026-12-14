import Foundation

public enum DockerStatus: Equatable {
    case running, notRunning, notInstalled
}

public func dockerStatus(runner: CommandRunning) async -> DockerStatus {
    do {
        let r = try await runner.run("docker", ["info", "--format", "{{.ServerVersion}}"], timeout: 600)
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
        guard let value = Double(number), value >= 0 else { return nil }
        return Int64((value * factor).rounded())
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

public struct DockerImage: Identifiable, Equatable {
    public let id: String
    public let repository: String
    public let tag: String
    public let uniqueSize: Int64
    public var inUseBy: [String]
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
    let images = df.images.map { img -> DockerImage in
        let bareID = img.id.hasPrefix("sha256:") ? String(img.id.dropFirst(7)) : img.id
        let ref = img.tag == "latest" ? img.repository : "\(img.repository):\(img.tag)"
        let users = containers.filter { c in
            if c.image == "\(img.repository):\(img.tag)" || c.image == ref { return true }
            // a container made from an image ID (or an ID prefix)
            let cid = c.image.hasPrefix("sha256:") ? String(c.image.dropFirst(7)) : c.image
            return cid.count >= 12 && bareID.hasPrefix(cid)
        }.map(\.names)
        return DockerImage(id: img.id, repository: img.repository, tag: img.tag,
                           uniqueSize: parseDockerSize(img.uniqueSize) ?? 0, inUseBy: users)
    }
    return images.sorted { $0.uniqueSize > $1.uniqueSize }
}

/// Bytes held by untagged images no container uses.
public func danglingSize(_ images: [DockerImage]) -> Int64 {
    images.filter { $0.repository == "<none>" && $0.inUseBy.isEmpty }.reduce(0) { $0 + $1.uniqueSize }
}
