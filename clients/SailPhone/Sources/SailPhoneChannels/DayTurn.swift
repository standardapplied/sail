import Foundation
import SwiftUI

/// A screen whose words of times say the day ("tomorrow at 08:30", "yesterday at 12:00") works them out when the store changes, so
/// past midnight they would say yesterday's: the screen holds the day it said them on, reads it in its body, and the day is moved on
/// at the next midnight by one wait for the whole screen (never a timer a row), and as the app comes to the front again, where that
/// wait could not run.
struct DayTurn: ViewModifier {
    @Binding var day: Date
    let calendar: Calendar
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .task(id: day) {
                let next = Self.day(after: day, calendar: calendar)
                while Date() < next, !Task.isCancelled { try? await Task.sleep(for: .seconds(next.timeIntervalSinceNow)) }
                if !Task.isCancelled { day = next }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { day = calendar.startOfDay(for: Date()) }
            }
    }

    /// The start of the day after `day`'s, by `calendar`: its first moment where its midnight is skipped by a change of the clocks.
    static func day(after day: Date, calendar: Calendar) -> Date {
        calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day)).map(calendar.startOfDay(for:)) ?? day.addingTimeInterval(86_400)
    }

    /// Today's start by `calendar`: what a screen's day begins as.
    static func today(_ calendar: Calendar = .autoupdatingCurrent) -> Date {
        calendar.startOfDay(for: Date())
    }
}

extension View {
    /// Moves `day` on as the day turns (``DayTurn``); the screen reads `day` in its body to be drawn again by it.
    func turnsWithTheDay(_ day: Binding<Date>, calendar: Calendar = .autoupdatingCurrent) -> some View {
        modifier(DayTurn(day: day, calendar: calendar))
    }
}
