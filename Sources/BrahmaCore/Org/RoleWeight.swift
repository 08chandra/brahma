import Foundation

/// Tie-break weight among a company's ready agents: leadership first. Reads the built-in role catalog.
public func roleWeight(_ role: String) -> Int { PackCatalog.builtin.roleWeight(role) }
