import Foundation

@main
struct LibraryFilesChecks {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let old = root.appendingPathComponent("old"), new = root.appendingPathComponent("new")
        for url in [old, new] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
        let data = Data("[]".utf8)
        try LibraryFiles.saveRegistry(data, in: old)
        try LibraryFiles.prepare(LibraryFiles.downloads(in: old), in: old)
        try LibraryFiles.prepare(LibraryFiles.applications(in: old), in: old)
        precondition(tryRead(LibraryFiles.registry(in: old)) == data)
        let firstEntries = try fm.contentsOfDirectory(atPath: old.path)
        precondition(firstEntries == ["_pt"])
        let personal = old.appendingPathComponent("personal")
        try fm.createDirectory(at: personal, withIntermediateDirectories: true)
        try Data("saved account fixture".utf8).write(to: personal.appendingPathComponent("data"))
        try Data("user file".utf8).write(to: old.appendingPathComponent("keep.txt"))
        try fm.createSymbolicLink(atPath: personal.appendingPathComponent("internal").path, withDestinationPath: personal.appendingPathComponent("data").path)
        try fm.createSymbolicLink(atPath: personal.appendingPathComponent("external").path, withDestinationPath: "../keep.txt")
        try fm.createSymbolicLink(atPath: personal.appendingPathComponent("relative").path, withDestinationPath: "data")
        try LibraryFiles.relocate(names: ["personal", "_pt"], from: old, to: new)
        precondition(tryRead(new.appendingPathComponent("personal/data")) == Data("saved account fixture".utf8))
        precondition(tryRead(old.appendingPathComponent("keep.txt")) == Data("user file".utf8))
        precondition(!fm.fileExists(atPath: personal.path))
        precondition(tryRead(LibraryFiles.registry(in: new)) == data)
        precondition(tryRead(new.appendingPathComponent("personal/internal")) == Data("saved account fixture".utf8))
        let external = try fm.destinationOfSymbolicLink(atPath: new.appendingPathComponent("personal/external").path)
        precondition(tryRead(new.appendingPathComponent("personal/external")) == Data("user file".utf8), "external target: \(external), old: \(old.path), new: \(new.path)")
        let relative = try fm.destinationOfSymbolicLink(atPath: new.appendingPathComponent("personal/relative").path)
        precondition(relative == "data")
        print("PASS: supporting files share one folder; moving a library preserves profiles and leaves unrelated siblings alone")

        try fm.createDirectory(at: personal, withIntermediateDirectories: true)
        do { try LibraryFiles.relocate(names: ["personal", "_pt"], from: new, to: old); fatalError("Conflict overwritten") } catch {}
        precondition(fm.fileExists(atPath: LibraryFiles.registry(in: new).path))
        do { try LibraryFiles.relocate(names: ["personal"], from: new, to: new.appendingPathComponent("inside")); fatalError("Nested destination accepted") } catch {}
        let outside = root.appendingPathComponent("outside")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let linked = root.appendingPathComponent("linked")
        try fm.createDirectory(at: linked, withIntermediateDirectories: true)
        try fm.createDirectory(at: linked.appendingPathComponent("_pt"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: LibraryFiles.metadata(in: linked), withDestinationURL: outside)
        do { try LibraryFiles.prepare(LibraryFiles.downloads(in: linked), in: linked); fatalError("Symlink escape accepted") } catch {}
        precondition(!fm.fileExists(atPath: outside.appendingPathComponent("downloads").path))
        print("PASS: library conflicts and nested destinations stop before moving; supporting-file symlinks cannot escape the library")

        let blocked = root.appendingPathComponent("blocked")
        try fm.createDirectory(at: blocked, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: blocked.appendingPathComponent("personal").path, withDestinationPath: "/nonexistent-launcher-fixture")
        do { try LibraryFiles.relocate(names: ["personal", "_pt"], from: new, to: blocked); fatalError("Dangling destination overwritten") } catch {}
        precondition(fm.fileExists(atPath: LibraryFiles.registry(in: new).path))
        precondition(fm.fileExists(atPath: new.appendingPathComponent("personal/data").path))
        print("PASS: failed library move rolls back earlier renames without overwriting a dangling destination link")
    }
    static func tryRead(_ url: URL) -> Data? { try? Data(contentsOf: url) }
}
