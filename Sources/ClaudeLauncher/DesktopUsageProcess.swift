import Foundation
import Security
import Darwin

/// Launch directly from PT so the reader inherits its sandbox. Pass an implicit
/// bookmark for the active profile-folder grant. Only normalized usage returns.
enum DesktopUsageProcess {
    enum Failure: Error { case signature, unavailable, invalidResponse }

    static func read(reader: URL, desktop: URL, account: String, allowPrompt: Bool) async throws -> String {
        try await Task.detached(priority: .utility) {
            var code: SecStaticCode?
            var requirement: SecRequirement?
            let rule = "anchor apple generic and identifier \"com.picktek.pt-launcher.desktop-usage\" and certificate leaf[subject.OU] = \"N43S8JF6JT\""
            guard SecStaticCodeCreateWithPath(reader as CFURL, [], &code) == errSecSuccess,
                  let code,
                  SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
                  SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess else {
                throw Failure.signature
            }
            let bookmark = try desktop.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            guard bookmark.count <= 65_536 else { throw Failure.unavailable }
            let process = Process()
            process.executableURL = reader
            process.arguments = [desktop.resolvingSymlinksInPath().standardizedFileURL.path, account, allowPrompt ? "interactive" : "background"]
            process.environment = ["PATH": "/usr/bin:/bin"]
            let input = Pipe()
            process.standardInput = input
            process.standardError = FileHandle.nullDevice
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            defer {
                if process.isRunning { process.terminate() }
                try? input.fileHandleForWriting.close()
                try? input.fileHandleForReading.close()
                try? pipe.fileHandleForWriting.close()
                try? pipe.fileHandleForReading.close()
            }
            try input.fileHandleForReading.close()
            try input.fileHandleForWriting.write(contentsOf: bookmark)
            try input.fileHandleForWriting.close()
            try pipe.fileHandleForWriting.close()
            let deadline = Date().addingTimeInterval(allowPrompt ? 120 : 45)
            var output = Data()
            var ended = false
            while Date() < deadline {
                try Task.checkCancellation()
                var descriptor = pollfd(fd: pipe.fileHandleForReading.fileDescriptor, events: Int16(POLLIN | POLLHUP), revents: 0)
                let ready = poll(&descriptor, 1, 100)
                if ready == 0 { continue }
                if ready < 0 {
                    if errno == EINTR { continue }
                    throw Failure.unavailable
                }
                var buffer = [UInt8](repeating: 0, count: 8192)
                let count = Darwin.read(descriptor.fd, &buffer, buffer.count)
                if count == 0 { ended = true; break }
                if count < 0 {
                    if errno == EINTR { continue }
                    throw Failure.unavailable
                }
                output.append(contentsOf: buffer.prefix(count))
                guard output.count <= 65_536 else { throw Failure.invalidResponse }
            }
            guard ended else { throw Failure.unavailable }
            process.waitUntilExit()
            guard process.terminationStatus == 0, let text = String(data: output, encoding: .utf8) else {
                throw Failure.invalidResponse
            }
            return text
        }.value
    }
}
