import BrahmaSafety
import Foundation

// `brahma-helper` (Plan S Task S8, spec §6.4): the sandboxed executor of the engine's operations on agent-controlled data.
// It links the safety kernel alone (no Store, no GRDB, no engine code), runs one op per process under the Seatbelt policy
// the engine decided (`brahma-helper <op>`, request on stdin, one response on stdout) and answers `--protocol`.
// No source-tree guard here (Plan S step 0 fix round 1): it never resolves BRAHMA_HOME or BRAHMA_WORKSPACES and acts only on
// the places the engine named and verified in the request, under a policy that denies everything else.
// Two more modes, for the sandbox canary only (`ProcessProbe`): its target process, and the probe that tries to inspect it.
if let status = ProcessProbe.run(CommandLine.arguments) { exit(status) }
HelperServer.main()
