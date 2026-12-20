import ArgumentParser
import Foundation
import BrahmaCore
import BrahmaKeychain

struct OwnerGroup: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "owner", abstract: "Owner key management.", subcommands: [Init.self])

    struct Init: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "init",
            abstract: "Create the owner key that owner commands require (interactive terminal only).",
            discussion: "Whenever a key hash is stored, init (and --rotate) need the current key file to be valid.")

        @Flag(help: "Replace an existing owner key.") var rotate = false

        func run() throws {
            if ProcessInfo.processInfo.environment["BRAHMA_AGENT_ID"] != nil {
                throw fail("owner commands can't run inside an agent turn")
            }
            guard isatty(0) == 1, isatty(1) == 1 else {
                FileHandle.standardError.write(Data("brahma owner init must be run in an interactive terminal\n".utf8))
                throw ExitCode.failure
            }
            // By ancestry and every variable of a turn too: an agent's shell can unset one variable and fake a terminal, and the
            // read below may put a question of macOS's on the owner's screen.
            try refuseInsideAgentTurn()
            let paths = BrahmaPaths.fromEnvironment()
            // Plan S step 0 fix round 1: the owner key is never written into a source tree.
            do { try SourceTreeGuard.check(paths: paths) } catch { throw fail("\(error)") }
            let store = try ownerKeyStore(for: paths)
            // An earlier build's record is read once, here, with the owner at the terminal, and stored again in this build's form.
            let migrated: Bool
            do { migrated = try store.migrateAsOwner(for: paths) } catch {
                throw fail("the owner key's Keychain record could not be read or stored again: \(error). Run brahma owner init again and "
                    + "choose Allow, or replace the key from the Brahma app")
            }
            if migrated, !rotate, OwnerKey.verify(paths: paths, store: store) {
                print("the owner key at \(OwnerKey.url(paths: paths).path) is unchanged; its Keychain record is now one the engine reads without asking")
                return
            }
            do {
                try OwnerKey.initForCLI(paths: paths, store: store, rotate: rotate)
            } catch OwnerKeyError.proofRequired {
                // Re-keying needs proof of the current key, even if owner.key was deleted. Without it, only the
                // Mac app (user presence) can replace the key.
                throw fail("can't create or rotate the owner key without a valid current key; replace it from the Brahma app")
            } catch OwnerKeyError.alreadyExists {
                throw fail("an owner key already exists at \(OwnerKey.url(paths: paths).path); use --rotate to replace it")
            } catch {
                throw fail("could not create the owner key: \(error)")
            }
            print("owner key created at \(OwnerKey.url(paths: paths).path)")
        }
    }
}
