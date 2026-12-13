import AppKit
import Combine
import CoreServices
import Foundation
import BrokKit

/// A computer's lifecycle: leases passing on, resets, clearing, deleting, and saving for quit.
extension ComputerHost {
  // MARK: lifecycle

  /// Runs or tasks changed: a lease whose task's run ended passes on (after a Throwaway reset),
  /// and the reset Brok's own chat owes runs once its task is gone. Control is never taken
  /// back from the person here: the next holder's tools refuse until Hand back.
  func sweep() {
    guard let hub else { return }
    let active = Set(hub.runs.filter(\.isActive).map(\.taskID))
    for computer in computers.values {
      // Stop ends the browser task before its run: either leaves the line at once.
      computer.queue.removeAll { !active.contains($0) || browser?.tasks[$0] == nil }
      // A step in flight finishes first; `call` sweeps again when it ends.
      if computer.busy { continue }
      if let chat = computer.chatTask, browser?.tasks[chat] == nil {
        computer.chatTask = nil
        // Owed at once, so no tool call can take the lease before the reset starts.
        if computer.holder == nil {
          computer.resetOwed = true
          Task { await self.settle(computer) }
        }
      }
      guard !computer.resetting, let holder = computer.holder, !active.contains(holder) else { continue }
      Task { await self.handOn(computer, from: holder) }
    }
    // A job's message waits while its chat works; a run that ended frees it.
    deliverJobMessages()
  }
  /// The holder's run ended: a Throwaway computer is reset before anyone else may hold it, then
  /// the next task in line gets it. While nobody waits, Brok's own chat keeps its home across
  /// turns, so that reset waits until its task ends or the computer idles (`chatTask`). Under the
  /// person's hands the reset is owed and runs at Hand back.
  private func handOn(_ computer: Computer, from holder: String) async {
    guard computer.holder == holder, !computer.resetting, !computer.busy else { return }
    computer.holder = nil
    computer.notedHosts = []
    // The person's own machine is never reset: the next task in line just gets it.
    guard computer.mode == .throwaway, computer.place.capabilities.isolated, let hub else {
      passOn(computer)
      return
    }
    let active = Set(hub.runs.filter(\.isActive).map(\.taskID))
    computer.queue.removeAll { !active.contains($0) }
    if browser?.tasks[holder]?.allowRelay == true, computer.queue.isEmpty {
      computer.chatTask = holder
      return
    }
    computer.chatTask = nil
    computer.resetOwed = true
    await settle(computer)
  }
  /// Runs the reset a Throwaway computer owes, then passes the lease on. While the person has
  /// control the debt stays, and Hand back calls this again. A reset that fails keeps the debt, so
  /// nobody can hold the computer until a reset succeeds (a manual Reset settles it too).
  func settle(_ computer: Computer) async {
    guard computer.resetOwed, computer.control == .assistant, !computer.resetting, computer.holder == nil,
      !computer.busy
    else { return }
    guard await throwawayReset(computer) else {
      computer.resetFailedAt = Date()
      notice = "Brok's computer couldn't be cleared, so no other task can use it yet. Try Reset in Settings › Brok's computer."
      return
    }
    computer.resetOwed = false
    computer.resetFailedAt = nil
    passOn(computer)
  }
  /// The lease goes to the first task in line whose run is still active.
  private func passOn(_ computer: Computer) {
    guard computer.holder == nil, !computer.resetting, !computer.resetOwed, let hub else { return }
    let active = Set(hub.runs.filter(\.isActive).map(\.taskID))
    computer.queue.removeAll { !active.contains($0) }
    if let next = computer.queue.first {
      computer.holder = next
      computer.queue.removeFirst()
    }
  }
  /// A Throwaway computer's reset between tasks (`settle` checks that the assistant has control,
  /// nobody holds it and no step is in flight); nobody can take the lease while it runs (`lease`).
  /// A stopped or paused computer is started by `clear`. True once the home is clear, or when a
  /// computer that is not Throwaway needs no reset.
  private func throwawayReset(_ computer: Computer) async -> Bool {
    guard computer.mode == .throwaway, computer.place.capabilities.isolated else { return true }
    computer.resetting = true
    let cleared = await clear(computer)
    computer.resetting = false
    return cleared
  }
  /// Reset from Settings: the home folder is emptied and the checkpoint, if any, put back. True
  /// when it was. No tool call gets the computer while it runs (`lease`), and it settles a reset
  /// that was already owed when it started.
  @discardableResult
  func reset(_ computer: Computer) async -> Bool {
    guard computer.place != .macOS else { notice = "The virtual Mac is kept between tasks; resetting it is not available yet."; return false }
    guard computer.place.capabilities.isolated else {
      notice = "Brok never resets your own machine."
      return false
    }
    guard !computer.resetting else {
      notice = "Brok's computer is already being reset."
      return false
    }
    // While a reset is owed nobody can hold the computer, so nothing is written from here to the end.
    let owedAtStart = computer.resetOwed
    computer.resetting = true
    let cleared = await clear(computer)
    computer.resetting = false
    if cleared {
      notice = resetNotice(computer)
      if owedAtStart, computer.resetOwed {
        computer.resetOwed = false
        passOn(computer)
      }
    }
    // What waited for this reset goes on: a hand-on, or a reset owed since it started.
    sweep()
    if computer.resetOwed, !owedAtStart { Task { await self.settle(computer) } }
    return cleared
  }
  /// Empties the home folder: the browser's profile and sign-ins go with it.
  private static let wipeCommand =
    "chmod -R u+rwX /home/brok 2>/dev/null; for i in 1 2 3; do find -P /home/brok -mindepth 1 -delete 2>/dev/null && "
    + "exec mkdir -m 2770 /home/brok/work; sleep 1; done; exit 1"
  /// The work of a reset, for Settings and between Throwaway tasks. A hosted computer is deleted
  /// (`resetMakesNew`). On Docker the container stops first, which
  /// ends every process inside (a background job, the browser) and empties /tmp, /var/tmp, /run and
  /// /dev/shm; it then starts again with fresh links, and the home folder is emptied (`wipeCommand`,
  /// a constant: no name inside steers it) and the checkpoint, if any, put back.
  private func clear(_ computer: Computer) async -> Bool {
    // Never the person's own machine as it is: its home folder is theirs.
    guard computer.place.capabilities.isolated, let root, let machine = self.machine(for: computer) else { return false }
    // Every way below ends every process inside, so a detached job ends with the reset.
    endJobs(computer, .reset)
    do {
      if let whole = machine as? VirtualMachineComputer {
        // The built-in computer goes back whole: its disk (and saved memory) from the checkpoint,
        // or as it was right after setup. It is left off; the next step starts it from there.
        closeLinks(computer)
        try await whole.resetToCheckpoint()
        computer.state = .stopped
        computer.screen = nil
        return true
      }
      if try await resetFromHomeCheckpoint(machine, computer, root: root) { return true }
      if machine.capabilities.resetMakesNew {
        // A hosted computer is replaced, not emptied: it is deleted with every process and file
        // in it, and the next start makes a new one with the checkpoint put back. Nothing new is
        // started (or paid for) until something uses it.
        closeLinks(computer)
        try await machine.restart()
        computer.state = .none
        computer.screen = nil
        // The next start makes a new one from the template or snapshot as it is now.
        computer.pinsRefused = nil
        return true
      }
      try await ensureRunning(computer)
      computer.lastUsed = Date()
      closeLinks(computer)
      try await machine.restart()
      computer.state = .stopped
      try await ensureRunning(computer)
      computer.lastUsed = Date()
      let shell = try await shellLink(computer)
      if shell !== computer.helper {
        let wiped = try await shell.call("run", ["command": Self.shellWipe], timeout: 70)
        guard wiped["code"] as? Int == 0 else { throw BrokError.invalid("The shell user’s home folder could not be emptied.") }
      }
      let wiped = try await computer.helper.call("run", ["command": Self.wipeCommand], timeout: 70)
      guard wiped["code"] as? Int == 0 else { throw BrokError.invalid("The home folder could not be emptied.") }
      try await restoreCheckpoint(machine, computer)
      return true
    } catch {
      notice = "The reset failed: " + AgentPrivacy.redact(error.localizedDescription)
      return false
    }
  }
  /// What Delete loses (Remove, on the person's own machine), for its confirmation.
  func lossList(_ computer: Computer) -> String {
    if computer.place == .unavailable { return "the checkpoint and computer data saved on this Mac" }
    if let own = computer.own {
      switch computer.place {
      case .ownDesktop:
        if let names = OwnDesktop.names(computer.id) {
          return OwnDesktop.removeList(container: names.container, volume: names.volume, target: own.target.text)
            + (computer.hasCheckpoint ? ", and its saved checkpoint on this Mac" : "")
            + (computer.notes.isEmpty ? "" : ", and your notes for it")
        }
      case .ownMachine:
        return OwnHelperManifest.removeList(target: own.target.text) + (computer.notes.isEmpty ? "" : ", and your notes for it")
      case .docker, .builtIn, .macOS, .e2b, .daytona, .unavailable:
        break
      }
    }
    var items = computer.place == .builtIn || computer.place == .macOS
      ? ["its whole disk: every file, app and setting in it", "its browser history and sign-ins inside the computer"]
      : ["every file in its home folder", "its browser history and sign-ins inside the computer"]
    if computer.hasCheckpoint { items.append("its saved checkpoint") }
    if !computer.notes.isEmpty { items.append("your notes for it") }
    return items.joined(separator: ", ")
  }
  /// Delete: the computer (on Docker its container and home volume; the image stays) and its
  /// checkpoint. False when the place did not confirm it: the computer and its checkpoint stay,
  /// shown in Settings, so Delete can be tried again.
  @discardableResult
  func delete(_ computer: Computer) async -> Bool {
    guard computer.place != .unavailable else { notice = ComputerPlace.unavailableReason; return false }
    guard !computer.resetting else { notice = "Wait for the checkpoint or reset to finish before deleting the computer."; return false }
    computer.poller?.cancel()
    computer.poller = nil
    computer.helper.close()
    computer.proxy?.close()
    computer.driver?.close()
    // Nothing runs on the person's own machine before they trusted its host key, so with no key
    // there is nothing there to remove (and ssh could not reach it to try).
    let untrusted = computer.place.isOwn && ownLink(computer)?.storedKey == nil
    if !untrusted, let machine = self.machine(for: computer) {
      do {
        try await machine.delete()
      } catch {
        if (error as? OwnLinkError)?.failure == .keyChanged { computer.keyChanged = true }
        if computer.place.isOwn { computer.removeFailed = true }
        let retry: String = computer.place.isOwn ? " Try Remove again, or Forget Without Removing." : " Try Delete again."
        let reason: String = AgentPrivacy.redact(error.localizedDescription)
        notice = "\(assistantName(computer.id))'s computer is still on \(placeName(computer)): \(reason)\(retry)"
        computer.state = .error("still on \(placeName(computer))")
        return false
      }
    }
    dropLocal(computer)
    return true
  }
  /// What a deleted computer leaves on this Mac: its folder (checkpoint and notes), its shared
  /// folder and its state here; its detached jobs ended with it.
  func dropLocal(_ computer: Computer) {
    endJobs(computer, .reset)
    computer.pinsRefused = nil
    if computer.place == .macOS {
      var values = GateSettings.shared.dictionary(forKey: MacComputerPolicy.internetKey) ?? [:]
      values.removeValue(forKey: computer.id)
      GateSettings.shared.set(values, forKey: MacComputerPolicy.internetKey)
      computer.macInternet = MacComputerPolicy.networkByDefault
    }
    if computer.place != .macOS, let root {
      try? FileManager.default.removeItem(at: root.appendingPathComponent(computer.id, isDirectory: true))
    }
    computer.notes = ""
    forgetSharedFolder(computer)
    computer.hasCheckpoint = false
    computer.state = .none
    computer.screen = nil
    computer.holder = nil
    computer.queue = []
    computer.chatTask = nil
    computer.resetOwed = false
    computer.notedHosts = []
    computer.control = .assistant
  }
  /// A built-in computer is on: quitting waits for `saveForQuit`.
  var needsSaveForQuit: Bool {
    computers.values.contains { Self.savesForQuit($0) }
  }
  /// A built-in computer that is on and finished setup; one still in setup is never saved and
  /// stops at quit (`quit`), and its next start sets it up again.
  private static func savesForQuit(_ computer: Computer) -> Bool {
    if let mac = computer.machine as? MacVirtualComputer { return mac.isRunning && mac.isInstalled }
    guard let machine = computer.machine as? VirtualMachineComputer else { return false }
    return machine.isRunning && machine.isSetUp
  }
  /// Before quit (AppDelegate.applicationShouldTerminate): each built-in computer that is on saves
  /// its memory and goes off, as an idle pause does, so the next start carries on where it was.
  func saveForQuit() async {
    for computer in computers.values where Self.savesForQuit(computer) {
      computer.poller?.cancel()
      computer.poller = nil
      closeLinks(computer)
      do {
        try await computer.machine?.pause()
        computer.state = .paused
      } catch {
        notice = "Brok's computer could not save its state: " + AgentPrivacy.redact(error.localizedDescription)
      }
    }
  }
  /// Cancel during a built-in computer's first setup: it is deleted with everything it made, and
  /// so is the downloaded image when no other assistant has a built-in computer made from it.
  func cancelSetup(_ computer: Computer) async {
    if computer.place == .macOS {
      GateSettings.shared.set(false, forKey: ComputerPolicy.autoSetUpKey)
      computer.starting?.cancel()
      (computer.machine as? MacVirtualComputer)?.cancelSetup()
      _ = try? await computer.starting?.value
      let mac = computer.machine as? MacVirtualComputer
      try? await mac?.pause()
      computer.state = mac?.isInstalled == true ? .paused : .none
      computer.setupLine = nil
      notice = "macOS setup was cancelled. Its partial installation is kept for the next attempt."
      ComputerWindow.closeInitialSetup(computer)
      return
    }
    // Only a first setup: a computer that finished it is deleted through Delete, which asks first.
    guard (computer.machine as? VirtualMachineComputer)?.isSetUp == false else { return }
    let start = computer.starting
    guard await delete(computer) else { return }
    _ = try? await start?.value
    computer.state = .none
    computer.setupLine = nil
    let fm = FileManager.default
    let others = root.map { root in
      ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).contains { name in
        name != computer.id && fm.fileExists(atPath: root.appendingPathComponent(name + "/" + VirtualMachinePolicy.diskName).path)
      }
    } ?? true
    if !others { BuiltInImage.shared.remove() }
    notice = "Setup was cancelled. Nothing of it is left on this Mac."
  }
  /// At quit: every running computer stops (a container's volume stays) or, on a hosted place,
  /// pauses with its memory. Blocking, as quit is.
  func quit() {
    clock?.cancel()
    for computer in computers.values {
      computer.poller?.cancel()
      computer.helper.close()
      computer.proxy?.close()
      computer.driver?.close()
      guard computer.state == .running || computer.state == .paused, let machine = computer.machine else { continue }
      machine.stopForQuit(paused: computer.state == .paused)
    }
  }
}
