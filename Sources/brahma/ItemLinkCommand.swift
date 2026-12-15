import ArgumentParser
import Foundation
import BrahmaCore

extension ItemsGroup {
    /// Plan X6a Task 2: `brahma items link <co> <KEY> regression-of|revert-of <TARGET>` (owner only). The target must be a landed
    /// item of the same company; `measure` counts the link in its escape or revert rate.
    struct Link: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "link",
            abstract: "Mark an item as fixing a regression of, or reverting, a landed item (owner only).",
            discussion: """
                regression-of: the item fixes a defect that landed with TARGET (an escaped defect in brahma measure). \
                revert-of: the item reverts TARGET. TARGET must have landed in the same company.

                EXAMPLES:
                  brahma items link acme ACME-12 regression-of ACME-7
                  brahma items link acme ACME-20 revert-of ACME-9
                """)

        @Argument(help: "Company name or slug.") var company: String
        @Argument(help: "Item key, e.g. ACME-12.") var key: String
        @Argument(help: ArgumentHelp("regression-of or revert-of.", valueName: "relation")) var relation: String
        @Argument(help: "The landed item's key, e.g. ACME-7.") var target: String

        func run() throws {
            let owner = try requireOwnerShell()
            guard let kind = ItemLinkKind(cliName: relation) else {
                throw fail("unknown relation '\(relation)'; use regression-of or revert-of")
            }
            let (store, _) = try openStore()
            let c = try resolveCompany(store, company)
            do {
                try store.linkItem(companyId: c.id, itemKey: key, kind: kind, targetKey: target, owner: owner)
            } catch let e as WorkError { throw fail(text: e.message) }
            print(safe("\(key.uppercased()) \(kind.cliName) \(target.uppercased())"))
        }
    }

    /// Fix round 1, should-fix 2: `brahma items unlink <co> <KEY> regression-of|revert-of <TARGET>` (owner only).
    struct Unlink: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "unlink",
            abstract: "Remove a regression-of or revert-of link between two items (owner only).",
            discussion: """
                EXAMPLES:
                  brahma items unlink acme ACME-12 regression-of ACME-7
                """)

        @Argument(help: "Company name or slug.") var company: String
        @Argument(help: "Item key, e.g. ACME-12.") var key: String
        @Argument(help: ArgumentHelp("regression-of or revert-of.", valueName: "relation")) var relation: String
        @Argument(help: "The linked item's key, e.g. ACME-7.") var target: String

        func run() throws {
            let owner = try requireOwnerShell()
            guard let kind = ItemLinkKind(cliName: relation) else {
                throw fail("unknown relation '\(relation)'; use regression-of or revert-of")
            }
            let (store, _) = try openStore()
            let c = try resolveCompany(store, company)
            do {
                try store.unlinkItem(companyId: c.id, itemKey: key, kind: kind, targetKey: target, owner: owner)
            } catch let e as WorkError { throw fail(text: e.message) }
            print(safe("\(key.uppercased()) no longer \(kind.cliName) \(target.uppercased())"))
        }
    }
}
