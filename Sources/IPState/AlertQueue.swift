import Foundation

/// Serial delivery with one owned tail; cancellation also cancels its queued predecessors.
@MainActor
final class AlertQueue {
    private enum State {
        case idle
        case delivering(id: UUID, task: Task<Void, Never>)

        var task: Task<Void, Never>? {
            if case .delivering(_, let task) = self { return task }
            return nil
        }
    }

    private var state = State.idle

    func enqueue(_ delivery: @escaping @MainActor () async -> Void) {
        let previous = state.task
        let id = UUID()
        let task = Task { [weak self] in
            defer { self?.finish(id) }
            await withTaskCancellationHandler {
                await previous?.value
            } onCancel: {
                previous?.cancel()
            }
            guard !Task.isCancelled else { return }
            await delivery()
        }
        state = .delivering(id: id, task: task)
    }

    func cancel() {
        state.task?.cancel()
        state = .idle
    }

    private func finish(_ id: UUID) {
        guard case .delivering(let current, _) = state, current == id else { return }
        state = .idle
    }
}
