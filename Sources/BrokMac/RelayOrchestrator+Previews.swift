import AppKit
import Combine
import CoreGraphics
import BrokKit

extension RelayOrchestrator {
  /// `--ui-relay` previews (release builds too, only under `--ui-preview`): a short Main chat, a
  /// delegated run, a few steps and one approval. Brok shows as connected through `previewReady`,
  /// so no AI app is made available.
  /// `--ui-relay-new` leaves the chat empty (the hologram's large stage) with the run working.
  /// `--ui-relay-no-ai` stops before any of it: no AI app, so the column shows the connect card.
  func previewSeed() {
    guard CommandLine.arguments.contains("--ui-preview"), !CommandLine.arguments.contains("--ui-relay-no-ai") else { return }
    let now = Date()
    if let name = CommandLine.arguments.drop(while: { $0 != "--ui-relay-look" }).dropFirst().first, let look = RelayLook.preset(name) {
      looks.set(look, by: .relay, own: true, reason: "A preview", at: now)
    }
    let fresh = CommandLine.arguments.contains("--ui-relay-new") || Self.previewPageChat
    // The quit and close questions: `--ui-brok-quit-guard` has Brok's two tasks working;
    // `--ui-brok-quit-guard request` and `--ui-brok-close-guard` have nothing working and
    // the 9:00 request coming up; `--ui-brok-close-guard work` keeps Brok's task working
    // too, so the sheet says Brok quits when its work is done.
    let quitArgument = CommandLine.arguments.drop(while: { $0 != "--ui-brok-quit-guard" }).dropFirst().first
    let closeArgument = CommandLine.arguments.drop(while: { $0 != "--ui-brok-close-guard" }).dropFirst().first
    let closeGuard = CommandLine.arguments.contains("--ui-brok-close-guard")
    let guardRequest = closeGuard
      || (CommandLine.arguments.contains("--ui-brok-quit-guard") && quitArgument == "request")
    let guardWork = CommandLine.arguments.contains("--ui-brok-quit-guard") && !guardRequest
    // `--ui-relay-idle`: no delegated run either, so nothing but Relay itself is on screen.
    // `--ui-brok-chat`: Brok's chat with its transcript only, nothing working or waiting.
    // `brok-side` is the same chat, unless an approval preview asks for a waiting card.
    let chatOnly = CommandLine.arguments.contains("--ui-brok-chat") || (Self.previewSide && !Self.previewApprovalOnly)
    // `--ui-brok-busy`: Brok replying, with a message waiting for it (Send when done).
    // `--ui-brok-stop-reply`: the reply just stopped while two of its tasks still work.
    // `--ui-brok-notify-card`: a task card with the notification question under it.
    let busy = CommandLine.arguments.contains("--ui-brok-busy")
    let stoppedReply = CommandLine.arguments.contains("--ui-brok-stop-reply")
    let notifyCard = CommandLine.arguments.contains("--ui-brok-notify-card")
    // `--ui-brok-task-cards`: finished tasks in this chat, a done, a failed and a stopped card
    // and one from an earlier launch, with the strip on “Done today”.
    // `--ui-brok-toast` (or `--ui-brok-toast several`): the finish toast.
    // `--ui-brok-direct-needs`: a task you started (not Brok) waiting for your answer.
    // `--ui-brok-stop-idle` (or `none`): a bare “stop” with nothing of Brok's own running:
    // “2 tasks are working. Stop them · Keep them going”, or “Nothing is running.”.
    let taskCards = CommandLine.arguments.contains("--ui-brok-task-cards") || Self.previewHint == .taskDone
    let toastArgument = CommandLine.arguments.drop(while: { $0 != "--ui-brok-toast" }).dropFirst().first
    let toast = CommandLine.arguments.contains("--ui-brok-toast")
    let directNeeds = CommandLine.arguments.contains("--ui-brok-direct-needs")
    let stopIdle = CommandLine.arguments.contains("--ui-brok-stop-idle")
    let stopIdleNone = stopIdle && CommandLine.arguments.drop(while: { $0 != "--ui-brok-stop-idle" }).dropFirst().first == "none"
    // `--ui-brok-bar-reply`: the ⌥Space bar's reply card on an exchange just answered;
    // `--ui-brok-bar-approval`: the bar holding the Mail card (with Later); `--ui-brok-waiting`:
    // that card waiting while Brok is hidden (the slim line and the row's Needs you);
    // `--ui-brok-offline`: offline with a task working and a message held.
    let barReply = CommandLine.arguments.contains("--ui-brok-bar-reply")
    let barApproval = CommandLine.arguments.contains("--ui-brok-bar-approval")
    let offline = CommandLine.arguments.contains("--ui-brok-offline")
    let idle = Self.previewHint != nil || barReply || barApproval || CommandLine.arguments.contains("--ui-relay-idle")
      || (chatOnly && !stoppedReply && !notifyCard && !(stopIdle && !stopIdleNone)) || busy
      || taskCards || stopIdleNone || directNeeds
      || (guardRequest && !(closeGuard && closeArgument == "work"))
    // `--ui-brok-request-warning` (or `--ui-brok-reminder-line request|kept|allow|off`): the
    // line under a reminder Brok just set. A request line follows a request turn ("every
    // morning at 9"); a notification line follows the plain reminder at 3:45.
    let line = CommandLine.arguments.contains("--ui-brok-request-warning") ? "request"
      : CommandLine.arguments.drop(while: { $0 != "--ui-brok-reminder-line" }).dropFirst().first
    let requestTurn = line == "request" || line == "kept" || guardRequest
    var nine = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: now) ?? now
    if nine <= now { nine = Calendar.current.date(byAdding: .day, value: 1, to: nine) ?? nine }
    if guardRequest {
      // Only in memory: a preview never writes the reminders file.
      reminders = [RelayReminder(
        id: "relay-preview-request", text: "Check my inbox and tell me what needs me", due: nine,
        repeats: .daily, action: true)]
    }
    // `--ui-agents-schedules`, `--ui-automations`, `--ui-waiting`: routines with one run missed
    // while the Mac slept, one paused by its weekly token limit, two coming up (one near its
    // limit) and the last day's runs (only in memory). Automations and Waiting on you add a
    // second failure in a row (so the inbox routine needs you), an hourly routine with runs
    // earlier and later today, and a page watch.
    let spaces = CommandLine.arguments.contains("--ui-automations") || CommandLine.arguments.contains("--ui-waiting")
    if CommandLine.arguments.contains("--ui-agents-schedules") || spaces {
      var brief = RelayReminder(id: "relay-preview-brief", text: "Morning brief", due: nine, repeats: .daily, action: true)
      brief.history = [RelayReminder.Run(at: now.addingTimeInterval(-3 * 3600), outcome: "done", result: "2 events, 1 run needs you",
                                         tokens: 8_900)]
      brief = brief.counting(tokens: 26_700, now: now).reminder
      var inbox = RelayReminder(id: "relay-preview-inbox", text: "Check my inbox and tell me what needs me",
                                due: now.addingTimeInterval(2 * 3600), repeats: .weekdays, action: true)
      inbox.history = [RelayReminder.Run(at: now.addingTimeInterval(-90 * 60), outcome: "nothing new", tokens: 4_200),
                       RelayReminder.Run(at: now.addingTimeInterval(-30 * 60), outcome: "failed", result: "Mail did not answer",
                                         tokens: 1_300)]
      inbox.weeklyTokens = 25_000
      inbox = inbox.counting(tokens: 21_400, now: now).reminder
      var prices = RelayReminder(id: "relay-preview-prices", text: "Watch flight prices to Tokyo", due: now.addingTimeInterval(1800),
                                 repeats: .cron, action: true, cron: RelayReminder.cron(everyMinutes: 30))
      prices.history = [RelayReminder.Run(at: now.addingTimeInterval(-4 * 3600), outcome: "nothing new", tokens: 3_100)]
      prices.weeklyTokens = 50_000
      prices = prices.counting(tokens: 51_200, now: now).reminder
      reminders = [brief, inbox, prices]
      if spaces {
        inbox.history?.append(RelayReminder.Run(at: now.addingTimeInterval(-10 * 60), outcome: "failed",
                                                result: "Mail did not answer", tokens: 900))
        // The first top of the hour at least 30 minutes away, so no run comes due during a capture.
        let hour = Calendar.current.dateInterval(of: .hour, for: now.addingTimeInterval(1800))?.end ?? now.addingTimeInterval(3600)
        var tidy = RelayReminder(id: "relay-preview-tidy", text: "Tidy my Downloads folder", due: hour,
                                 repeats: .cron, action: true, cron: "0 * * * *")
        tidy.history = [RelayReminder.Run(at: now.addingTimeInterval(-2 * 3600), outcome: "done", result: "Moved 4 files", tokens: 600),
                        RelayReminder.Run(at: now.addingTimeInterval(-3600), outcome: "nothing new", tokens: 300)]
        reminders = [brief, inbox, prices, tidy]
        watches = [RelayWatch(id: "relay-preview-lamp", name: "Desk lamp price", kind: .url,
                              source: "https://example.com/desk-lamp", minutes: 60,
                              lastCheckedAt: now.addingTimeInterval(-20 * 60))]
      }
      missedRuns = RelayMissedRun.adding(
        RelayReminder(id: "relay-preview-backup", text: "Back up the shop-web database", due: now.addingTimeInterval(-6 * 3600),
                      repeats: .daily, action: true), why: .asleep, to: [])
    }
    if CommandLine.arguments.contains("--ui-brok-paused-by-update") {
      // Settings › Brok after the migration paused what sat dormant (only in memory).
      reminders = AssistantMigration.pausing([RelayReminder(
        id: "relay-preview-paused", text: "Check my inbox and tell me what needs me", due: nine,
        repeats: .daily, action: true)])
      watches = AssistantMigration.pausing([RelayWatch(
        id: "relay-preview-paused-watch", name: "Desk lamp price", kind: .url,
        source: "https://example.com/desk-lamp", minutes: 60)])
    }
    let reminderTurn = requestTurn
      ? [AgentMessage(role: "you", text: "Every morning at 9, check my inbox and tell me what needs me."),
         AgentMessage(role: "assistant", text: "Done: I’ll check your inbox every morning at \(nine.formatted(date: .omitted, time: .shortened)).")]
      : [AgentMessage(role: "you", text: "Thanks. Remind me 15 minutes before the review."),
         AgentMessage(role: "assistant", text: "Done: I'll remind you at 3:45 pm.")]
    switch line {
    case "request": reminderNotice = .keepRunning(when: QuitGuard.when(nine, now: now))
    case "kept": reminderNotice = .keptInMenuBar
    case "allow": reminderNotice = .allowNotifications
    case "off": reminderNotice = .notificationsOff
    default: break
    }
    var thread = Conversation(
      id: threadID, title: "What’s on my calendar today?",
      messages: [
        AgentMessage(role: "you", text: "What’s on my calendar today?"),
        AgentMessage(role: "assistant", text: "Three things: **stand-up at 10:00**, lunch with Maya at 12:30, and the design review at 4 pm.\n\nI also asked Codex to fix the failing checkout tests in *shop-web*.\n\nI'll tell you when it's done."),
      ] + reminderTurn,
      provider: .claude, mode: .anywhere, projectID: nil, remoteID: nil, scope: "", updatedAt: now)
    thread.lastMessageAt = now
    thread.brok = true
    if barReply {
      thread.messages += [
        AgentMessage(role: "you", text: Self.previewBarPrompt),
        AgentMessage(role: "assistant", text: "Done. I will remind you **today at 5:00 PM** to call Maya.\n\n- It shows as a notification, even if Brok is closed.\n- Say *“move it to 6”* to change the time."),
      ]
    }
    if chatOnly {
      // `--ui-brok-chat`: a message sent with a chip (its name under the words), and an
      // earlier chat, so the full header shows Past chats.
      thread.messages += [
        AgentMessage(role: "you", text: "Which of these should I read first?", attached: ["Part of “Checkout redesign notes”"]),
        AgentMessage(role: "assistant", text: "Start with the second section: the review at 4 pm is about it."),
        AgentMessage(role: "you", text: "What was the fix for the checkout tests?"),
        AgentMessage(role: "assistant", text: "Codex found it. The test waited a fixed 2 seconds:\n\n```swift\nlet paid = try await checkout.wait(until: .paid)\n```\n\nWant me to open the pull request?"),
        // A bare DONE draws nothing and must leave the face on the bubble above it.
        AgentMessage(role: "assistant", text: "DONE"),
      ]
      // `--ui-brok-burst`: three messages in a row, answered one by one, unread.
      if CommandLine.arguments.contains("--ui-brok-burst") {
        thread.messages += [
          AgentMessage(role: "you", text: "Book the table for Friday", burstIndex: 1),
          AgentMessage(role: "you", text: "Also what's the weather then?", burstIndex: 2),
          AgentMessage(role: "you", text: "And remind Maya", burstIndex: 3),
          AgentMessage(id: "preview-burst-reply", role: "assistant",
                       text: "[reply 1] Booked, 7 pm at Ichiran.\n\n[reply 2] Clear, about 18°.\n\n[reply 3] Done, she gets a reminder on Thursday."),
        ]
        unreadFrom[threadID] = "preview-burst-reply"
      }
      // `--ui-brok-key-ask`: the key card for a cloud computer, under the reply that asks for it.
      if CommandLine.arguments.contains("--ui-brok-key-ask"), let e2b = ConnectLink(app: "e2b", kind: .key) {
        var asks = AgentMessage(role: "assistant", text: "I need your E2B key to move my computer there.")
        asks.connect = [e2b]
        thread.messages += [AgentMessage(role: "you", text: "Move your computer to E2B"), asks]
      }
      // `--ui-brok-github-ask`: GitHub's one-click pill, under the reply that needs it (issue 83).
      // Add `--ui-brok-github-sheet` to open its token sheet too.
      if CommandLine.arguments.contains("--ui-brok-github-ask"), let github = ConnectLink(app: "github", kind: .mcp) {
        var asks = AgentMessage(role: "assistant", text: "I need GitHub connected to read your open pull requests.")
        asks.connect = [github]
        thread.messages += [AgentMessage(role: "you", text: "What pull requests are waiting on me?"), asks]
      }
      // `--ui-brok-post`: a thread for X under the reply that drafted it, the second post too long.
      if CommandLine.arguments.contains("--ui-brok-post") {
        var drafted = AgentMessage(role: "assistant", text: "Here's a thread. The second one runs long.")
        drafted.post = PostDraft(posts: [
          "We shipped key cards in Brok today 🔑\n\nYour assistant asks for a cloud key right in the chat, and it goes straight to Keychain. It never sees it.",
          "How it works: the model only asks for the place by name (E2B, Daytona). The card is the host's, the field is masked, and Save writes the Keychain item directly. A value that does not look like a key gets a plain red reason and the field clears at once, so nothing lingers on screen. Not now settles the card to one line.",
          "Try it in the next build. Thanks @e2b_dev #buildinpublic https://github.com/sam-eer12/brok-bot",
        ])
        thread.messages += [AgentMessage(role: "you", text: "Write a thread for X about the key card"), drafted]
      }
      // `--ui-brok-ui <queue|trip|week>`: a view drawn under a reply (`ui_show`), alone in the
      // chat so the whole card shows.
      if let sample = CommandLine.arguments.drop(while: { $0 != "--ui-brok-ui" }).dropFirst().first,
        let tree = UITreeSamples.tree(sample)
      {
        // One id for every launch, so what was set in the sample is still there after a relaunch.
        var drew = AgentMessage(id: "ui-preview-" + sample, role: "assistant", text: "Here it is.")
        drew.view = tree
        thread.messages = [AgentMessage(role: "you", text: UITreeSamples.asked(sample)), drew]
        // `--ui-brok-ui-values <file>`: what an earlier launch saved (`UITreeValues.file`), read
        // the way a relaunch reads it. The preview's own library is new each launch.
        if let saved = CommandLine.arguments.drop(while: { $0 != "--ui-brok-ui-values" }).dropFirst().first,
          let data = FileManager.default.contents(atPath: saved)
        {
          try? data.write(to: browser.library.root.appendingPathComponent(UITreeValues.file))
          UITreeValues.shared.open(browser.library)
        }
        // `--ui-brok-ui-pressed <button>`: the person pressed that button and the answer drew
        // the view again (`UITreeSamples.after`), placed the way a running turn's is (`redraw`).
        if let label = CommandLine.arguments.drop(while: { $0 != "--ui-brok-ui-pressed" }).dropFirst().first,
          let after = UITreeSamples.after(sample)
        {
          let words: String = UITreeValues.shared.kept.message(tree, in: drew.id, pressing: label)
          UITreeValues.shared.kept.press(words, in: drew.id)
          thread.messages += [AgentMessage(role: "you", text: words), AgentMessage(role: "assistant", text: after.words)]
          _ = AgentMessage.redraw(after.tree, kept: &UITreeValues.shared.kept, in: &thread.messages)
        }
      }
      let yesterday = now.addingTimeInterval(-26 * 3600)
      var past = Conversation(
        id: "relay-preview-past", title: "Find the best-rated ramen near me",
        messages: [
          AgentMessage(role: "you", text: "Find the best-rated ramen near me"),
          AgentMessage(role: "assistant", text: "Ichiran on 5th is the best rated nearby."),
        ],
        provider: .claude, mode: .anywhere, projectID: nil, remoteID: nil, scope: "", updatedAt: yesterday)
      past.lastMessageAt = yesterday
      past.brok = true
      agent.conversations.insert(past, at: 0)
      state.pastThreadIDs = [past.id]
    }
    if CommandLine.arguments.contains("--ui-chat-top") {
      // `--ui-chat-top`: the chat's picture and name, with sessions at work and a text about one of
      // them. `--ui-tasks-panel` opens the right panel on Tasks.
      let now = Date()
      ExternalSessionStore.shared.update([
        ExternalSession(id: "preview.claude", driver: .claude, title: "Sign-in fix", cwd: "/synthetic/shop-web", state: .needsUser, updatedAt: now, pid: getpid()),
        ExternalSession(id: "preview.codex", driver: .codex, title: "Checkout tests", cwd: "/synthetic/checkout", state: .running, updatedAt: now, pid: getpid()),
        ExternalSession(id: "preview.pi", driver: .pi, title: "Tidy notes", cwd: "/synthetic/notes", state: .running, updatedAt: now, pid: getpid()),
        ExternalSession(id: "preview.grok", driver: .grok, title: "Docs", cwd: "/synthetic/docs", state: .running, updatedAt: now, pid: getpid()),
      ])
      var question = AgentMessage(role: "assistant", text: "Claude Code needs you in shop-web.", notice: true)
      question.waitingSession = "preview.claude"
      thread.messages += [
        AgentMessage(role: "assistant", text: "Morning. Two things finished while you were away.", notice: true), question,
      ]
    }
    if CommandLine.arguments.contains("--ui-session-status") {
      // `--ui-session-status`: a session waiting in another app (the row at the chat's foot) and
      // three turns that ended with nothing to report (one Sessions finished card). The saved
      // "needs you" text is one an older Brok wrote: the row says it now, so it never draws.
      let waiting = ExternalSession(
        id: "preview.waiting", driver: .claude, title: "Sign-in fix", cwd: "/synthetic/shop-web", state: .needsUser, updatedAt: now)
      let settings = ExternalSession(
        id: "claude:preview-settings", driver: .claude, title: "Settings redesign", cwd: "/synthetic/brok agent", state: .open, updatedAt: now)
      ExternalSessionStore.shared.update([waiting, settings])
      SessionStatusTexts.shared.previewWaiting(waiting.id, since: now.addingTimeInterval(-4 * 60))
      var question = AgentMessage(role: "assistant", text: "Claude Code needs you in shop-web.", notice: true)
      question.waitingSession = waiting.id
      let rows = [
        SessionFinish(id: "preview.finish.1", sessionID: "opencode:preview-router", app: "OpenCode", title: nil,
          folder: "codex-router", minutes: 37, endedAt: now.addingTimeInterval(-50 * 60)),
        SessionFinish(id: "preview.finish.2", sessionID: "claude:preview-what", app: "Claude Code", title: "What is this?",
          folder: "brok agent", minutes: 4, endedAt: now.addingTimeInterval(-30 * 60)),
        SessionFinish(id: "preview.finish.3", sessionID: settings.id, app: "Claude Code", title: "Settings redesign",
          folder: "brok agent", minutes: 13, endedAt: now.addingTimeInterval(-12 * 60)),
      ]
      var card = AgentMessage(role: "assistant", text: SessionFinishes.text(rows), notice: true)
      card.finished = rows
      thread.messages += [question, card]
    }
    if CommandLine.arguments.contains("--ui-decision-dock") {
      // `--ui-decision-dock`: the Mail approval, a session waiting in another app and a question,
      // one after another in the dock above the composer.
      ExternalSessionStore.shared.update([ExternalSession(
        id: "preview.dock", driver: .claude, title: "Sign-in fix", cwd: "/synthetic/shop-web", state: .needsUser, updatedAt: now)])
      var asked = AgentMessage(role: "assistant", text: "Claude Code needs you in shop-web.", notice: true)
      asked.waitingSession = "preview.dock"
      asked.sentAt = now.addingTimeInterval(1)
      thread.messages += [asked]
    }
    if CommandLine.arguments.contains("--ui-brok-reply") {
      // `--ui-brok-reply`: a sent reply with its quote chip and a sent picture (a synthetic
      // gradient), and the composer's reply bar on Brok's last message.
      let picture = NSImage(size: NSSize(width: 360, height: 240), flipped: false) { rect in
        NSGradient(colors: [NSColor(red: 0.95, green: 0.55, blue: 0.3, alpha: 1), NSColor(red: 0.35, green: 0.3, blue: 0.85, alpha: 1)])?
          .draw(in: rect, angle: 35)
        return true
      }
      let png = picture.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?.representation(using: .png, properties: [:])
      var shot = AgentMessage(role: "you", text: "This is the poster for the trip.")
      shot.images = png.flatMap { browser.saveChatPicture($0) }.map { [$0] }
      shot.attached = ["Pasted picture"]
      let answer = AgentMessage(role: "assistant", text: "Booked the 9:40 ferry to Lisbon for Saturday. The poster looks great.")
      let reply = AgentMessage(role: "you", text: DraftQuote.draft(quoting: answer.text, before: "is it refundable?"))
      thread.messages += [shot, answer, reply, AgentMessage(role: "assistant", text: "Yes, until Friday at noon.")]
      BrokSurface.main.replyingTo = ReplyTarget(text: "Yes, until Friday at noon.", from: team.activeName)
    }
    if CommandLine.arguments.contains("--ui-session-report") {
      // `--ui-session-report`: a session that really finished, told briefly.
      var report = AgentMessage(role: "assistant", text: """
        Codex in shop-web: The checkout button now stays visible on small screens, and the sticky footer no longer covers it.
        Edited 2 files · ran tests
        """, notice: true)
      report.aboutSession = "Codex|shop-web"
      // `--ui-session-report-reel`: the same report with its reel (synthetic files and counts).
      if CommandLine.arguments.contains("--ui-session-report-reel") {
        var reel = ReportReel(title: "Claude Code in brok agent")
        reel.files = [
          .init(path: "Sources/BrokMac/UISDK/waiting-card.css", added: 29, removed: 64),
          .init(path: "Sources/BrokMac/SessionStatusTexts.swift", added: 45, removed: 34),
        ]
        reel.filesTotal = 2; reel.added = 74; reel.removed = 98; reel.minutes = 9
        // `--ui-session-report-reel media` (or `media8`): with four (or eight) pictures it made,
        // synthetic gradients, in the grid; eight fill it and leave "+5" on the last tile.
        let mediaArgument = CommandLine.arguments.drop(while: { $0 != "--ui-session-report-reel" }).dropFirst().first
        if mediaArgument == "media" || mediaArgument == "media8" {
          let names = ["settings-light.png", "settings-dark.png", "settings-sidebar-small.png", "settings-wide.png",
                       "settings-models.png", "settings-privacy.png", "settings-usage.png", "settings-about.png"]
          let shades: [(String, NSColor, NSColor)] = names.prefix(mediaArgument == "media8" ? 8 : 4).enumerated().map { index, name in
            let hue = CGFloat(index) / 8
            return (name, NSColor(hue: hue, saturation: 0.55, brightness: 0.85, alpha: 1),
                    NSColor(hue: hue + 0.1, saturation: 0.6, brightness: 0.4, alpha: 1))
          }
          reel.media = shades.compactMap { name, from, to in
            let picture = NSImage(size: NSSize(width: 1280, height: 800), flipped: false) { rect in
              NSGradient(colors: [from, to])?.draw(in: rect, angle: 35)
              (name as NSString).draw(at: NSPoint(x: 48, y: 48), withAttributes: [
                .font: NSFont.systemFont(ofSize: 44, weight: .medium), .foregroundColor: NSColor.white.withAlphaComponent(0.85)])
              return true
            }
            guard let png = picture.tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) })?.representation(using: .png, properties: [:]),
              let path = browser.saveChatPicture(png) else { return nil }
            return ReportReel.Media(kind: .image, path: path, name: name, project: "brok agent", made: now)
          }
        }
        report.reel = reel
      }
      thread.messages += [report]
    }
    if CommandLine.arguments.contains("--ui-finish-rows") {
      // `--ui-finish-rows [open]`: three finished sessions as rows (`FinishReportRow`), synthetic:
      // one with notes, one clean, one whose tests failed; `open` opens the first.
      func row(_ id: String, _ title: String, minutes: Double, ago: Double, added: Int, removed: Int, files: Int,
               tests: ReportReel.Tests, outcome: String, notes: [String]) -> AgentMessage {
        var reel = ReportReel(title: "Claude Code in garden-sim")
        reel.files = [.init(path: "native/gs/bark_scene.rs", added: added / 2, removed: removed / 3),
                      .init(path: "native/gs/src/leaf.rs", added: added / 4, removed: removed / 5),
                      .init(path: "native/gs/canopy.wgsl", added: added / 8, removed: removed / 6)]
        reel.filesTotal = files; reel.added = added; reel.removed = removed; reel.tests = tests; reel.minutes = Int(minutes)
        let source = "From Claude Code · garden-sim. Based on its report; not independently verified."
        let parts = CompletionExplanation.Parts(outcome: outcome, notes: notes, source: source)
        var message = AgentMessage(role: "assistant", text: parts.text, notice: true)
        message.aboutSession = "Claude Code|garden-sim"
        message.reel = reel
        message.report = FinishReport(finish: SessionFinish(id: id, sessionID: "claude:preview-" + id, app: "Claude Code", title: title,
          folder: "garden-sim", minutes: minutes, endedAt: now.addingTimeInterval(-ago * 60)), outcome: outcome, notes: notes, source: source)
        return message
      }
      thread.messages += [
        row("f1", "Oak bark and leaf texture pass", minutes: 15, ago: 23, added: 4812, removed: 903, files: 38, tests: .passed,
          outcome: "The oak prototype in ~/Code/garden/oak-pass is partway done: two rounds of renders are saved as contact sheets in hero/out-r1 and hero/out-r2, and the current step lines up where each leaf texture's stem ends.",
          notes: ["It isn't finished, so there's no final look to review yet.",
                  "Three early steps failed because the disk was running low. Cached files were cleared after you agreed, and the failed Python step was re-run without error."]),
        row("f2", "Fix flaky wind sway test", minutes: 6, ago: 14, added: 42, removed: 17, files: 2, tests: .passed,
          outcome: "The wind sway test now waits for the first frame before measuring, and it passed 50 runs in a row.", notes: []),
        row("f3", "Migrate save files to v3", minutes: 22, ago: 1, added: 610, removed: 288, files: 9, tests: .failed,
          outcome: "Saves now write the v3 layout, but old v2 saves don't load yet.",
          notes: ["Two loader tests fail on v2 fixtures; it stopped there and asked whether to keep a v2 reader."]),
      ]
      // Finishes with nothing to report: one line each, Antigravity's and Codex's marks.
      let quiet = [
        SessionFinish(id: "q1", sessionID: "antigravity:preview-1", app: "Antigravity", title: nil, folder: "path_tracing_explanation",
          minutes: 2, endedAt: now.addingTimeInterval(-6 * 60)),
        SessionFinish(id: "q2", sessionID: "codex:preview-2", app: "Codex", title: "Tidy the shader cache", folder: "garden-sim",
          minutes: 4, endedAt: now.addingTimeInterval(-3 * 60)),
      ]
      var card = AgentMessage(role: "assistant", text: SessionFinishes.text(quiet), notice: true)
      card.finished = quiet
      thread.messages.append(card)
      let after = CommandLine.arguments.drop(while: { $0 != "--ui-finish-rows" }).dropFirst().first
      if after == "open" { FinishReportFolds.shared.setForPreview(["f1"]) }
    }
    if CommandLine.arguments.contains("--ui-ideas") {
      // `--ui-ideas`: a check-in that brought two ideas, waiting in the chat and in Activity.
      let reply = "Two things from this morning.\nIDEA: Draft a reply to Maya about the 4 pm review | Mail: Maya, 9:12 AM\nIDEA: Move the dentist reminder to Friday | Reminders"
      thread.messages += [AgentMessage(role: "you", text: RelayProactive.prompt(.checkIn)), AgentMessage(role: "assistant", text: reply)]
      ideas = RelayProactive.ideas(in: reply)
    }
    if CommandLine.arguments.contains("--ui-brok-automatic") {
      // `--ui-brok-automatic`: turns Brok started itself. A webhook, an alert's change and a
      // scheduled request have their “why” line (one with nothing new is hidden); a check-in and
      // the brief, last, are plain messages.
      let stamp = RelayToolHost.stamp(now)
      thread.messages += [
        AgentMessage(role: "you", text: RelayHook.prompt(source: "GitHub", body: #"{"action":"opened","pull_request":"Fix checkout"}"#, key: nil)),
        AgentMessage(role: "assistant", text: "GitHub: a pull request “Fix checkout” was opened."),
        AgentMessage(role: "you", text: RelayWatch.changePrompt(name: "Flight price to Tokyo", before: "$420", now: "$380")),
        AgentMessage(role: "assistant", text: "The flight to Tokyo dropped from $420 to $380, its lowest this month."),
        AgentMessage(role: "you", text: RelayUnattended.prompt(text: "Back up the shop-web database", repeats: .daily, now: stamp)),
        AgentMessage(role: "assistant", text: "NOTHING NEW"),
        AgentMessage(role: "you", text: RelayUnattended.prompt(text: "Check my inbox and tell me what needs me", repeats: .weekdays, now: stamp)),
        AgentMessage(role: "assistant", text: "Two emails need you: Maya asked about the 4 pm review, and Northwind's invoice is due Friday."),
        AgentMessage(role: "you", text: RelayProactive.prompt(.checkIn)),
        AgentMessage(role: "assistant", text: "You have 20 minutes before the design review. Want me to pull up the notes?"),
        AgentMessage(role: "you", text: RelayUnattended.prompt(text: RelayBriefing.text, repeats: .daily, now: stamp)),
        AgentMessage(role: "assistant", text: "Good morning. Two meetings today, the design review at 4 and dinner with Maya at 7. Nothing ran overnight."),
      ]
    }
    if Self.previewDoHere {
      // “Do it here”: the user asked from the page, so Brok asks before it works there.
      thread.messages = [
        AgentMessage(role: "you", text: "Fill in the feedback form on this page with my notes. Do it here."),
        AgentMessage(role: "assistant", text: "I will fill it in on this page once you say yes."),
      ]
      thread.title = "Fill in the feedback form on this page"
    }
    if CommandLine.arguments.drop(while: { $0 != "--ui-setup-offer" }).dropFirst().first == BrokSetup.Topic.files.rawValue {
      // `--ui-setup-offer files`: the person asked about a file while reading is off.
      // A preview keeps gates in memory, so this turns nothing off on disk.
      GateSettings.shared.set(false, forKey: MacFiles.wholeMacKey)
      thread.messages = [
        AgentMessage(role: "you", text: "What does the plan on my Desktop say about the launch date?"),
        AgentMessage(role: "assistant", text: "I can't read your files yet. You can allow it on the card below, and I'll look right after."),
      ]
      thread.title = "The plan on my Desktop"
    }
    if let card = CommandLine.arguments.drop(while: { $0 != "--ui-mac-access-card" }).dropFirst().first {
      // `--ui-mac-access-card waiting|granted`: the chat's Accessibility card, or the line the chat
      // carried on from. Only in memory.
      thread.messages = [
        AgentMessage(role: "you", text: "Turn on Do Not Disturb until 5."),
        AgentMessage(role: "assistant", text: "I need Accessibility to use your Mac. The card below shows how, and I'll carry on once it's on."),
      ]
      if card == "granted" {
        thread.messages += [AgentMessage(role: "you", text: MacAccessWait.followUp),
                            AgentMessage(role: "assistant", text: "Done. Do Not Disturb is on until 5 PM.")]
      } else {
        macAccess = MacAccessWait(chats: [thread.id: .waiting])
      }
      thread.title = "Do Not Disturb until 5"
    }
    if !fresh { agent.conversations.insert(thread, at: 0) }
    let child = AgentRun(
      spec: RunSpec(threadID: "relay-preview-child", provider: .codex, executable: "/usr/bin/false", model: "",
        effort: "medium", mode: .project, projectID: nil, projectName: "shop-web", title: "Fix the failing checkout tests",
        scope: "Synthetic preview", autoRouting: false, grants: RunGrants(edits: true, projectName: "shop-web"),
        limits: RunLimits(hard: nil, idle: 3600)),
      taskID: "relay-preview-task", transcript: [])
    child.phase = "Running the tests"
    if !idle {
      agent.hub.adoptPreview(child)
      state.children = [Child(threadID: "relay-preview-child", edits: true, startedAt: now, chatID: threadID,
                              messageID: thread.messages.first?.id)]
    }
    if guardWork || stoppedReply || (stopIdle && !stopIdleNone) {
      // A second task, so the ⌘Q question and the header both say 2 things.
      let second = AgentRun(
        spec: RunSpec(threadID: "relay-preview-child-2", provider: .claude, executable: "/usr/bin/false", model: "",
          effort: "medium", mode: .project, projectID: nil, projectName: "shop-web", title: "Draft the release notes",
          scope: "Synthetic preview", autoRouting: false, grants: RunGrants(edits: true, projectName: "shop-web"),
          limits: RunLimits(hard: nil, idle: 3600)),
        taskID: "relay-preview-task-2", transcript: [])
      second.phase = "Writing"
      agent.hub.adoptPreview(second)
      state.children.append(Child(threadID: "relay-preview-child-2", edits: true, startedAt: now, chatID: threadID,
                                  messageID: thread.messages.first?.id))
    }
    activity = [
      Activity(text: "Ran a Calendar script", how: .auto),
      Activity(text: "Asked Codex to work on shop-web: Fix the failing checkout tests", how: .auto),
      Activity(text: "Scheduled “Design review in 15 minutes” for Oct 22 at 3:45 PM", how: .auto),
    ]
    if busy {
      // Brok's own turn, working on a new question; the earlier exchange stays above it.
      let asked = AgentMessage(role: "you", text: "Find me a flight to Tokyo next Friday")
      let turn = AgentRun(
        spec: RunSpec(threadID: threadID, provider: .claude, executable: "/usr/bin/false", model: "",
          effort: "medium", mode: .anywhere, projectID: nil, projectName: nil, title: "Brok · Reply",
          scope: "Synthetic preview", autoRouting: false, grants: RunGrants(), limits: RunLimits(hard: nil, idle: 3600),
          relay: true),
        taskID: "relay-preview-turn", transcript: (agent.conversations.first { $0.id == threadID }?.messages ?? []) + [asked])
      turn.phase = "Checking flights…"
      // Its trail above the reply: what it used so far, the newest still going.
      turn.record.startedAt = now.addingTimeInterval(-19)
      let seeded: [(String, [String: Any], TimeInterval)] = [
        ("recall", ["query": "travel"], -17), ("files_find", ["query": "passport"], -14),
        ("WebSearch", [:], -9), ("navigate", ["url": "https://www.google.com/travel/flights"], -4),
      ]
      turn.steps = seeded.map { tool, arguments, seconds in
        let label = tool == "WebSearch" ? "Searched the web for “flights to Tokyo”" : AgentStep.label(tool: tool, arguments: arguments)
        return AgentStep(time: now.addingTimeInterval(seconds), tool: tool, label: label)
      }
      agent.hub.adoptPreview(turn)
      pending = ["also check trains"]
    }
    if stoppedReply { stopNotice = .stoppedReply(working: 2) }
    if stopIdle { stopNotice = .idle(working: stopIdleNone ? 0 : 2) }
    if taskCards { previewFinishedTasks(chat: thread, now: now) }
    if directNeeds {
      let waiting = AgentRun(
        spec: RunSpec(threadID: "relay-preview-direct", provider: .claude, executable: "/usr/bin/false", model: "",
          effort: "medium", mode: .project, projectID: nil, projectName: "shop-web", title: "Compare the two pricing pages",
          scope: "Synthetic preview", autoRouting: false, grants: RunGrants(projectName: "shop-web"),
          limits: RunLimits(hard: nil, idle: 3600)),
        taskID: "relay-preview-direct-task", transcript: [])
      waiting.record.outcome = .waiting
      waiting.record.endedAt = now.addingTimeInterval(-60)
      agent.hub.adoptPreview(waiting)
    }
    if Self.previewDoHere {
      let card = CurrentPageContext.workHereCard(title: "Workspace design notes")
      approvals = [Approval(title: card.title, detail: card.detail, button: card.button, threadID: threadID) { _ in }]
    }
    if toast {
      let several = toastArgument == "several"
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { BrokFinishToast.preview(several: several) }
    }
    // The quit and close questions keep the chat plain behind them: no approval or form waits.
    if Self.previewHint == .asksBefore {
      answered = [AnsweredApproval(id: UUID(), title: "Click “Archive” in Notes?", allowed: true, at: now, threadID: threadID)]
    }
    if Self.previewHint == nil, !fresh, !guardWork, !guardRequest, !chatOnly, !busy, !stoppedReply, !notifyCard, !taskCards, !toast, !directNeeds,
      !stopIdle, !barReply, !offline {
      let send = ApprovalCopy.macStep(kind: "click", label: "Send", app: "Mail")
      // `--ui-question quick|list|typed|steps|answered`: one form in its own style, without the
      // approval; answered shows a form and an approval already answered, as replies.
      let question = CommandLine.arguments.drop(while: { $0 != "--ui-question" }).dropFirst().first
      if question == nil || question == "answered" {
        approvals = [Approval(title: send.title, detail: send.detail, button: "Allow", threadID: threadID) { _ in }]
        // `--ui-routine-approval`: a routine step that only Every step stops, with its one-click switch.
        if CommandLine.arguments.contains("--ui-routine-approval") {
          let click = ApprovalCopy.macStep(kind: "click", label: "New Note", app: "Notes")
          approvals = [Approval(title: click.title, detail: click.detail, button: "Allow", threadID: threadID, routine: true) { _ in }]
        }
        previewApprovals()
      }
      let turn = thread.messages.last(where: { $0.role == "you" })?.id
      switch question {
      case "quick":
        questionForms = [QuestionForm(title: "Before I book the flight", questions: [
          RelayQuestion(id: "cabin", label: "Which cabin?", choices: ["Economy", "Premium economy", "Business"]),
        ], after: turn, threadID: threadID) { _ in }]
      case "list":
        questionForms = [QuestionForm(title: "Two flights fit", questions: [
          RelayQuestion(id: "flight", label: "Which flight?", choices: [
            "TAP · 8:05 to 10:40 — Direct, arrives before lunch · $380",
            "Ryanair · 6:30 to 9:15 — Direct, bags cost extra · $290",
          ]),
        ], after: turn, threadID: threadID) { _ in }]
      case "typed":
        questionForms = [QuestionForm(title: "Before I book the flight", questions: [
          RelayQuestion(id: "notes", label: "Anything the booker should know?"),
        ], after: turn, threadID: threadID) { _ in }]
      case "answered":
        approvals = []
        answeredQuestions = [AnsweredQuestion(
          id: UUID(), items: [
            AnsweredQuestion.Item(question: "Which cabin?", answer: "Economy", choices: ["Economy", "Premium economy", "Business"]),
            AnsweredQuestion.Item(question: "Anything the booker should know?", answer: nil),
          ], at: now, threadID: threadID, after: turn)]
        answered = [AnsweredApproval(id: UUID(), title: send.title, allowed: true, at: now, threadID: threadID)]
      default:
        if CommandLine.arguments.contains("--ui-decision-dock") {
          questionForms = [QuestionForm(title: "Before I book the flight", questions: [
            RelayQuestion(id: "cabin", label: "Which cabin?", choices: ["Economy", "Premium economy", "Business"]),
          ], after: turn, threadID: threadID, askedAt: now.addingTimeInterval(2)) { _ in }]
        } else if !Self.previewApprovalOnly {
          questionForms = [QuestionForm(title: "Before I book the flight", questions: [
            RelayQuestion(id: "cabin", label: "Which cabin?", choices: ["Economy", "Premium", "Business"]),
            RelayQuestion(id: "notes", label: "Anything the booker should know?"),
          ], after: turn, threadID: threadID) { _ in }]
        }
      }
    }
  }
  /// `--ui-brok-task-cards`: four tasks this chat started that have finished (in memory only):
  /// done with its summary, failed, stopped, and one from an earlier launch with no record left.
  private func previewFinishedTasks(chat: Conversation, now: Date) {
    let anchor = chat.messages.first?.id
    let rows: [(String, Provider, String, RunRecord.Outcome, String?)] = [
      ("relay-preview-done", .codex, "Fix the failing checkout tests", .done, "The tests pass now. Codex changed 2 files."),
      ("relay-preview-failed", .claude, "Update the pricing page copy", .stuck, nil),
      ("relay-preview-stopped", .codex, "Rename the checkout events", .stopped, nil),
    ]
    state.children = []
    for (index, row) in rows.enumerated() {
      let run = AgentRun(
        spec: RunSpec(threadID: row.0, provider: row.1, executable: "/usr/bin/false", model: "", effort: "medium",
          mode: .project, projectID: nil, projectName: "shop-web", title: row.2, scope: "Synthetic preview",
          autoRouting: false, grants: RunGrants(edits: true, projectName: "shop-web"), limits: RunLimits(hard: nil, idle: 3600)),
        taskID: "relay-preview-task-\(index)", transcript: [])
      run.record.startedAt = now.addingTimeInterval(-Double(5 + index * 7) * 60)
      run.record.endedAt = now.addingTimeInterval(-Double(2 + index * 7) * 60)
      run.record.outcome = row.3
      run.reportedSummary = row.4
      if row.3 == .stuck { run.error = "Synthetic preview failure" }
      agent.hub.adoptPreview(run)
      state.children.append(Child(threadID: row.0, edits: true, startedAt: run.record.startedAt, chatID: threadID, messageID: anchor))
    }
    // A task from an earlier launch: its chat is saved, its run long gone.
    let yesterday = now.addingTimeInterval(-30 * 3600)
    var earlier = Conversation(
      id: "relay-preview-earlier", title: "Draft the release notes",
      messages: [AgentMessage(role: "you", text: "Draft the release notes"), AgentMessage(role: "assistant", text: "Here is a draft.")],
      provider: .claude, mode: .project, projectID: nil, remoteID: nil, scope: "", updatedAt: yesterday)
    earlier.lastMessageAt = yesterday
    agent.conversations.append(earlier)
    state.children.insert(Child(threadID: earlier.id, edits: false, startedAt: yesterday, chatID: threadID, messageID: anchor), at: 0)
  }
  /// What `--ui-brok-bar-reply` asked from the bar.
  static let previewBarPrompt = "Remind me at 5 pm to call Maya"
  /// What `--ui-brok-bar-held` asked from the bar with no AI app.
  static let previewHeldPrompt = "What’s on my calendar today?"
  /// A held message, in memory only: `--ui-brok-no-ai` (no AI app, written two minutes ago),
  /// `--ui-brok-offline` (offline, a minute ago), `--ui-brok-held-stale` (no AI app, 45
  /// minutes ago, so it waits for Send now or Discard) and `--ui-brok-bar-held [offline]` (asked
  /// from the bar just now, with no AI app or offline).
  func previewHeld() {
    let arguments = CommandLine.arguments
    guard arguments.contains("--ui-preview") else { return }
    let now = Date()
    if let reason = Self.previewBarHeld {
      held = [Held(message: HeldMessage(text: Self.previewHeldPrompt, at: now, reason: reason))]
    }
    if arguments.contains("--ui-brok-no-ai") {
      held = [Held(message: HeldMessage(text: "What’s on my calendar today?", at: now.addingTimeInterval(-120), reason: .noAI))]
    }
    if arguments.contains("--ui-brok-offline") {
      held = [Held(message: HeldMessage(text: "Also check trains to Kyoto", at: now.addingTimeInterval(-60), reason: .offline))]
    }
    if arguments.contains("--ui-brok-held-stale") {
      held = [Held(message: HeldMessage(text: "What’s on my calendar today?", at: now.addingTimeInterval(-45 * 60), reason: .noAI))]
    }
    // `--ui-brok-limit`: a message the usage limit held, with another AI app it can move to;
    // `--ui-brok-limit-none`: the same with nothing else that can answer, so it offers Connect.
    if arguments.contains("--ui-brok-limit") || arguments.contains("--ui-brok-limit-none") {
      let item = Held(message: HeldMessage(text: "What’s on my calendar today?", at: now, reason: .usageLimit,
                                           threadID: threadID, resetsAt: now.addingTimeInterval(2 * 24 * 3600)), waits: true)
      held = [item]
      if arguments.contains("--ui-brok-limit-none") { elsewhereOffered[item.id] = "" }
    }
  }
  /// The `tasks` preview: its seeded runs are tasks Brok started in its current chat (in memory
  /// only; a preview never saves state.json).
  func previewAdoptTasks(_ ids: [String]) {
    guard CommandLine.arguments.contains("--ui-preview") else { return }
    let now = Date()
    let asked = transcript.first { $0.role == "you" }?.id
    state.children = ids.map { Child(threadID: $0, edits: false, startedAt: now, chatID: threadID, messageID: asked) }
  }
  /// `--ui-brok-approval` and its variants: only approval cards wait (no question form).
  static let previewApprovalOnly = ["--ui-brok-approval", "--ui-brok-approval-denied",
                                    "--ui-brok-approval-remembered", "--ui-brok-start-card",
                                    "--ui-brok-approval-popover", "--ui-brok-consent",
                                    "--ui-brok-bar-approval", "--ui-brok-waiting"]
    .contains { CommandLine.arguments.contains($0) }
  /// `--ui-brok-approval-popover`: the first card's “Change what Brok asks about” is open.
  static let previewLevelsPopover = CommandLine.arguments.contains("--ui-preview")
    && CommandLine.arguments.contains("--ui-brok-approval-popover")
  /// `--ui-brok-approval-popover --ui-brok-level-changed`: the popover after a change, with
  /// its note that the card still waits.
  static let previewLevelChanged = previewLevelsPopover && CommandLine.arguments.contains("--ui-brok-level-changed")
  /// The approval previews: a Calendar card whose Automation permission is undetermined
  /// (`--ui-brok-approval`), denied (`--ui-brok-approval-denied`) or only remembered as
  /// denied while Calendar is closed (`--ui-brok-approval-remembered`), the Start-task card that
  /// may edit or only reads (`--ui-brok-start-card edits|read`), and the consent card
  /// (`--ui-brok-consent`). Only in memory.
  /// A preview's approval cards are synthetic and hold no call, but answering one still does
  /// what a real card does: it closes, the next one shows, the last closes the dock, and the
  /// chat keeps its "You allowed this" line. Nothing runs either way.
  func previewAnswerable() {
    for index in approvals.indices {
      let id = approvals[index].id, title = approvals[index].title, thread = approvals[index].threadID
      approvals[index].answer = { [weak self] human in
        guard let self, approvals.contains(where: { $0.id == id }) else { return }
        approvals.removeAll { $0.id == id }
        answered.append(AnsweredApproval(id: id, title: title, allowed: human == .yes, at: Date(), threadID: thread))
      }
    }
  }
  private func previewApprovals() {
    let arguments = CommandLine.arguments
    let source = """
      tell application "Calendar"
        set todayStart to (current date) - (time of (current date))
        set todayEnd to todayStart + (1 * days)
        get summary of every event of every calendar whose start date ≥ todayStart and start date < todayEnd
      end tell
      """
    let calendar = ApprovalCopy.script(source)
    if arguments.contains("--ui-brok-approval") || arguments.contains("--ui-brok-approval-popover") {
      approvals.append(Approval(title: calendar.title, detail: calendar.detail, button: "Allow", threadID: threadID,
                                more: source, app: "Calendar",
                                automation: .undetermined) { _ in })
    }
    if arguments.contains("--ui-brok-approval-denied") {
      approvals = [Approval(title: calendar.title, detail: calendar.detail, button: "Allow", threadID: threadID,
                            more: source, app: "Calendar",
                            automation: .denied) { _ in }]
    }
    if arguments.contains("--ui-brok-approval-remembered") {
      // Calendar is closed, so macOS cannot say; Brok remembers a refused run: a hint, with Allow.
      approvals = [Approval(title: calendar.title, detail: calendar.detail, button: "Allow", threadID: threadID,
                            more: source, app: "Calendar",
                            automation: .denied, automationLive: false) { _ in }]
    }
    if let index = arguments.firstIndex(of: "--ui-brok-start-card") {
      let variant = arguments.indices.contains(index + 1) ? arguments[index + 1] : "edits"
      let card = ApprovalCopy.startTask(provider: "Codex", destination: "project", place: "shop-web",
                                        edits: variant != "read",
                                        task: variant == "read" ? "Review the checkout copy" : "Update the checkout copy")
      approvals = [Approval(title: card.title, detail: card.detail, button: "Start", threadID: threadID) { _ in }]
    }
    if arguments.contains("--ui-brok-approval") {
      // One answered card above, collapsed.
      answered = [AnsweredApproval(id: UUID(), title: "Brok wants to read your reminders",
                                   allowed: true, at: Date().addingTimeInterval(-60), threadID: threadID)]
    }
    if arguments.contains("--ui-brok-consent") {
      approvals = []
      consentWaiting = true
    }
  }
}
