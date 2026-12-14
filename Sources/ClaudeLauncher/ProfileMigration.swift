import Foundation
import CryptoKit

/// Copies into a fresh destination and validates file contents before publishing it.
/// Source paths are never changed, renamed, or deleted.
enum ProfileMigration {
    struct Item: Sendable {
        let source: URL
        let destinationName: String
    }
    struct Result: Sendable {
        let destination: URL
        let fileCount: Int
        let byteCount: Int64
    }
    struct Entry: Equatable {
        let directory: Bool
        let size: Int64
        let hash: String
        let permissions: Int
        var link: String? = nil
    }
    struct Failure: LocalizedError {
        let message: String
        var sourceChanged = false
        var errorDescription: String? { message }
    }

    // Let Claude install its own downloaded runtime. Copying its claude.app from
    // a sandbox attributes that executable to this launcher and triggers a
    // misleading Gatekeeper prompt. Account data and session directories are
    // separate and remain in the verified copy, including database journals.
    private static func isRuntimeFile(relative: String, type: FileAttributeType?, desktop: Bool) -> Bool {
        type == .typeSocket || (desktop && ["/SingletonLock", "/SingletonCookie", "/SingletonSocket", "/claude-code"].contains(relative))
    }

    private final class CopyFilter: NSObject, FileManagerDelegate {
        let source: URL
        let desktop: Bool
        init(source: URL, desktop: Bool) { self.source = source; self.desktop = desktop }
        func fileManager(_ fileManager: FileManager, shouldCopyItemAt srcURL: URL, to dstURL: URL) -> Bool {
            let relative = String(srcURL.path.dropFirst(source.path.count))
            let type = (try? fileManager.attributesOfItem(atPath: srcURL.path)[.type]) as? FileAttributeType
            return !ProfileMigration.isRuntimeFile(relative: relative, type: type, desktop: desktop)
        }
    }

    static func snapshot(_ url: URL, linkRoots: [String: String] = [:], desktop: Bool = false) throws -> [String: Entry] {
        let fm = FileManager.default
        var result: [String: Entry] = [:]
        func visit(_ current: URL, relative: String) throws {
            try Task.checkCancellation()
            let attrs = try fm.attributesOfItem(atPath: current.path)
            let type = attrs[.type] as? FileAttributeType
            if isRuntimeFile(relative: relative, type: type, desktop: desktop) { return }
            guard type == .typeRegular || type == .typeDirectory || type == .typeSymbolicLink else {
                throw Failure(message: "This file cannot be safely copied: \(current.lastPathComponent). Your original Claude can stay open.")
            }
            let permissions = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
            if type == .typeSymbolicLink {
                let target = try fm.destinationOfSymbolicLink(atPath: current.path)
                let absolute = linkPath(target, at: current)
                let normalized = remap(absolute, roots: linkRoots)
                result[relative] = Entry(directory: false, size: 0, hash: "", permissions: permissions, link: normalized)
            } else if type == .typeDirectory {
                result[relative] = Entry(directory: true, size: 0, hash: "", permissions: permissions)
                for child in try fm.contentsOfDirectory(at: current, includingPropertiesForKeys: nil).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    try visit(child, relative: relative + "/" + child.lastPathComponent)
                }
            } else {
                let file = try FileHandle(forReadingFrom: current)
                defer { try? file.close() }
                var hash = SHA256()
                var size: Int64 = 0
                while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                    try Task.checkCancellation()
                    hash.update(data: chunk)
                    size += Int64(chunk.count)
                }
                result[relative] = Entry(directory: false, size: size, hash: hash.finalize().map { String(format: "%02x", $0) }.joined(), permissions: permissions)
            }
        }
        try visit(url, relative: "")
        return result
    }

    private static func linkPath(_ target: String, at link: URL) -> String {
        let path = target.hasPrefix("/") ? target : link.deletingLastPathComponent().path + "/" + target
        return (path as NSString).standardizingPath
    }
    private static func remap(_ path: String, roots: [String: String]) -> String {
        for source in roots.keys.sorted(by: { $0.count > $1.count }) {
            if path == source || path.hasPrefix(source + "/") { return roots[source]! + path.dropFirst(source.count) }
        }
        return path
    }

    static func copyVerified(items: [Item], destination: URL,
                             maxAttempts: Int = 3,
                             progress: @Sendable (String) -> Void = { _ in },
                             beforeVerification: () throws -> Void = {}) throws -> Result {
        for attempt in 1...max(1, maxAttempts) {
            do {
                return try copyAttempt(items: items, destination: destination, progress: progress, beforeVerification: beforeVerification)
            } catch {
                let nsError = error as NSError
                let changed = (error as? Failure)?.sourceChanged == true
                    || (nsError.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(nsError.code))
                guard changed, attempt < maxAttempts else { throw error }
                progress("Claude saved a change. Checking a fresh copy…")
                try Task.checkCancellation()
            }
        }
        throw Failure(message: "The copy could not be completed. Your original Claude is unchanged.")
    }

    private static func copyAttempt(items: [Item], destination: URL,
                                    progress: @Sendable (String) -> Void,
                                    beforeVerification: () throws -> Void) throws -> Result {
        let fm = FileManager.default
        guard !items.isEmpty, !fm.fileExists(atPath: destination.path) else {
            throw Failure(message: "Choose a new profile destination. Existing folders will not be overwritten.")
        }
        let canonicalDestination = destination.resolvingSymlinksInPath().standardizedFileURL.path
        var names = Set<String>()
        var sourcePaths = Set<String>()
        for item in items {
            guard ["desktop", "code", "legacy-code-settings"].contains(item.destinationName), names.insert(item.destinationName).inserted else {
                throw Failure(message: "Invalid migration layout.")
            }
            let source = item.source.resolvingSymlinksInPath().standardizedFileURL.path
            guard sourcePaths.insert(source).inserted else { throw Failure(message: "The same source folder was selected twice.") }
            guard (try fm.attributesOfItem(atPath: item.source.path)[.type] as? FileAttributeType) != .typeSymbolicLink else {
                throw Failure(message: "Your Claude data folder is itself a link to another location. Choose its actual location before migrating.")
            }
            guard canonicalDestination != source, !canonicalDestination.hasPrefix(source + "/"), !source.hasPrefix(canonicalDestination + "/") else {
                throw Failure(message: "The new profile must be outside the original Claude folders.")
            }
        }
        progress("Checking your existing files…")
        let sourceRoots = Dictionary(uniqueKeysWithValues: items.map { ($0.source.standardizedFileURL.path, "@" + $0.destinationName) })
        let originals = try items.map { try snapshot($0.source, linkRoots: sourceRoots, desktop: $0.destinationName == "desktop") }
        let bytes = originals.reduce(Int64(0)) { $0 + $1.values.reduce(Int64(0)) { $0 + $1.size } }
        if let free = try? destination.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           free < bytes + 256 * 1024 * 1024 {
            throw Failure(message: "There is not enough free space for a verified copy. Free some space and try again.")
        }
        let library = destination.deletingLastPathComponent()
        let temporary = LibraryFiles.metadata(in: library).appendingPathComponent("temporary", isDirectory: true)
        try LibraryFiles.prepare(temporary, in: library)
        let staging = temporary.appendingPathComponent("migration-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            // A failed/interrupted run remains unregistered. Keep its files for
            // inspection; never attempt cleanup of a source or unowned directory.
            progress("Copying your Claude data…")
            for item in items {
                try Task.checkCancellation()
                let copier = FileManager()
                let filter = CopyFilter(source: item.source, desktop: item.destinationName == "desktop")
                copier.delegate = filter
                try withExtendedLifetime(filter) {
                    try copier.copyItem(at: item.source, to: staging.appendingPathComponent(item.destinationName))
                }
            }
            // Preserve links without traversing them. Internal links follow the
            // managed copy; external links keep pointing at the same location.
            let movedRoots = Dictionary(uniqueKeysWithValues: items.map { ($0.source.standardizedFileURL.path, destination.appendingPathComponent($0.destinationName).path) })
            for (index, item) in items.enumerated() {
                for (relative, entry) in originals[index] where entry.link != nil {
                    let originalLink = URL(fileURLWithPath: item.source.path + relative)
                    let originalTarget = try fm.destinationOfSymbolicLink(atPath: originalLink.path)
                    let target = remap(linkPath(originalTarget, at: originalLink), roots: movedRoots)
                    let copiedLink = URL(fileURLWithPath: staging.appendingPathComponent(item.destinationName).path + relative)
                    try fm.removeItem(at: copiedLink)
                    try fm.createSymbolicLink(atPath: copiedLink.path, withDestinationPath: target)
                }
            }
            try beforeVerification()
            progress("Verifying the copy…")
            var copiedRoots = Dictionary(uniqueKeysWithValues: items.map { (destination.appendingPathComponent($0.destinationName).path, "@" + $0.destinationName) })
            for item in items { copiedRoots[staging.appendingPathComponent(item.destinationName).path] = "@" + item.destinationName }
            for (index, item) in items.enumerated() {
                guard try snapshot(item.source, linkRoots: sourceRoots, desktop: item.destinationName == "desktop") == originals[index] else {
                    throw Failure(message: "Claude is still saving changes, so the copy could not be verified. Try Copy & Open again when it is less busy. Your existing Claude stays open.", sourceChanged: true)
                }
                guard try snapshot(staging.appendingPathComponent(item.destinationName), linkRoots: copiedRoots, desktop: item.destinationName == "desktop") == originals[index] else {
                    throw Failure(message: "The copied files did not match the originals. Nothing has been switched. Try copying again.")
                }
            }
            let code = staging.appendingPathComponent("code", isDirectory: true)
            if !names.contains("code") { try fm.createDirectory(at: code, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
            if names.contains("legacy-code-settings") {
                let legacy = staging.appendingPathComponent("legacy-code-settings")
                let target = code.appendingPathComponent(".claude.json")
                // Claude first reads <config dir>/.config.json. Without that,
                // default launches read ~/.claude.json, while explicit profile
                // launches read <config dir>/.claude.json. Preserve this priority.
                if !fm.fileExists(atPath: code.appendingPathComponent(".config.json").path) {
                    if fm.fileExists(atPath: target.path), try snapshot(legacy) != snapshot(target) {
                        try fm.moveItem(at: target, to: staging.appendingPathComponent("code-settings-before-copy.json"))
                    }
                    if !fm.fileExists(atPath: target.path) { try fm.copyItem(at: legacy, to: target) }
                }
                // Retain the standalone copy as recovery evidence too.
            }
            try Task.checkCancellation()
            let receipt = "Verified file contents, permissions, and symbolic links against the source before and after copying. Original files retained; no application was closed. Runtime sockets, Chromium instance locks, and the downloaded Desktop claude-code runtime are excluded. Claude installs its own runtime. Account settings and saved sessions are included. Claude Code settings priority is preserved; an inactive Code settings file, if replaced in the copy, is retained as code-settings-before-copy.json.\n" + items.map { $0.source.path }.joined(separator: "\n")
            try receipt.write(to: staging.appendingPathComponent("migration-receipt.txt"), atomically: true, encoding: .utf8)
            try fm.moveItem(at: staging, to: destination)
            return Result(destination: destination, fileCount: originals.reduce(0) { $0 + $1.values.filter { !$0.directory }.count }, byteCount: bytes)
        } catch {
            let nsError = error as NSError
            let changed = (error as? Failure)?.sourceChanged == true
                || (nsError.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(nsError.code))
            throw Failure(message: "\(error.localizedDescription) Your original data is unchanged. The unfinished copy is at \(staging.path).", sourceChanged: changed)
        }
    }
}
