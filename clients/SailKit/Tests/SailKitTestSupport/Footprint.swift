#if canImport(Darwin)
import Darwin

/// What a drive reads of the memory its app holds.
public enum Footprint {
    /// The most memory the process has held resident so far, in MB.
    public static var peak: Double {
        var usage = rusage()
        return getrusage(RUSAGE_SELF, &usage) == 0 ? Double(usage.ru_maxrss) / 1_048_576 : -1
    }
}
#endif
