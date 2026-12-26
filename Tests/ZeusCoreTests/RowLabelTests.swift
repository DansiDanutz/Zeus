import CoreGraphics
import Foundation
import Testing
@testable import ZeusDesktop

@Suite("Switches without a name take the text beside them")
struct RowLabelTests {
    // The places Reminders uses in its detail panel.
    private let texts = [
        RowLabel.Text(value: "Date", frame: CGRect(x: 2094, y: 176, width: 28, height: 16)),
        RowLabel.Text(value: "Today", frame: CGRect(x: 2094, y: 194, width: 200, height: 14)),
        RowLabel.Text(value: "Time", frame: CGRect(x: 2094, y: 237, width: 170, height: 16)),
        RowLabel.Text(value: "13:00", frame: CGRect(x: 2094, y: 247, width: 200, height: 14)),
    ]
    private let dateSwitch = CGRect(x: 2305, y: 175, width: 36, height: 18)
    private let timeSwitch = CGRect(x: 2305, y: 228, width: 36, height: 18)

    @Test func aSwitchIsNamedByItsRow() {
        #expect(RowLabel.name(for: dateSwitch, among: texts) == "Date")
        #expect(RowLabel.name(for: timeSwitch, among: texts) == "Time")
    }

    @Test func aControlAloneStaysWithoutAName() {
        #expect(RowLabel.name(for: CGRect(x: 2305, y: 500, width: 36, height: 18), among: texts).isEmpty)
        #expect(RowLabel.name(for: CGRect(x: 10, y: 175, width: 36, height: 18), among: texts).isEmpty)
    }

    @Test func aDateFieldIsNamedByTheSwitchAboveIt() {
        let field = CGRect(x: 2280, y: 284, width: 60, height: 20)
        #expect(RowLabel.dateFieldName(for: field, among: texts, switches: [dateSwitch, timeSwitch]) == "Time")
        #expect(RowLabel.dateFieldName(for: field, among: texts, switches: []).isEmpty)
    }

    @Test func aDateIsShownInLocalTime() throws {
        let zone = try #require(TimeZone(identifier: "Europe/Bucharest"))
        #expect(RowLabel.shown(Date(timeIntervalSince1970: 1_798_282_800), timeZone: zone) == "2026-12-26 13:00:00")
    }
}
