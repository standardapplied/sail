import SailControls

/// What the shell says over whichever place shows: a release of Sail staged to open next, until the person closes it; and that the
/// app runs from the copy macOS made of a download, until the person closes it or its time is up.
enum UpdateNews {
    /// The ids of their toasts.
    static let toast = -1, copyToast = -2

    /// Release `version` is staged: Restart opens it now, and Sail opens as it next time anyway.
    static func ready(_ version: String) -> Toast.Says {
        Toast.Says(.done, words: "Sail \(version) is ready", detail: "It opens next time Sail starts.", action: "Restart")
    }

    /// Sail runs from the copy macOS made of a download.
    static let translocated = Toast.Says(.done, words: "Sail is running from a copy macOS made", detail: "Move Sail to Applications and open it from there.")

    /// The toasts saying `version` staged and, where `translocated`, the copy the app runs from: none while neither is so.
    static func items(_ version: String?, translocated: Bool) -> [ToastStack.Item] {
        (translocated ? [ToastStack.Item(id: copyToast, says: Self.translocated)] : []) + (version.map { [ToastStack.Item(id: toast, says: ready($0))] } ?? [])
    }
}
