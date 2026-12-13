@testable import BrahmaAppModel

/// G12b (Map): tests name map ids (agents, nodes, vacancies, meetings) by their text; production code cannot build an
/// `EntityID` from a literal.
extension EntityID: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self.init(value) }
}
