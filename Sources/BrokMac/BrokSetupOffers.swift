import BrokKit

/// Ephemeral, host-owned conversation controls. Agent tool arguments select a topic, never a
/// setting value. Actual changes are made only by the person's native card interaction.
@MainActor private final class BrokSetupOffers {
  static let shared = BrokSetupOffers()
  var state = BrokSetup.Offers()
}

extension RelayOrchestrator {
  var setupOffersHere: [BrokSetup.Topic] {
    BrokSetupOffers.shared.state.topic(in: threadID).map { [$0] } ?? []
  }
  var dismissedSetupOffersHere: [BrokSetup.Topic] {
    BrokSetupOffers.shared.state.dismissed(in: threadID)
  }
  func offerSetup(_ topic: BrokSetup.Topic) {
    guard BrokSetupOffers.shared.state.topic(in: threadID) != topic else { return }
    objectWillChange.send()
    BrokSetupOffers.shared.state.offer(topic, in: threadID)
  }
  /// Once the person depends on schedules (a timed request, the morning brief or check-ins),
  /// Open at login is offered in this chat, unless Brok already opens then, this copy cannot,
  /// or they said Not now to it before.
  func offerLoginIfUseful() {
    let scheduled = reminders.contains { $0.action && $0.paused != true } || proactiveLevel != .off
    guard BrokSetup.offersLogin(scheduled: scheduled, opensAtLogin: LoginLaunch.enabled, packaged: LoginLaunch.packaged,
                                  declined: LoginLaunch.declined),
      !dismissedSetupOffersHere.contains(.login) else { return }
    offerSetup(.login)
  }
  func offerFollowIfUseful() {
    guard BrokSetup.offersFollow(on: ScreenTrailWatch.enabled, declined: ScreenTrailWatch.declined,
                                   cardWaiting: !setupOffersHere.isEmpty) else { return }
    offerSetup(.follow)
  }
  /// After a dictation in English that Apple Speech heard: the speech model is offered in this
  /// chat, unless this Mac has it or cannot run it, a setup question or another card is waiting,
  /// or the person said Not now to it before.
  func offerSpeechIfUseful() {
    guard !BrokChatSetup.shared.isActive(in: self),
      BrokSetup.offersSpeech(supported: SpeechEngine.supported, there: SpeechEngine.modelFile() != nil,
                               declined: SpeechModelDownload.declined, cardWaiting: !setupOffersHere.isEmpty)
    else { return }
    offerSetup(.speech)
  }
  func dismissSetupOffer(_ topic: BrokSetup.Topic, declined: Bool = true) {
    guard BrokSetupOffers.shared.state.topic(in: threadID) == topic else { return }
    objectWillChange.send()
    BrokSetupOffers.shared.state.dismiss(topic, in: threadID, declined: declined)
  }
}
