import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O Task O11 (spec §6.5, §8): `brahma approvals <company> [--json]`, owner shell only, its text golden-pinned.
@Suite(.scratch) struct ApprovalsCommandTests {
    static func home() throws -> OwnerTestHome {
        let owner = try OwnerTestHome()
        let made = try planOBrahma(["company", "create", "Acme", "--goal", "g", "--agents", "0"], home: owner.url)
        try #require(made.status == 0, "\(made.stderr)")
        return owner
    }

    @Test func refusedOutsideTheOwnerShell() throws {
        let owner = try Self.home()
        let r = try planOBrahma(["approvals", "Acme"], home: owner.url, env: ["BRAHMA_AGENT_ID": "a1"])
        #expect(r.status != 0)
        #expect(r.stderr.contains("owner commands can't run inside an agent turn"), "\(r.stderr)")
        #expect(r.stdout.isEmpty)
    }

    @Test func textIsGolden() throws {
        let owner = try Self.home()
        let r = try planOBrahma(["approvals", "Acme"], home: owner.url)
        #expect(r.status == 0, "\(r.stderr)")
        #expect(r.stdout == Self.golden, "\(r.stdout)")
    }

    @Test func jsonDecodes() throws {
        let owner = try Self.home()
        let r = try planOBrahma(["approvals", "Acme", "--json"], home: owner.url)
        #expect(r.status == 0, "\(r.stderr)")
        let page = try JSONDecoder().decode(ApprovalPage.self, from: Data(r.stdout.utf8))
        #expect(page.setting.preset == .important)
        #expect(page.limits.tiers.count == 3)
    }

    @Test func jsonIsGolden() throws {
        let owner = try Self.home()
        let r = try planOBrahma(["approvals", "Acme", "--json"], home: owner.url)
        #expect(r.status == 0, "\(r.stderr)")
        #expect(r.stdout == Self.jsonGolden, "\(r.stdout)")
    }

    static let jsonGolden = #"""
        {"alwaysYours":{"categories":[{"category":"money","plain":"Anything that spends money"},{"category":"outbound","plain":"Anything sent outside the company"},{"category":"termination","plain":"Letting an agent go"},{"category":"prompt-change","plain":"Changes to agents' instructions"},{"category":"contracts","plain":"Contracts"},{"category":"pricing","plain":"Pricing"},{"category":"legal","plain":"Legal matters"},{"category":"press","plain":"Press and public statements"},{"category":"exec-staffing","plain":"Hiring or changing leads"},{"category":"permissions","plain":"Permissions"},{"category":"connectors","plain":"Connecting outside services"},{"category":"stage","plain":"Changing the company's stage"},{"category":"data-deletion","plain":"Deleting data"},{"category":"engine-code","plain":"Changes to Brahma's own code"}],"goalChanging":"Any decision that changes the company's goal.","kinds":["request","grant","deploy","humanTask","outbox","spend","staffing","stage","role","extension","prAction","next","info","engineAlert"],"outsideContent":"An ask that came from outside content always waits for you; an agent approver only adds its note.","supersedes":"An ask that replaces one you decided, or are still deciding, always comes back to you."},"limits":{"grantsNeverSpend":"Grants open access; they never allow spending.","tiers":[{"maxCostLE":3,"maxTokens":300000,"maxTurns":6,"tier":"s"},{"maxCostLE":10,"maxTokens":1000000,"maxTurns":15,"tier":"m"},{"maxCostLE":40,"maxTokens":3000000,"maxTurns":30,"tier":"l"}],"ultraShare":0.15,"weeklyShare":0.7},"matrix":[{"cells":[{"preset":"everything","role":"approve"},{"preset":"important","role":"approve"},{"preset":"auto","role":"fyi"}],"kind":"prd","risk":"low"},{"cells":[{"preset":"everything","role":"approve"},{"preset":"important","role":"approve"},{"preset":"auto","role":"fyi"}],"kind":"prd","risk":"medium"},{"cells":[{"preset":"everything","role":"approve"},{"preset":"important","role":"approve"},{"preset":"auto","role":"fyi"}],"kind":"prd","risk":"high"},{"cells":[{"preset":"everything","role":"approve"},{"preset":"important","role":"approve"},{"preset":"auto","role":"fyi"}],"kind":"architecture","risk":"low"},{"cells":[{"preset":"everything","role":"approve"},{"preset":"important","role":"approve"},{"preset":"auto","role":"fyi"}],"kind":"architecture","risk":"medium"},{"cells":[{"preset":"everything","role":"approve"},{"preset":"important","role":"approve"},{"preset":"auto","role":"fyi"}],"kind":"architecture","risk":"high"},{"cells":[{"preset":"everything","role":"approve"},{"preset":"important","role":"fyi"},{"preset":"auto","role":"fyi"}],"kind":"sprintPlan","risk":"low"},{"cells":[{"preset":"everything","role":"approve"},{"preset":"important","role":"fyi"},{"preset":"auto","role":"fyi"}],"kind":"sprintPlan","risk":"medium"},{"cells":[{"preset":"everything","role":"approve"},{"preset":"important","role":"fyi"},{"preset":"auto","role":"fyi"}],"kind":"sprintPlan","risk":"high"},{"cells":[{"preset":"everything","role":"approve"},{"preset":"important","role":"approve"},{"preset":"auto","role":"fyi"}],"kind":"release","risk":"low"},{"cells":[{"preset":"everything","role":"approve"},{"preset":"important","role":"approve"},{"preset":"auto","role":"fyi"}],"kind":"release","risk":"medium"},{"cells":[{"preset":"everything","role":"approve"},{"preset":"important","role":"approve"},{"preset":"auto","role":"fyi"}],"kind":"release","risk":"high"},{"cells":[{"preset":"everything","role":"approve"},{"preset":"important","role":"fyi"},{"preset":"auto","role":"fyi"}],"kind":"other","risk":"low"},{"cells":[{"preset":"everything","role":"approve"},{"preset":"important","role":"fyi"},{"preset":"auto","role":"fyi"}],"kind":"other","risk":"medium"},{"cells":[{"preset":"everything","role":"approve"},{"preset":"important","role":"approve"},{"preset":"auto","role":"fyi"}],"kind":"other","risk":"high"},{"cells":[{"preset":"everything","role":"approve"},{"preset":"important","role":"fyi"},{"preset":"auto","role":"fyi"}],"kind":"boost","risk":"low"},{"cells":[{"preset":"everything","role":"approve"},{"preset":"important","role":"fyi"},{"preset":"auto","role":"fyi"}],"kind":"boost","risk":"medium"},{"cells":[{"preset":"everything","role":"approve"},{"preset":"important","role":"approve"},{"preset":"auto","role":"fyi"}],"kind":"boost","risk":"high"}],"setting":{"meaning":"You decide Idea / PRD, Architecture and Release at any risk, and Decision and Mode boost when high-risk; you're told about the rest.","preset":"important","title":"Ask me what matters"},"standing":{"grants":[],"presets":[{"meaning":"Engineers may read well-known documentation sites without asking.","on":false,"preset":"readonly-web-engineers"},{"meaning":"Under Auto, low-risk web reads are approved for the asking agent until the sprint ends.","on":false,"preset":"auto-low-risk"}]}}

        """#

    static let golden = """
        Your setting: Ask me what matters
          You decide Idea / PRD, Architecture and Release at any risk, and Decision and Mode boost when high-risk; you're told about the rest.
          Change it: brahma company autonomy <company> everything|important|auto

        Always yours, whatever the setting:
          Request
          Grant
          Deploy
          Human task
          Outbox
          Spend
          Staffing
          Stage
          Role
          Extension
          GitHub action
          Next task
          Question
          Engine alert
          Anything that spends money
          Anything sent outside the company
          Letting an agent go
          Changes to agents' instructions
          Contracts
          Pricing
          Legal matters
          Press and public statements
          Hiring or changing leads
          Permissions
          Connecting outside services
          Changing the company's stage
          Deleting data
          Changes to Brahma's own code
          Any decision that changes the company's goal.
          An ask that replaces one you decided, or are still deciding, always comes back to you.
          An ask that came from outside content always waits for you; an agent approver only adds its note.

        Depends on your setting (Ask me everything | [Ask me what matters] | Auto):
          Idea / PRD, low risk: You decide | You decide | You're told
          Idea / PRD, medium risk: You decide | You decide | You're told
          Idea / PRD, high risk: You decide | You decide | You're told
          Architecture, low risk: You decide | You decide | You're told
          Architecture, medium risk: You decide | You decide | You're told
          Architecture, high risk: You decide | You decide | You're told
          Sprint plan, low risk: You decide | You're told | You're told
          Sprint plan, medium risk: You decide | You're told | You're told
          Sprint plan, high risk: You decide | You're told | You're told
          Release, low risk: You decide | You decide | You're told
          Release, medium risk: You decide | You decide | You're told
          Release, high risk: You decide | You decide | You're told
          Decision, low risk: You decide | You're told | You're told
          Decision, medium risk: You decide | You're told | You're told
          Decision, high risk: You decide | You decide | You're told
          Mode boost, low risk: You decide | You're told | You're told
          Mode boost, medium risk: You decide | You're told | You're told
          Mode boost, high risk: You decide | You decide | You're told

        Standing permissions:
          readonly-web-engineers (off): Engineers may read well-known documentation sites without asking.
          auto-low-risk (off): Under Auto, low-risk web reads are approved for the asking agent until the sprint ends.
          No active grants.

        Spending limits the engine enforces:
          S items: 6 turns, 300k tokens, $3.00 LE
          M items: 15 turns, 1000k tokens, $10.00 LE
          L items: 30 turns, 3000k tokens, $40.00 LE
          Ultra runs: up to 15% of the company's weekly share
          This company's weekly share: 70% of the allowance
          Grants open access; they never allow spending.

        """
}
