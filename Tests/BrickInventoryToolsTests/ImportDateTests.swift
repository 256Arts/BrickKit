import BrickCore
import Foundation
import Testing
@testable import BrickInventoryTools

@Suite struct ImportDateTests {
    private func utc(_ text: String) throws -> Date {
        try Date(text, strategy: .iso8601)
    }

    @Test func storeTimesFollowEasternDaylightSaving() throws {
        // EST (UTC−5) in winter, EDT (UTC−4) in summer.
        #expect(ESTDate.parse("3/5/2024 2:30:00 PM") == (try utc("2024-03-05T19:30:00Z")))
        #expect(ESTDate.parse("5/16/2021 12:19:00 PM") == (try utc("2021-05-16T16:19:00Z")))
        #expect(ESTDate.parse("7/4/2025 12:00:00 AM") == (try utc("2025-07-04T04:00:00Z")))
    }

    @Test func storeTimesAcrossTheChangeovers() throws {
        // 2026: EDT starts Mar 8 at 2:00, ends Nov 1 at 2:00.
        #expect(ESTDate.parse("3/8/2026 1:59:59 AM") == (try utc("2026-03-08T06:59:59Z")))
        #expect(ESTDate.parse("3/8/2026 3:00:00 AM") == (try utc("2026-03-08T07:00:00Z")))
        #expect(ESTDate.parse("10/31/2026 11:59:59 AM") == (try utc("2026-10-31T15:59:59Z")))
        #expect(ESTDate.parse("11/2/2026 3:04:05 PM") == (try utc("2026-11-02T20:04:05Z")))
    }

    @Test func bareDaysAreMidnightInNewYork() throws {
        #expect(ESTDate.parse("12/31/2023") == (try utc("2023-12-31T05:00:00Z")))
        #expect(ESTDate.parse("7/5/2025") == (try utc("2025-07-05T04:00:00Z")))
        // The day survives in New York's calendar, wherever the reader is.
        var newYork = Calendar(identifier: .gregorian)
        newYork.timeZone = ESTDate.timeZone
        let day = try #require(ESTDate.parse(" 11/29/2020 "))
        #expect(newYork.dateComponents([.year, .month, .day, .hour], from: day)
            == DateComponents(year: 2020, month: 11, day: 29, hour: 0))
    }

    @Test func rejectsOtherText() {
        #expect(ESTDate.parse("") == nil)
        #expect(ESTDate.parse("2024-03-05") == nil)
        #expect(ESTDate.parse("13/40/2024") == nil)
    }

    @Test func storeImportUsesEasternTime() throws {
        let xml = Data("""
            <INVENTORY><ITEM><ITEMID>3001</ITEMID><DATEADDED>6/1/2024 9:15:00 AM</DATEADDED>\
            <DATELASTSOLD>1/2/2024</DATELASTSOLD></ITEM></INVENTORY>
            """.utf8)
        let lot = try #require(BrickLink.importXML(xml, source: .store, catalog: nil).lots.first)
        #expect(lot.dateAdded == (try utc("2024-06-01T13:15:00Z")))
        #expect(lot.dateLastSold == (try utc("2024-01-02T05:00:00Z")))
    }
}
