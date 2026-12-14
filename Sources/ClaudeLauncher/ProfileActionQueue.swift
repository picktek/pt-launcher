import Combine
import Foundation

/// Keep profile actions local to their row and serialize changes to each
/// provider's shared registry and launch helper.
@MainActor final class ProfileActionQueue: ObservableObject {
    @Published private(set) var progress: [UUID: String] = [:]
    @Published private(set) var errors: [UUID: String] = [:]
    private var pending: [(UUID, String, () async throws -> Void)] = []
    private var worker: Task<Void, Never>?
    var busy: Bool { !progress.isEmpty }
    func contains(_ id: UUID) -> Bool { progress[id] != nil }

    @discardableResult func enqueue(_ id: UUID, message: String, operation: @escaping () async throws -> Void) -> Bool {
        guard !contains(id) else { return false }
        errors[id] = nil
        progress[id] = worker == nil ? message : "Waiting…"
        pending.append((id, message, operation))
        if worker == nil {
            worker = Task { [self] in
                while !pending.isEmpty {
                    let (id, message, operation) = pending.removeFirst()
                    progress[id] = message
                    do { try await operation() }
                    catch is CancellationError {}
                    catch { errors[id] = error.localizedDescription }
                    progress[id] = nil
                }
                worker = nil
            }
        }
        return true
    }
    func clearError(_ id: UUID) { errors[id] = nil }
    func waitUntilIdle() async { await worker?.value }
}
