import AppKit
import Combine
import CoreServices
import Foundation
import BrokKit

/// The `computer_*` tools: the call, the one-task lease, and each tool's step.
extension ComputerHost {
  // MARK: the tools

  /// A `computer_*` call from BrowserModel.perform: the switch, the task's assistant and its places, its
  /// turn (one call per computer at a time, helper paths too), then in that turn the one-task lease, who has
  /// control, StepGuard and the helper. No card for steps inside; the two that leave go through ApprovalGate below.
  func call(_ name: String, _ a: [String: Any], task id: String, browser: BrowserModel) async throws -> [String: Any] {
    guard ComputerPolicy.isEnabled() else { throw BrokError.invalid(ComputerPolicy.offMessage) }
    // The person's own tasks act for no assistant, and a hand-off whose record is gone fails closed.
    guard let found = browser.taskAssistant(id), found.open else { throw BrokError.invalid(ComputerPolicy.notAssistant) }
    guard hub?.runs.last(where: { $0.taskID == id })?.spec.speaksFirstElsewhere != true else {
      throw BrokError.invalid("An assistant speaking first answers in words only, so it cannot use Brok's computer.")
    }
    let profile = found.profile
    let threadID = browser.threadID(forTask: id) ?? hub?.runs.last(where: { $0.taskID == id })?.spec.threadID
    let readPersonal = browser.readPersonal(task: id)
    if let threadID, let selected = DeviceHost.shared.selectedRemoteDevice(for: threadID, assistantID: profile.id) {
      guard !readPersonal else { throw BrokError.invalid(Connections.personalReadComputerRefusal) }
      if let refusal = browser.assistantRefusal(.computer, taskID: id) { throw BrokError.invalid(refusal) }
      if name == "computer_run" {
        guard let command = a["command"] as? String, !command.trimmingCharacters(in: .whitespaces).isEmpty else {
          throw BrokError.invalid("command is required.")
        }
        if let detach = a["detach"] as? Bool, detach {
          throw BrokError.invalid("\(selected.name) does not support detached background jobs via computer_run. Run commands directly or use device_exec.")
        }
        // Direct SSH execution ("Control directly") touches the person's remote host OS directly:
        // enforce unattended-access restrictions and ApprovalDoor standing before executing.
        if selected.transport == .shell && selected.providerID != "ssh-container" {
          if browser.isUnattended(task: id), !browser.allowsAll(task: id) {
            throw BrokError.invalid("Direct SSH commands on \(selected.name) require someone present unless Allow all is enabled.")
          }
          let standing = browser.standing(task: id, else: RelayOrchestrator.shared?.standing ?? .noChat(present: true))
          let answer = ApprovalDoor.answer(
            .init(.effect(.change), standing),
            facts: .init(
              secureField: false, botCheck: false, pays: .no, covered: false, path: nil,
              hostKeyChanged: nil, runsAnything: true, ref: ""
            )
          )
          if try answer.decision() != .auto {
            guard let relay = RelayOrchestrator.shared else {
              throw BrokError.invalid(ActionAdmission.needsPerson)
            }
            let human = await relay.confirmAnswer(
              "Run command on \(selected.name)?",
              "This runs directly on \(selected.name).",
              button: "Run",
              decline: "Don't run",
              thread: threadID,
              more: command,
              moreName: "the command",
              moreOpen: true,
              effect: .change
            )
            relay.note("Command on \(selected.name)", human == .yes ? .allowed : .declined)
            guard human == .yes else {
              throw BrokError.invalid(human == .no ? ActionAdmission.declined : ActionAdmission.needsPerson)
            }
          }
        }
        let result = try await DeviceHost.shared.exec(device: selected, command: command)
        let combined = result.stderr.isEmpty ? result.stdout : (result.stdout.isEmpty ? result.stderr : result.stdout + "\n" + result.stderr)
        let fenced = PageFence.fence(UntrustedText.escape(UntrustedText.capped(AgentPrivacy.redact(combined))))
        return [
          "output": fenced,
          "code": result.exitCode,
          "cut": false,
          "device": selected.name,
          "device_id": selected.id,
          "untrusted": true,
        ]
      }
      throw BrokError.invalid("\(selected.name) is an active remote device (\(selected.transport.rawValue)) without a desktop screen. Use computer_run or device_exec to run commands on it, or switch devices.")
    }
    let computer = computer(for: profile.id)
    if computer.place == .macOS, !MacComputerPolicy.tools.contains(name) {
      throw BrokError.invalid(MacComputerPolicy.unsupportedTool)
    }
    // A chat that read the person's mail, messages, Mac apps or connected apps, and anything it
    // started or handed over, stays out of the computer: what it types or opens there can leave
    // through the proxy (BrowserModel.readPersonal, which fails closed). The person's own machine
    // as it is is the exception, as their Mac is: every act there asks.
    // Brok's own Mac is the other exception: it is part of Brok, by the person's choice
    // (MacComputerPolicy.takesPrivateChats). Its disk is marked when such a chat used it.
    guard !readPersonal || takesPrivateChats(computer) else {
      throw BrokError.invalid(Connections.personalReadComputerRefusal)
    }
    if readPersonal, computer.place == .macOS { markHeldPrivate(computer) }
    if let refusal = browser.assistantRefusal(.computer, taskID: id) { throw BrokError.invalid(refusal) }
    if computer.place == .macOS, computer.state == .running, computer.macSetup != .ready {
      throw BrokError.invalid(computer.macSetup.message ?? MacComputerPolicy.setupLine)
    }
    // The person's own machine as it is: Watch only unless they let this assistant act there,
    // and nothing but watching while nobody is here (OwnMachinePolicy).
    if computer.place == .ownMachine, let refusal = OwnMachinePolicy.refusal(
      tool: name, access: computer.own?.access ?? .watchOnly, unattended: browser.isUnattended(task: id), assistant: profile.name,
      machine: placeName(computer))
    {
      throw BrokError.invalid(refusal)
    }
    // A detached job runs on by itself after the turn: only in a computer of Brok's own, never
    // on the person's machine as it is (whose normalized arguments below would drop the flag).
    if name == "computer_run", let detach = a["detach"], (detach as? Bool) != false,
      let refusal = ComputerJobs.placeRefusal(computer.place, machine: placeName(computer))
    {
      throw BrokError.invalid(refusal)
    }
    // On the person's own machine the card and the helper read the same normalized arguments
    // (OwnCard.arguments), so the card names exactly the act performed.
    var args = a
    if computer.place == .ownMachine {
      guard let normalized = OwnCard.arguments(tool: name, a) else { throw BrokError.invalid(OwnCard.unshowable) }
      args = normalized
    }
    computer.facts.update(never: RelayOrchestrator.shared?.effectiveScope(profile)?.neverSites ?? [], name: profile.name)
    // A paid computer is never started by a run nobody started by hand, unless the person said so.
    if let refusal = HostedSpending.startRefusal(
      paid: computer.place.capabilities.paid, running: computer.state == .running, unattended: browser.isUnattended(task: id),
      allowedUnattended: computer.hosted.fromSchedules, provider: computer.place.label, assistant: profile.name)
    {
      throw BrokError.invalid(refusal)
    }
    while computer.busy { try await Task.sleep(nanoseconds: 50_000_000) }
    try lease(computer, task: id)
    guard computer.control == .assistant else { throw BrokError.invalid(ComputerPolicy.personHasControl) }
    if let refusal = computer.steps.refusal(tool: name, asking: computer.ask != nil) { throw BrokError.invalid(refusal) }
    // This step's entry in the timeline (BrowserModel.handle wrote it), for its picture.
    let pictureStep = StepPicturePolicy.takes(personalScreen: computer.place.showsPersonalScreen, keepForMachine: computer.keepsStepPictures)
      ? browser.agentTabs.runs[id]?.steps.last(where: { $0.tool == name })?.id : nil
    computer.busy = true
    defer {
      computer.busy = false
      if computer.control == .pending { grantControl(computer) }
      // A hand-on that waited for this step runs now.
      sweep()
    }
    try await ensureRunning(computer, task: id)
    computer.lastUsed = Date()
    if computer.place == .ownMachine {
      if let asked = try await allowOwnStep(name, args, task: id, computer: computer, browser: browser) { return asked }
      // What the person's own machine shows or holds is theirs: the chat is marked before it is
      // read, as a Mac app's window is (BrowserModel.notePersonalRead), so Brok's own computers
      // stay closed to it.
      if OwnMachinePolicy.readsMachine.contains(name), !browser.notePersonalRead(task: id) {
        throw BrokError.invalid(BrowserModel.personalMarkFailed)
      }
    }
    var result = try await perform(name, args, task: id, computer: computer, browser: browser, pictureStep: pictureStep)
    // The screenshot step kept its own picture. Any other step's is taken after it returned, and
    // only where the screen is on this Mac: elsewhere the next step would wait behind it.
    if let pictureStep, name != "computer_screenshot", computer.place == .docker || computer.place == .builtIn,
      !browser.secureCards.open.contains(where: { $0.box?.assistantID == computer.id }) {
      picture(after: computer, step: pictureStep, task: id)
    }
    computer.steps.ran(name, args, into: &result)
    return result
  }

  /// One task holds a computer; others wait in order and are told where they stand.
  private func lease(_ computer: Computer, task id: String) throws {
    guard computer.place != .unavailable else { throw BrokError.invalid(ComputerPlace.unavailableReason) }
    // Only Brok's chat may come back to the home it kept across turns: any other task waits for
    // the reset it owes, as a task in line would.
    if computer.mode == .throwaway, computer.place.capabilities.isolated, computer.holder == nil, let chat = computer.chatTask,
      chat != id
    {
      computer.chatTask = nil
      computer.resetOwed = true
    }
    if computer.resetting || computer.resetOwed {
      // An owed reset that is not running (just owed, or failed before) is tried again.
      if computer.resetOwed, !computer.resetting,
        computer.resetFailedAt.map({ Date().timeIntervalSince($0) >= 30 }) ?? true
      {
        Task { await self.settle(computer) }
      }
      if !computer.queue.contains(id) { computer.queue.append(id) }
      throw BrokError.invalid(
        "Brok's computer is in use: it is being reset after another task. Try again in a minute, or do something else first.")
    }
    if computer.holder == nil || computer.holder == id {
      if computer.holder != id {
        computer.notedHosts = []
        computer.steps = StepGuard()
        computer.ask = nil
        computer.driver?.forgetPicture()
      }
      computer.holder = id
      computer.queue.removeAll { $0 == id }
      return
    }
    if !computer.queue.contains(id) { computer.queue.append(id) }
    let place = (computer.queue.firstIndex(of: id) ?? 0) + 1
    throw BrokError.invalid(
      "Brok's computer is in use by another task (“\(taskTitle(computer.holder ?? ""))”). This task is \(place) in line; try again in a minute, or do something else first.")
  }
  func taskTitle(_ task: String) -> String {
    String((hub?.runs.last { $0.taskID == task }?.spec.title ?? "a task").prefix(60))
  }

  /// `pictureStep` is the step whose picture a screenshot keeps (StepPictures), nil for none.
  func perform(
    _ name: String, _ a: [String: Any], task id: String, computer: Computer, browser: BrowserModel, pictureStep: String?
  ) async throws -> [String: Any] {
    if let box = try await performBox(name, a, task: id, computer: computer, browser: browser) { return box }
    let helper = computer.helper
    func fenced(_ text: String) -> String { PageFence.fence(UntrustedText.escape(UntrustedText.capped(AgentPrivacy.redact(text)))) }
    switch name {
    case "computer_screenshot":
      let shot = try await screenCall(computer, "screenshot", timeout: 20)
      try refuseSecrets(shot, computer: computer)
      guard shot["tree"] == nil else { throw BrokError.invalid(DriverScreen.noPicture) }
      // Bytes from inside the computer reach the image decoders only as a PNG of its screen size.
      guard let base64 = shot["png"] as? String, let sourcePNG = Data(base64Encoded: base64),
        let size = Self.screenSize(sourcePNG, rule: pictureRule(computer))
      else {
        throw BrokError.invalid("The computer sent no picture.")
      }
      guard let png = computer.carriesDriver ? sourcePNG : await BoxPictureMask.screenedPNG(sourcePNG) else {
        throw BrokError.invalid(DriverScreen.shown)
      }
      if let image = NSImage(data: png) {
        computer.screen = image
        computer.screenWidth = size.width
        computer.screenHeight = size.height
      }
      if let pictureStep { StepPictures.shared.keep(png, step: pictureStep, task: id) }
      if let saved = browser.saveChatPicture(png) { browser.onTaskPicture?(id, saved) }
      if computer.steps.unchanged(png: png, now: Date()) { return ComputerTools.unchanged(since: computer.steps.sentAgo(Date())) }
      let picture = Self.transportPicture(png)
      return ["content": [
        ["type": "image", "mimeType": picture.kind, "data": picture.data.base64EncodedString()],
        ["type": "text", "text": "\(size.width)×\(size.height) pixels; computer_click and computer_scroll take x and y in these pixels."],
      ]]
    case "computer_click":
      // Fixed answers: nothing the helper writes reaches the model unfenced.
      _ = try await screenCall(computer, "click", ["x": a["x"] ?? 0, "y": a["y"] ?? 0, "button": a["button"] ?? "left", "double": a["double"] ?? false])
      return ["clicked": true]
    case "computer_type":
      // 12 ms a character: 8,000 characters stay inside the helper's 120-second limit.
      guard let text = a["text"] as? String, !text.isEmpty, text.count <= 8_000 else {
        throw BrokError.invalid("text is required, up to 8000 characters. Type longer text in parts.")
      }
      _ = try await screenCall(computer, "type", ["text": text], timeout: 150)
      return ["typed": text.count]
    case "computer_key":
      let key = a["key"] as? String ?? ""
      _ = try await screenCall(computer, "key", ["key": key])
      return ["pressed": key]
    case "computer_scroll":
      _ = try await screenCall(computer, "scroll", ["x": a["x"] ?? 0, "y": a["y"] ?? 0, "direction": a["direction"] ?? "down", "amount": a["amount"] ?? 3])
      return ["scrolled": true]
    case "computer_open_url":
      guard let raw = a["url"] as? String, let url = URL(string: raw.trimmingCharacters(in: .whitespaces)),
        ["https", "http"].contains(url.scheme?.lowercased() ?? ""), let host = url.host, !host.isEmpty
      else { throw BrokError.invalid("url must be an https or http address.") }
      // Judged here as the proxy will judge it, so a refused site never even opens a tab.
      let known = computer.facts.current
      if let refusal = ComputerNetworkPolicy.hostRefusal(host, port: url.port ?? (url.scheme?.lowercased() == "http" ? 80 : 443),
                                                         assistantNever: known.never, assistant: known.name,
                                                         sites: sitesApply(computer) ? known.sites : ComputerAllowlist()) {
        throw BrokError.invalid(refusal)
      }
      if computer.place == .macOS {
        _ = try await screenCall(computer, "open_url", ["url": url.absoluteString])
      } else {
        _ = try await helper.call("open_url", ["url": url.absoluteString])
      }
      return ["opened": host]
    case "computer_run":
      guard let command = a["command"] as? String, !command.trimmingCharacters(in: .whitespaces).isEmpty else {
        throw BrokError.invalid("command is required.")
      }
      if let detach = a["detach"] {
        guard let flag = detach as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else {
          throw BrokError.invalid("detach is true or false.")
        }
        if flag.boolValue {
          if computer.place == .macOS { throw BrokError.invalid(MacGuestShell.detachRefusal) }
          return try await startJob(command, task: id, computer: computer, browser: browser)
        }
      }
      if computer.place == .macOS, let mac = computer.machine as? MacVirtualComputer {
        let answer = try await mac.shell("run", ["command": command, "timeout": String(MacGuestShell.timeout)],
          timeout: MacGuestShell.timeout + 10)
        let output: String = fenced(answer["output"] ?? "")
        let code: Int = answer["code"].flatMap { Int($0) } ?? -1
        let cut: Bool = answer["cut"] == "true"
        return ["output": output, "code": code, "cut": cut, "untrusted": true]
      }
      let answer = try await shellLink(computer).call("run", ["command": command], timeout: ComputerPolicy.commandTimeout + 10)
      return ["output": fenced(answer["output"] as? String ?? ""), "code": answer["code"] ?? -1, "cut": answer["cut"] ?? false, "untrusted": true]
    case "computer_tree":
      var args: [String: Any] = [:]
      if let window = a["window"] {
        // A window name the person could read: a short String with nothing a card cannot show.
        guard let name = window as? String, name.count <= 200, name.isEmpty || ComputerPolicy.clipboardShowable(name) else {
          throw BrokError.invalid("window must be a window's name, up to 200 characters.")
        }
        if !name.isEmpty { args["window"] = name }
      }
      if let depth = a["depth"] { args["depth"] = depth }
      let tree = try await screenCall(computer, "tree", args, timeout: 40)
      let windows = computer.carriesDriver ? tree : try await screenCall(computer, "windows")
      try refuseSecrets(tree, computer: computer)
      let windowRows = windows["windows"] as? [[String: Any]] ?? []
      let titles = windowRows.compactMap { $0["title"] as? String }
      let treeText = tree["tree"] as? String ?? ""
      var visibleText = titles
      if !computer.carriesDriver {
        // Native/helper trees include a trailing x,y width×height on each row. Those
        // coordinates are generated by the helper and are not part of the field label.
        visibleText += windowRows.compactMap { $0["id"] as? String }
        let labels = treeText.replacingOccurrences(
          of: #"(?m) -?\d+,-?\d+ -?\d+x-?\d+(?: \[focused\])?[ \t]*$"#, with: "", options: .regularExpression)
        visibleText += labels.components(separatedBy: .newlines)
      }
      let partial = !computer.carriesDriver && (args["window"] != nil || args["depth"] != nil || tree["privacy_complete"] as? Bool != true)
      let ambiguous = partial || (!visibleText.isEmpty && BoxPictureMask.showsText(visibleText))
      if ambiguous && FilledValues.shared.hasValues {
        throw BrokError.invalid("Private text may be visible in these windows. Use computer_ask_person to have the person hide it and then retry computer_tree.")
      }
      let windowList: Any
      if ambiguous {
        windowList = titles.map { ["title": AgentPrivacy.hidingDigits($0)] }
      } else {
        windowList = windows["windows"] ?? []
      }
      let botCheck = botCheckLead(tree, task: id, computer: computer, browser: browser)
      // Driver reads retain their synthetic element refs. Native text includes raw
      // coordinates and labels together, so suppress both on an ambiguous read.
      let display = ambiguous && !computer.carriesDriver ? AgentPrivacy.hidingDigits(treeText) : treeText
      return [
        "windows": fenced(jsonString(windowList)), "tree": botCheck + fenced(display),
        "cut": tree["cut"] ?? false, "untrusted": true,
      ]
    case "computer_read_file":
      guard let path = a["path"] as? String, !path.isEmpty else { throw BrokError.invalid("path is required.") }
      if computer.place == .macOS, let mac = computer.machine as? MacVirtualComputer {
        let start = max(0, (a["start"] as? NSNumber)?.intValue ?? 0)
        let answer = try await mac.shell("read_file", ["path": path, "start": String(start)], timeout: 30)
        let text: String = fenced(answer["text"] ?? "")
        var result: [String: Any] = ["text": text, "untrusted": true]
        if let next: Int = answer["next_start"].flatMap({ Int($0) }) { result["next_start"] = next }
        return result
      }
      let answer = try await shellLink(computer).call("read_file", ["path": path, "start": a["start"] ?? 0])
      var result: [String: Any] = ["text": fenced(answer["text"] as? String ?? ""), "untrusted": true]
      if let next = answer["next_start"] as? Int { result["next_start"] = next }
      return result
    case "computer_send_file":
      return try await sendFile(a, task: id, computer: computer, browser: browser)
    case "computer_send_text":
      return try await sendText(a, task: id, computer: computer, browser: browser)
    default:
      throw BrokError.invalid("Unknown computer tool")
    }
  }
}
