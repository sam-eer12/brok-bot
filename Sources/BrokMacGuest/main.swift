import BrokCore
import Foundation

/// Guest helper daemon (`brok-mac-guest`) running inside a virtual macOS guest
/// to execute commands from the Brok Bot host over stdio JSON.
if CommandLine.arguments.contains("--check") {
  print("brok-mac-guest: ready")
  exit(0)
}

while let line = readLine(strippingNewline: true) {
  guard !line.isEmpty,
        let data = line.data(using: .utf8),
        let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  else { continue }

  let executable = (req["executable"] as? String) ?? "/bin/echo"
  let args = (req["arguments"] as? [String]) ?? []

  let proc = Process()
  proc.executableURL = URL(fileURLWithPath: executable)
  proc.arguments = args
  let stdout = Pipe()
  let stderr = Pipe()
  proc.standardOutput = stdout
  proc.standardError = stderr

  var response: [String: Any]
  do {
    try proc.run()
    proc.waitUntilExit()
    let out = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let err = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    response = [
      "ok": proc.terminationStatus == 0,
      "exitCode": proc.terminationStatus,
      "stdout": out,
      "stderr": err,
    ]
  } catch {
    response = ["ok": false, "error": error.localizedDescription]
  }

  if let respData = try? JSONSerialization.data(withJSONObject: response) {
    FileHandle.standardOutput.write(respData)
    FileHandle.standardOutput.write(Data([0x0A]))
  }
}
