import Foundation

/// Every application-owned data file lives below the user's library folder.
/// macOS owns preferences, security bookmarks, and Application Scripts.
enum LibraryFiles {
    static func metadata(in root: URL) -> URL {
        let legacy = root.appendingPathComponent("_claude_launcher", isDirectory: true)
        if FileManager.default.fileExists(atPath: legacy.appendingPathComponent("profiles.json").path) { return legacy }
        return root.appendingPathComponent("_pt/claude", isDirectory: true)
    }
    static func registry(in root: URL) -> URL { metadata(in: root).appendingPathComponent("profiles.json") }
    static func downloads(in root: URL) -> URL { metadata(in: root).appendingPathComponent("downloads", isDirectory: true) }
    static func applications(in root: URL) -> URL { metadata(in: root).appendingPathComponent("Applications", isDirectory: true) }

    static func prepare(_ directory: URL, in root: URL) throws {
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        let requestedRoot = root.standardizedFileURL.path
        let requested = directory.standardizedFileURL.path
        guard requested.hasPrefix(requestedRoot + "/") else { throw CocoaError(.fileWriteNoPermission) }
        let directory = URL(fileURLWithPath: base.path + requested.dropFirst(requestedRoot.count), isDirectory: true)
        var current = base
        for part in directory.path.dropFirst(base.path.count + 1).split(separator: "/") {
            current.appendPathComponent(String(part), isDirectory: true)
            let attributes = try? FileManager.default.attributesOfItem(atPath: current.path)
            if let attributes {
                guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw CocoaError(.fileWriteNoPermission) }
            } else {
                try FileManager.default.createDirectory(at: current, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            }
        }
    }

    static func saveRegistry(_ data: Data, in root: URL) throws {
        let directory = metadata(in: root)
        let fm = FileManager.default
        try prepare(directory, in: root)
        let existing = try? fm.attributesOfItem(atPath: registry(in: root).path)
        if let existing, existing[.type] as? FileAttributeType != .typeRegular {
            throw CocoaError(.fileWriteNoPermission)
        }
        try data.write(to: registry(in: root), options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: registry(in: root).path)
    }

    /// Atomic renames preserve executable provenance and avoid partial copies.
    /// Never move unregistered siblings or overwrite a destination.
    static func relocate(names: [String], from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        let from = source.resolvingSymlinksInPath().standardizedFileURL
        let to = destination.resolvingSymlinksInPath().standardizedFileURL
        guard from != to else { return }
        guard !to.path.hasPrefix(from.path + "/"), !from.path.hasPrefix(to.path + "/") else {
            throw Failure("Choose a folder outside your current Launcher folder.")
        }
        let unique = Array(Set(names)).sorted()
        guard unique.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") }) else {
            throw Failure("The library contains an unsupported folder layout. Nothing was moved.")
        }
        let entries = unique.filter { fm.fileExists(atPath: from.appendingPathComponent($0).path) }
        for name in entries {
            guard !fm.fileExists(atPath: to.appendingPathComponent(name).path) else {
                throw Failure("The selected folder already contains \(name). Choose an empty folder so nothing is overwritten.")
            }
        }
        var moved: [String] = []
        do {
            for name in entries {
                guard renamex_np(from.appendingPathComponent(name).path, to.appendingPathComponent(name).path, UInt32(RENAME_EXCL)) == 0 else {
                    if errno == EXDEV { throw Failure("Choose a folder on the same disk to move this library. Moving an existing library between disks is not supported yet.") }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                moved.append(name)
            }
            try repairLinks(names: entries, from: from, to: to)
        } catch {
            for name in moved.reversed() {
                guard renamex_np(to.appendingPathComponent(name).path, from.appendingPathComponent(name).path, UInt32(RENAME_EXCL)) == 0 else {
                    throw Failure("The folder move stopped. Some files are preserved at \(to.path). Reconnect that folder before continuing.")
                }
            }
            throw error
        }
    }
    private static func repairLinks(names: [String], from old: URL, to new: URL) throws {
        let fm = FileManager.default
        var changes: [(URL, String)] = []
        do {
            // Relative links inside profiles keep working after an atomic move.
            // Rebase absolute internal links; preserve relative external targets.
            for name in names where name != "_claude_launcher" && name != "_pt" {
                guard let walk = fm.enumerator(at: new.appendingPathComponent(name), includingPropertiesForKeys: [.isSymbolicLinkKey]) else { continue }
                for case let entry as URL in walk {
                    let link = entry.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.appendingPathComponent(entry.lastPathComponent)
                    guard link.path.hasPrefix(new.path + "/") else { throw CocoaError(.fileWriteNoPermission) }
                    guard try link.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true else { continue }
                    walk.skipDescendants()
                    let target = try fm.destinationOfSymbolicLink(atPath: link.path)
                    let oldLink = old.path + link.path.dropFirst(new.path.count)
                    let resolved = (target.hasPrefix("/") ? target : (oldLink as NSString).deletingLastPathComponent + "/" + target) as NSString
                    let absolute = resolved.standardizingPath
                    let internalTarget = names.contains { absolute == old.appendingPathComponent($0).path || absolute.hasPrefix(old.appendingPathComponent($0).path + "/") }
                    let replacement: String
                    if internalTarget {
                        guard target.hasPrefix("/") else { continue }
                        replacement = new.path + absolute.dropFirst(old.path.count)
                    } else {
                        guard !target.hasPrefix("/") else { continue }
                        replacement = absolute
                    }
                    // Prepare a replacement link before atomically swapping it.
                    let temporary = link.deletingLastPathComponent().appendingPathComponent(".launcher-link-\(UUID().uuidString)")
                    try fm.createSymbolicLink(atPath: temporary.path, withDestinationPath: replacement)
                    guard rename(temporary.path, link.path) == 0 else {
                        let code = errno
                        try? fm.removeItem(at: temporary)
                        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
                    }
                    changes.append((link, target))
                }
            }
        } catch {
            for (link, target) in changes.reversed() {
                try fm.removeItem(at: link)
                try fm.createSymbolicLink(atPath: link.path, withDestinationPath: target)
            }
            throw error
        }
    }
    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
