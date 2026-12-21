import SailSession

/// Which line a conversation keeps where it stands when lines arrive before the first one it had: the pure rule behind "older lines
/// load without moving the words being read".
public enum OlderAnchor {
    /// The line to hold in place: the line that was first (`old`) where it still stands and is no longer first in `keys` (lines came
    /// in over it); nil where nothing came in over it, or it is gone.
    public static func keep(first old: ThreadLine.Key?, in keys: [ThreadLine.Key]) -> ThreadLine.Key? {
        guard let old, keys.first != old, keys.contains(old) else { return nil }
        return old
    }
}
