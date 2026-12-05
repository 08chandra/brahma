import BrahmaSafety

// `brahma-helper` (Plan S Task S8, spec §6.4): the sandboxed executor of the engine's operations on agent-controlled data.
// It links the safety kernel alone (no Store, no GRDB, no engine code), runs one op per process under the Seatbelt policy
// the engine decided (`brahma-helper <op>`, request on stdin, one response on stdout) and answers `--protocol`.
HelperServer.main()
