import Foundation

extension Task where Failure == any Error {
    /// The task's value, the task cancelled when the test awaiting it is: a read the code under
    /// test never answers ends with the test's time limit, never later.
    public var awaited: Success {
        get async throws {
            try await withTaskCancellationHandler { try await value } onCancel: { cancel() }
        }
    }
}

extension Task where Failure == Never {
    /// The task's value, the task cancelled when the test awaiting it is.
    public var awaited: Success {
        get async {
            await withTaskCancellationHandler { await value } onCancel: { cancel() }
        }
    }
}
