import Testing
@testable import ZeusDesktop

@Suite struct SaveNameFieldTests {
    @Test(arguments: [
        ("reconciliation.csv", "reconciliation.csvance" as String?, true),
        ("reconciliation.csv", "reconciliation.csv", false),
        ("reconciliation.csv", nil, false),
        ("/Users/me/out/report.csv", "report", false),
        ("report.csv", "report.csv.bak", false), ("report.csv", "report.csv-old", false), ("report.csv", "report.csv Variance", true),
        (".csv", "report.csv", false), ("b", "ab", false), ("b", "bc", false), ("report.csv", "Invoice Variance", false),
        ("", "October 2026 Invoice Variance", false),
    ])
    func onlyAnotherNameIsTypedAgain(typed: String, shown: String?, expected: Bool) {
        #expect(SaveNameField.needsRetyping(typed: typed, shown: shown) == expected)
    }
}
