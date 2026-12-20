import Foundation

/// What the app asks the bundled `brahma` to store or remove, on its standard input only (`brahma secret handoff`, not in the
/// help): an item `brahma` stores is the engine's from the start, and an item the app stores makes macOS ask for it.
///
/// The app's `Store` functions do the rest as before (the checks, the row, the undo), so no database is opened here: the app
/// may be inside a write of its own. What is checked here is what the command line checks without one.
package struct SecretHandoff: Codable, Sendable {
    package enum Operation: String, Codable, Sendable { case set, delete }

    package var operation: Operation
    /// A company's id, or `OwnerCredential.scope`.
    package var scope: String
    package var name: String
    package var value: String?

    package static let arguments = ["secret", "handoff"]
    /// The largest request, encoded.
    package static let maxBytes = 1 << 20

    package init(_ operation: Operation, scope: String, name: String, value: String? = nil) {
        self.operation = operation; self.scope = scope; self.name = name; self.value = value
    }

    package func encoded() throws -> Data {
        let data = try JSONEncoder().encode(self)
        guard data.count <= Self.maxBytes else { throw SecretError.vaultFailed("the value is too large to store as a secret") }
        return data
    }

    package static func read(from handle: FileHandle) throws -> SecretHandoff {
        var data = Data()
        while data.count <= maxBytes, let more = try handle.read(upToCount: maxBytes + 1 - data.count), !more.isEmpty { data += more }
        guard data.count <= maxBytes else { throw SecretError.vaultFailed("the request is too large") }
        do { return try JSONDecoder().decode(SecretHandoff.self, from: data) } catch {
            // Not the decoder's own words: they can quote what they could not read.
            throw SecretError.vaultFailed("the request could not be read")
        }
    }

    package func perform(vault: any SecretVault) throws {
        if scope == OwnerCredential.scope {
            guard OwnerCredential.all.contains(name) else { throw SecretError.invalidName }
        } else {
            let id = Array(scope.utf8)
            guard (1...64).contains(id.count), id.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A)
                || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x2D }) else { throw SecretError.unknownCompany }
            guard SecretName.isValid(name) else { throw SecretError.invalidName }
            if operation == .set, !Provider.isKeyName(name), ChildEnvironment.isReserved(name) { throw SecretError.reservedName }
        }
        switch operation {
        case .set:
            guard let value, !value.isEmpty else { throw SecretError.emptyValue }
            try vault.set(companyId: scope, name: name, value: value)
        case .delete:
            try vault.delete(companyId: scope, name: name)
        }
    }
}
