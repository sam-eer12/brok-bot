import Darwin
import Foundation

/// Minimal process-group supervisor (`brok-process-host`): creates a dedicated POSIX
/// process group (`setpgid(0, 0)`) and execs the requested child CLI binary so `StopLadder`
/// can terminate the entire tree (CLI + child MCP servers) reliably.
let args = Array(CommandLine.arguments.dropFirst())
guard let executable = args.first, !executable.isEmpty else {
  let msg = "Usage: brok-process-host <executable> [args...]\n"
  FileHandle.standardError.write(Data(msg.utf8))
  exit(64)
}

if setpgid(0, 0) != 0 {
  perror("brok-process-host: setpgid")
  exit(1)
}

var cArgs: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
cArgs.append(nil)

execvp(executable, &cArgs)
perror("brok-process-host: execvp")
for ptr in cArgs {
  free(ptr)
}
exit(127)
