import Foundation
import Testing

/// What a lane did with the local copy, said in its log; a lane that left the store out cannot
/// pass for one that ran it.
@Suite struct SQLiteLaneTests {
    @Test func theLaneSaysWhetherTheStoreWasBuiltWithSQLiteAndFailsInCIWhenItWasNot() {
        #if HAS_SQLITE
        print("SailLocalCopy: the store was built with SQLite and its tests ran")
        #else
        print("SailLocalCopy: the store was LEFT OUT because /usr/include/sqlite3.h is missing, and its tests did not run")
        if ProcessInfo.processInfo.environment["CI"] != nil {
            Issue.record("CI is set and SQLite's header is missing: install libsqlite3-dev, the store's tests must run here")
        }
        #endif
    }
}
