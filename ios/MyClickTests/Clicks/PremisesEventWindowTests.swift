import XCTest
@testable import MyClick

/// The event-window authoring logic (#427 / item 15): the pure validation that gates the create-time
/// "Create event" action and the inline "ends before it starts" guard, plus the never-blank default
/// start the picker opens on. The UI itself (DatePickers, the sheet) is exercised on device; this pins
/// the rules that decide whether a window is allowed and where the picker starts — the genuinely
/// unit-testable half.
final class PremisesEventWindowTests: XCTestCase {

    // MARK: - Window validation (end strictly after start)

    func test_window_isValid_whenEndAfterStart() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let end = start.addingTimeInterval(3600)
        XCTAssertTrue(PremisesEventControls.isWindowValid(start: start, end: end))
    }

    func test_window_isInvalid_whenEndBeforeStart() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let end = start.addingTimeInterval(-3600)
        XCTAssertFalse(PremisesEventControls.isWindowValid(start: start, end: end),
                       "a window that ends before it starts must be rejected (fail-closed)")
    }

    func test_window_isInvalid_whenEndEqualsStart() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertFalse(PremisesEventControls.isWindowValid(start: start, end: start),
                       "a zero-length window is rejected — the backend requires end strictly after start")
    }

    // MARK: - Default start (never-blank, tidy)

    func test_defaultStart_isOnTheHour_inTheFuture() {
        let cal = Calendar(identifier: .gregorian)
        // 14:37 -> default start should be the next top of the hour (15:00).
        let now = cal.date(from: DateComponents(year: 2026, month: 6, day: 24, hour: 14, minute: 37))!
        let start = EventWindowAuthoringSheet.defaultStart(now: now, calendar: cal)

        let comps = cal.dateComponents([.minute], from: start)
        XCTAssertEqual(comps.minute, 0, "the default start lands on a tidy top-of-the-hour")
        XCTAssertGreaterThan(start, now, "the default start is in the future, never in the past")
    }

    func test_defaultStart_pairedHourGivesAValidWindow() {
        let start = EventWindowAuthoringSheet.defaultStart()
        let end = start.addingTimeInterval(3600)   // the sheet's default end is +1h
        XCTAssertTrue(PremisesEventControls.isWindowValid(start: start, end: end),
                      "the picker opens on a window that already validates")
    }
}
