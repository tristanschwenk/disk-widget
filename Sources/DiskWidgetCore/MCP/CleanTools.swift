import Foundation

private let askFirst = "Ask the user and get an explicit yes before calling this."

/// A required, non-empty string argument; refused, naming the argument, when missing or of another type.
private func requiredString(_ args: [String: JSONValue], _ name: String) throws -> String {
    guard let s = args[name]?.stringValue, !s.isEmpty else {
        throw ToolRefusal(message: "Argument \(name) is required and must be a non-empty string.")
    }
    return s
}

/// A required absolute path argument.
private func requiredPath(_ args: [String: JSONValue]) throws -> String {
    let path = try requiredString(args, "path")
    guard path.hasPrefix("/") else { throw ToolRefusal(message: "Argument path must be an absolute path.") }
    return path
}

/// The base folder from the settings, refused when it is empty, relative or `/`: an empty stored
/// string would otherwise resolve to the process's current directory.
private func usableBaseFolder(_ ctx: MCPContext) throws -> URL {
    let base = ctx.settings().baseFolder
    guard base.isFileURL, base.baseURL == nil, base.relativePath.hasPrefix("/"),
          base.standardizedFileURL.path != "/" else {
        throw ToolRefusal(message: "The base folder setting (\(base.relativePath)) is not a usable folder. Set it in Disk Widget's settings.")
    }
    return base
}

/// The success result: what was done, the bytes freed when measured, and the free space read now.
private func doneResult(_ ctx: MCPContext, _ done: String, freed: Int64? = nil) -> JSONValue {
    var out: [String: JSONValue] = ["done": .string(done)]
    if let freed { out["freed_bytes"] = bytes(freed) }
    let free = try? ctx.readDisk().free
    out["free_bytes"] = free.map(bytes) ?? .null
    out["free_text"] = free.map { .string(formatBytes($0)) } ?? .null
    return .object(out)
}

/// Images matching `query`: `repository:tag`, or the image ID with or without `sha256:`, in full or
/// as a prefix of at least 12 characters.
private func matchingImages(_ query: String, in images: [DockerImage]) -> [DockerImage] {
    func bare(_ id: String) -> String { id.hasPrefix("sha256:") ? String(id.dropFirst(7)) : id }
    let q = bare(query)
    return images.filter { img in
        let tagged = img.repository != "<none>" && img.tag != "<none>"
        if tagged && "\(img.repository):\(img.tag)" == query { return true }
        let id = bare(img.id)
        return id == q || (q.count >= 12 && id.hasPrefix(q))
    }
}

private func describe(_ img: DockerImage) -> String {
    let id = img.id.hasPrefix("sha256:") ? String(img.id.dropFirst(7).prefix(12)) : String(img.id.prefix(12))
    return "\(img.repository):\(img.tag) (\(id))"
}

public func cleanTools(_ ctx: MCPContext) -> [MCPTool] {
    let validIDs = CacheAction.allCases.map(\.id).joined(separator: ", ")
    return [
        MCPTool(
            name: "clean_cache",
            description: "Deletes the contents of one cache with its own clean command (npm, yarn, pnpm, Homebrew, Docker build cache, stopped containers, dangling images) or empties Xcode DerivedData. Get the ids and sizes from list_caches. \(askFirst) Returns the space freed and the free space after.",
            inputSchema: objectSchema([
                "id": .object(["type": .string("string"), "enum": .array(CacheAction.allCases.map { .string($0.id) }),
                               "description": .string("Cache id from list_caches.")]),
            ]), readOnly: false,
            call: { args in
                let id = try requiredString(args, "id")
                guard let action = CacheAction(rawValue: id) else {
                    throw ToolRefusal(message: "Unknown cache id \(id). Valid ids: \(validIDs).")
                }
                let freed: Int64? = try await ctx.locks.run(tool: action.tool) {
                    let before = await measure(action, runner: ctx.runner, home: ctx.home)
                    do { try await clean(action, runner: ctx.runner, home: ctx.home) } catch {
                        throw ToolRefusal(message: error.localizedDescription)
                    }
                    guard let before else { return nil }
                    let measured = await measure(action, runner: ctx.runner, home: ctx.home)
                    // A folder-backed cache that cannot be measured any more is gone: all of it was freed.
                    // For the others a failed measure says nothing, so no figure is reported.
                    let folderBacked = action == .npm || action == .xcodeDerivedData
                    guard let after = measured ?? (folderBacked ? 0 : nil) else { return nil }
                    return max(0, before - after)
                }
                return doneResult(ctx, "cleaned \(action.title)", freed: freed)
            }),
        MCPTool(
            name: "remove_docker_image",
            description: "Deletes one Docker image (docker image rm, never forced; a tagged image loses only that tag). Refused when a container uses it or when the id matches several images. Get ids from list_docker_images. \(askFirst) Returns the free space after.",
            inputSchema: objectSchema([
                "id": .object(["type": .string("string"),
                               "description": .string("Image ID (with or without sha256:, or a prefix of at least 12 characters) or repository:tag.")]),
            ]), readOnly: false,
            call: { args in
                let id = try requiredString(args, "id")
                let removed: String = try await ctx.locks.run(tool: "docker") {
                    guard let images = await loadDockerImages(runner: ctx.runner) else {
                        throw ToolRefusal(message: DockerImageError.notRunning.localizedDescription)
                    }
                    let matches = matchingImages(id, in: images)
                    guard let image = matches.first else {
                        throw ToolRefusal(message: DockerImageError.notFound(id).localizedDescription)
                    }
                    guard matches.count == 1 else {
                        throw ToolRefusal(message: "Ambiguous id \(id): it matches \(matches.map(describe).joined(separator: ", ")). Use a longer ID or repository:tag.")
                    }
                    do { try await removeDockerImage(image, runner: ctx.runner) }
                    catch is CommandError { throw ToolRefusal(message: DockerImageError.notRunning.localizedDescription) }
                    catch { throw ToolRefusal(message: error.localizedDescription) }
                    return removeArgument(for: image)
                }
                return doneResult(ctx, "removed image \(removed)")
            }),
        MCPTool(
            name: "delete_node_modules",
            description: "Permanently deletes one node_modules folder inside the base folder (not to the Trash). Refused for a path outside the base folder, a symbolic link or anything not named node_modules. Get paths from list_node_modules. \(askFirst) Returns the space freed and the free space after.",
            inputSchema: objectSchema([
                "path": .object(["type": .string("string"),
                                 "description": .string("Absolute path of the node_modules folder, as list_node_modules returns it.")]),
            ]), readOnly: false,
            call: { args in
                let path = try requiredPath(args)
                let base = try usableBaseFolder(ctx)
                let url = URL(fileURLWithPath: path)
                let freed: Int64
                do {
                    freed = try await offPool {
                        try validateNodeModulesPath(url, base: base)
                        let size = measureFolder(url).freeable
                        try deleteNodeModules(url, base: base)
                        return size
                    }
                } catch {
                    throw ToolRefusal(message: error.localizedDescription)
                }
                return doneResult(ctx, "deleted \(path)", freed: freed)
            }),
        MCPTool(
            name: "remove_worktree",
            description: "Deletes one git worktree folder with git worktree remove (never forced); the branch is kept. Refused when it has uncommitted changes, unpushed commits or is locked. Get paths from list_worktrees. \(askFirst) Name every file in ignored_kept to the user, then pass that list as confirm_ignored. Confirming covers the top-level ignored entries listed in ignored_kept (an ignored folder counts as one entry); rebuildable output such as node_modules is deleted without being listed. Refused when the ignored files differ from confirm_ignored. Returns the free space after.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "path": .object(["type": .string("string"),
                                     "description": .string("Absolute path of the worktree, as list_worktrees returns it.")]),
                    "confirm_ignored": .object(["type": .string("array"), "items": .object(["type": .string("string")]),
                                                "description": .string("The ignored_kept list from list_worktrees, after the user agreed to lose those files. Empty when ignored_kept is empty.")]),
                ]),
                "required": .array([.string("path"), .string("confirm_ignored")]),
                "additionalProperties": .bool(false),
            ]), readOnly: false,
            call: { args in
                let path = try requiredPath(args)
                guard let raw = args["confirm_ignored"] else {
                    throw ToolRefusal(message: "Argument confirm_ignored is required. Call list_worktrees first, name every file in ignored_kept to the user, then pass that list as confirm_ignored.")
                }
                guard let items = raw.arrayValue else {
                    throw ToolRefusal(message: "Argument confirm_ignored must be an array of strings.")
                }
                let confirmed = try items.map { item -> String in
                    guard let s = item.stringValue else {
                        throw ToolRefusal(message: "Argument confirm_ignored must be an array of strings.")
                    }
                    return s
                }
                let base = try usableBaseFolder(ctx)
                let removed: WorktreeEntry = try await ctx.locks.run(tool: "git") {
                    do {
                        let entry = try await findWorktree(path: path, base: base, runner: ctx.runner)
                        try await removeWorktree(entry, runner: ctx.runner, expectedIgnored: confirmed)
                        return entry
                    } catch {
                        throw ToolRefusal(message: error.localizedDescription)
                    }
                }
                let branch = removed.branch.map { ", branch \($0) kept" } ?? ""
                return doneResult(ctx, "removed worktree \(removed.url.path)\(branch)", freed: removed.size.freeable)
            }),
    ]
}
