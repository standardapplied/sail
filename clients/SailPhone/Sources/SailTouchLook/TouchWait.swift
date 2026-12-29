import Foundation
import SailDesign

/// A wait followed on a clock (``Loading``): each stage told as it comes, from nothing shown to the loader to its slow line. The
/// kit's loaders and its spinner follow their waits here, so none keeps a timer of its own.
@MainActor
enum TouchWait {
    /// Follows a wait that begins now, on `now`'s clock of seconds, pausing with `pause` until each next stage and telling it,
    /// until the last (``LoadingStage/slow``) or the task that follows it ends.
    static func follow(now: () -> Double, pause: (Double) async -> Void, tell: (LoadingStage) -> Void) async {
        let began = now()
        while let next = Loading.next(waited: now() - began) {
            await pause(next + Look.Timing.past)
            guard !Task.isCancelled else { return }
            tell(Loading.stage(waited: now() - began))
        }
    }

    /// Follows a wait that begins now on the real clock.
    static func follow(_ tell: (LoadingStage) -> Void) async {
        await follow(now: { Date().timeIntervalSinceReferenceDate }, pause: { try? await Task.sleep(for: .seconds($0)) }, tell: tell)
    }

    /// Waits out the quiet of a wait (``Look/Timing/skeletonDelay``), and says whether the wait is still wanted after it.
    static func pastQuiet() async -> Bool {
        try? await Task.sleep(for: .seconds(Look.Timing.skeletonDelay))
        return !Task.isCancelled
    }
}
