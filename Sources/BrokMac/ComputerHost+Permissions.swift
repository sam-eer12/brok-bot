import AppKit
import Combine
import CoreServices
import Foundation
import BrokKit

/// What leaves the computer: files and text out, each through ApprovalGate, and files dropped in.
extension ComputerHost {
  // MARK: leaving the computer (ApprovalGate)

  /// Files out: the file is read from the computer into the Outbox (a private folder, 0600),
  /// checked as a task download is (type allowlist, first bytes, never anything that runs), and
  /// offered on a card. Keep copies it to Downloads with the downloaded-file mark; Decline
  /// deletes it. Follows the task's level; unattended at Manual its card is deferred.
  func sendFile(_ a: [String: Any], task id: String, computer: Computer, browser: BrowserModel) async throws -> [String: Any] {
    guard let path = a["path"] as? String, !path.isEmpty else { throw BrokError.invalid("path is required.") }
    let relay = browser.relayTask(id, browser.tasks[id])
    let scheduled = browser.isUnattended(task: id)
    let decision = try ApprovalDoor.answer(
      .init(.effect(.fileOut), browser.standing(task: id, else: RelayOrchestrator.standing(relay, present: !scheduled)), taskID: id),
      facts: .init(
        secureField: false, botCheck: false, pays: .no, covered: false, path: nil, hostKeyChanged: nil,
        runsAnything: false, ref: "")
    ).decision()
    guard let askRelay = relay ?? RelayOrchestrator.shared, let root else { throw BrokError.invalid(ActionAdmission.needsPerson) }
    let data: Data
    let rawName: String
    if computer.place == .macOS, let mac = computer.machine as? MacVirtualComputer {
      (rawName, data) = try await mac.fileOut(path)
    } else {
      let answer = try await shellLink(computer).call("file_out", ["path": path], timeout: 120)
      guard let base64 = answer["data"] as? String, let decoded = Data(base64Encoded: base64), let name = answer["name"] as? String
      else { throw BrokError.invalid("The computer sent no file.") }
      (rawName, data) = (name, decoded)
    }
    let name = SafeFileName.clean(rawName, fallback: "File")
    guard Int64(data.count) <= ComputerPolicy.fileOutLimit else {
      throw BrokError.invalid("\(name) is larger than \(Bytes.file(ComputerPolicy.fileOutLimit)), the most the Outbox takes.")
    }
    if let reason = TaskDownloadPolicy.refusal(name: name, mimeType: nil) { throw BrokError.invalid(reason) }
    if let reason = TaskDownloadPolicy.contentRefusal(name: name, head: data.prefix(4096), executable: false) {
      throw BrokError.invalid(reason)
    }
    let outbox = root.appendingPathComponent("outbox", isDirectory: true)
    let fm = FileManager.default
    try fm.createDirectory(at: outbox, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let staged = outbox.appendingPathComponent(UUID().uuidString + "." + TaskDownloadPolicy.fileExtension(name))
    try data.write(to: staged, options: .atomic)
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
    defer { try? fm.removeItem(at: staged) }
    let size = Bytes.file(Int64(data.count))
    // Listed in the assistant's Library while its card waits, and gone once it is answered.
    let offer = AssistantLibrary.shared.offered(name, size: size, owner: computer.id, thread: browser.threadID(forTask: id))
    defer { AssistantLibrary.shared.answered(offer) }
    // A task at Proactive keeps it with no card (ApprovalDoor.answer).
    let human: ApprovalGate.HumanAnswer = await decision == .auto ? .yes : askRelay.confirmAnswer(
      "Outbox: keep \(name) from Brok's computer?",
      "\(assistantName(computer.id)) offers \(name) (\(size)). \(ApprovalGate.askLine(.fileOut)) It is not opened; Keep puts it in Downloads marked as downloaded, Decline deletes it.",
      button: "Keep", thread: browser.threadID(forTask: id), effect: .fileOut)
    guard human == .yes else {
      throw BrokError.invalid(human == .no ? "The user declined keeping \(name). It was deleted from the Outbox." : ActionAdmission.needsPerson)
    }
    guard browser.tasks[id]?.finished == false else { throw BrokError.invalid("The task ended while awaiting approval") }
    let target = try Self.keep(staged, name: name)
    AssistantLibrary.shared.kept(target, owners: [computer.id])
    browser.agentTabs.relabelLast(task: id, tool: "computer_send_file", "Kept \(name) from Brok's computer in Downloads")
    return ["kept": target.lastPathComponent, "where": "the user's Downloads folder"]
  }
  /// The Keep of the Outbox card: a copy in Downloads under a free name (TaskShelf's), 0600,
  /// with the downloaded-file mark. A copy that cannot be marked is removed, never left unmarked.
  static func keep(_ staged: URL, name: String) throws -> URL {
    guard let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
      throw BrokError.invalid("The Downloads folder could not be found.")
    }
    let fm = FileManager.default
    guard let target = try TaskShelf.intoDownloads(name, in: downloads, { try fm.copyItem(at: staged, to: $0) }) else {
      throw BrokError.invalid("\(name) could not be kept: too many files share its name.")
    }
    do {
      try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
      try TaskShelf.quarantine(target)
    } catch {
      try? fm.removeItem(at: target)
      throw error
    }
    DownloadCenter.shared.kept(target)
    return target
  }

  /// Clipboard out: the card shows the exact text (redacted as every agent text is), and that
  /// shown text is what goes on the clipboard. Follows the task's level; unattended at Manual its
  /// card is deferred.
  func sendText(_ a: [String: Any], task id: String, computer: Computer, browser: BrowserModel) async throws -> [String: Any] {
    guard let sent = a["text"] as? String, !sent.isEmpty else { throw BrokError.invalid("text is required.") }
    // Line endings first, so every check below and the card see the text that is copied.
    let raw = ComputerPolicy.clipboardText(sent)
    // Bytes first: a few thousand characters can still be megabytes of stacked combining marks.
    guard raw.utf8.count <= ComputerPolicy.clipboardLimit * 4 else {
      throw BrokError.invalid("The text is too large to show on a card (over \(ComputerPolicy.clipboardLimit * 4) bytes). Nothing was copied.")
    }
    guard raw.count <= ComputerPolicy.clipboardLimit else {
      throw BrokError.invalid("The text is longer than \(ComputerPolicy.clipboardLimit) characters. Send less.")
    }
    let relay = browser.relayTask(id, browser.tasks[id])
    let decision = try ApprovalDoor.answer(
      .init(
        .effect(.clipboardOut),
        browser.standing(task: id, else: RelayOrchestrator.standing(relay, present: !browser.isUnattended(task: id))),
        taskID: id),
      facts: .init(
        secureField: false, botCheck: false, pays: .no, covered: false, path: nil, hostKeyChanged: nil,
        runsAnything: false, ref: "")
    ).decision()
    guard let askRelay = relay ?? RelayOrchestrator.shared else { throw BrokError.invalid(ActionAdmission.needsPerson) }
    let shown = AgentPrivacy.redact(raw)
    // Only what the card draws may be copied (ComputerPolicy.clipboardShowable).
    guard ComputerPolicy.clipboardShowable(shown) else {
      throw BrokError.invalid(
        "The text holds characters a card cannot show (control characters, or invisible formatting such as bidi or zero-width marks), so the user could not see exactly what would be copied. Nothing was copied.")
    }
    // The whole text in the card's open, scrolling box: nothing is copied that was not shown.
    // A task at Proactive copies it with no card; the checks above still hold.
    let human: ApprovalGate.HumanAnswer = await decision == .auto ? .yes : askRelay.confirmAnswer(
      "Copy text from Brok's computer to your clipboard?",
      ApprovalGate.askLine(.clipboardOut) + " \(shown.count) characters, shown below.",
      button: "Copy", thread: browser.threadID(forTask: id), more: shown, moreName: "the text", moreOpen: true,
      effect: .clipboardOut)
    guard human == .yes else {
      throw BrokError.invalid(human == .no ? "The user declined copying the text. Nothing was copied." : ActionAdmission.needsPerson)
    }
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(shown, forType: .string)
    return ["copied": shown.count, "note": "The text is on the user's clipboard."]
  }

  /// Files in: the person dropped a file on the computer's view. The drag is theirs, and the
  /// card confirms it below Allow all; the file is checked like a download and lands on
  /// the computer's desktop. Never from an agent.
  func dropFile(_ url: URL, into computer: Computer) async {
    guard let relay = RelayOrchestrator.shared else { return }
    let name = SafeFileName.clean(url.lastPathComponent, fallback: "File")
    do {
      let decision = try ApprovalDoor.answer(
        .init(.effect(.fileIn), relay.standing(present: true)),
        facts: .init(
          secureField: false, botCheck: false, pays: .no, covered: false, path: nil, hostKeyChanged: nil,
          runsAnything: false, ref: "")
      ).decision()
      if let reason = TaskDownloadPolicy.refusal(name: name, mimeType: nil) { throw BrokError.invalid(reason) }
      guard let data = SafeFileRead.regularFile(url.path, limit: Int(ComputerPolicy.fileOutLimit) + 1),
        Int64(data.count) <= ComputerPolicy.fileOutLimit
      else { throw BrokError.invalid("\(name) could not be read, or is larger than \(Bytes.file(ComputerPolicy.fileOutLimit)).") }
      if let reason = TaskDownloadPolicy.contentRefusal(name: name, head: data.prefix(4096), executable: false) {
        throw BrokError.invalid(reason)
      }
      let human: ApprovalGate.HumanAnswer = await decision == .auto ? .yes : relay.confirmAnswer(
        "Put \(name) into Brok's computer?",
        "\(ApprovalGate.askLine(.fileIn)) \(name) (\(Bytes.file(Int64(data.count)))) lands on the computer's desktop, where \(assistantName(computer.id)) can read it.",
        button: "Put in", thread: computer.holder.flatMap { browser?.threadID(forTask: $0) } ?? relay.threadID, effect: .fileIn)
      guard human == .yes else { return }
      try await ensureRunning(computer)
      let answer = try await computer.helper.call("file_in", ["name": name, "data": data.base64EncodedString()], timeout: 120)
      notice = "Put \(name) into Brok's computer at \(answer["path"] as? String ?? "its desktop")."
      computer.personSteps.append("put the file \(name) on the desktop")
      if let task = computer.holder { browser?.agentTabs.note(AgentStep(tool: "computer_file_in", label: "You put \(name) into Brok's computer"), task: task) }
    } catch { notice = AgentPrivacy.redact(error.localizedDescription) }
  }
}
