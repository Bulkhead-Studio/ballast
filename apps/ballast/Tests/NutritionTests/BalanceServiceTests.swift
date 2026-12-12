import Testing
@testable import Ballast

@Suite("BalanceService")
struct BalanceServiceTests {

    @Test("No balance needed when under target")
    func noBalanceUnderTarget() {
        let log = DailyLog(dateString: "2026-01-01")
        log.proteinPoints = 3
        log.carbPoints = 2
        log.fatPoints = 2

        let targets = DayTargets(protein: 7, carb: 3.5, fat: 3.5)
        let result = BalanceService.autoBalance(log: log, targets: targets)
        #expect(result == nil)
    }

    @Test("Balance fires when over calorie target")
    func balanceFiresOverTarget() {
        let log = DailyLog(dateString: "2026-01-01")
        log.proteinPoints = 7
        log.carbPoints = 5
        log.fatPoints = 3.5

        let targets = DayTargets(protein: 7, carb: 3.5, fat: 3.5)
        let result = BalanceService.autoBalance(log: log, targets: targets)
        #expect(result != nil)
        if let r = result {
            #expect(r.fatAdjustment < 0 || r.carbAdjustment < 0)
        }
    }

    @Test("Banner message is non-empty when balance fires")
    func bannerNonEmpty() {
        let log = DailyLog(dateString: "2026-01-01")
        log.proteinPoints = 7
        log.carbPoints = 6
        log.fatPoints = 3.5

        let targets = DayTargets(protein: 7, carb: 3.5, fat: 3.5)
        let result = BalanceService.autoBalance(log: log, targets: targets)
        if let r = result {
            #expect(!r.bannerMessage.isEmpty)
        }
    }
}
