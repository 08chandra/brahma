import Testing
import Foundation
@testable import BrahmaAppModel

@Suite(.scratch) struct AppSheetTests {
    @Test func existingCasesKeepTheirIds() {
        #expect(AppSheet.newCompany.id.raw == "newCompany")
        #expect(AppSheet.hire.id.raw == "hire")
        #expect(AppSheet.newItem.id.raw == "newItem")
    }

    @Test func vacancySheetIds() {
        #expect(AppSheet.vacancy(managerHandle: nil).id.raw == "vacancy:board")
        #expect(AppSheet.vacancy(managerHandle: "cto").id.raw == "vacancy:cto")
        #expect(AppSheet.fillVacancy(handle: "eng-4").id.raw == "fill:eng-4")
        let all: Set<AppSheet> = [.newCompany, .hire, .newItem, .vacancy(managerHandle: nil), .vacancy(managerHandle: "cto"),
                                  .fillVacancy(handle: "eng-4")]
        #expect(Set(all.map(\.id)).count == all.count)
    }

    @Test func sendableAndSelectTarget() {
        let sheet = AppSheet.fillVacancy(handle: "eng-4")
        let read: @Sendable () -> String = { sheet.id.raw }
        #expect(read() == "fill:eng-4")
        #expect(SelectTarget("new-item") == .sheet(.newItem))
        #expect(SelectTarget("hire") == .sheet(.hire))
        #expect(SelectTarget("new-company") == .sheet(.newCompany))
        #expect(SelectTarget("replay-export:week") == .sheet(.replayExportWeek))
        #expect(SelectTarget("replay-export:acme-1") == .sheet(.replayExport(itemKey: "ACME-1")))
    }
}
