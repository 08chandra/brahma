import Foundation
import BrahmaCore

/// Plan G2 (spec §6.4): the Handbook's write path. An edit is checked against the stored values read in its own
/// transaction, never against a display gate (a write must use the values current when it is written); this file is in
/// `DisplayLint.writePathAllowlist`.
extension HandbookModel {
    /// Owner: saves the whole page as `edit` on `baseRevision`. A conflict (or any refusal) sets `error` to the Store's text,
    /// exactly, and returns false. The text is checked against the company's stored secret values (`app.secretVault`).
    public func save(edit: String, baseRevision: Int) async -> Bool {
        guard let path = selection else { return false }
        // Plan G10 (spec §6.7): a `[redacted …]` placeholder left in the edit (the redacted editor's, or one the owner typed)
        // is refused here, in the model: the stored value is never put back.
        let left = RedactedDraft.remaining(in: edit)
        if !left.isEmpty {
            error = await failure(RedactedDraft.refusal(left))
            return false
        }
        let (store, companyId, paths, vault) = (self.store, self.companyId, self.paths, self.secretVault)
        return await decide("save kb:\(path)") {
            let known: [(name: String, value: String)]
            do {
                known = try store.knownSecretValues(companyId: companyId, vault: vault)
            } catch {
                throw WorkError.invalid("Couldn't read the company's secrets to check this edit, so it was not saved: \(error)")
            }
            _ = try store.kbWrite(companyId: companyId, by: .owner, path: path, body: edit, baseRevision: baseRevision,
                              knownValues: known, paths: paths)
        }
    }
}
