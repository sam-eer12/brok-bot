import AppKit
import Foundation
import BrokKit

/// Connected apps through Composio: the person's Composio key in this Mac's Keychain and the
/// calls Brok makes with it (REST API v3.1, `x-api-key`; docs.composio.dev/reference). The key
/// goes only into the request header: never into a prompt, a tool result, a log or a file.
/// Composio holds the app sign-ins; Brok lists the accounts under one user id of its own.
@MainActor final class ComposioApps: ObservableObject {
  static let shared = ComposioApps()
  nonisolated static let switchKey = "brok.composio"
  /// The switch stands for the key: on only after a pasted key answered, off when it is removed.
  /// So no launch, turn or tool listing reads the Keychain.
  nonisolated static var available: Bool { GateSettings.shared.bool(forKey: switchKey) }
  /// "Read and change": off means Brok only reads; every change still asks when it is on.
  nonisolated static let changesKey = "brok.composio.changes"
  /// "Scheduled tasks may use this": off by default; on, scheduled runs may only read.
  nonisolated static let unattendedKey = "brok.connections.connectedApps.scheduled"
  /// Tool slugs the person blocked; they are not listed and are refused.
  nonisolated static let blockedKey = "brok.composio.blocked"
  nonisolated static var changesAllowed: Bool { GateSettings.shared.bool(forKey: changesKey) }
  nonisolated static var unattendedAllowed: Bool { GateSettings.shared.bool(forKey: unattendedKey) }
  nonisolated static var blocked: [String] {
    Array(Set((GateSettings.shared.stringArray(forKey: blockedKey) ?? []).compactMap(ConnectedApps.toolSlug))).sorted()
  }
  nonisolated static func setBlocked(_ slugs: [String]) {
    GateSettings.shared.set(Array(Set(slugs.compactMap(ConnectedApps.toolSlug))).sorted(), forKey: blockedKey)
  }
  static let base = "https://backend.composio.dev/api/v3.1"
  /// The user id Brok's connections live under in the person's Composio project.
  static let userID = "brok"
  private static let item = KeychainItem(service: "brok.composio", account: "api-key")
  /// No cookies, no cache, no redirect: the key header never reaches another host.
  private static let session = EphemeralHTTP.session(resourceTimeout: 90)

  @Published private(set) var on = ComposioApps.available
  @Published private(set) var accounts: [ConnectedApps.Account] = []
  /// All toolkits (apps) Composio offers for this project (`GET /toolkits?sort_by=usage`), cached
  /// in Composio's usage/popularity order for sectioned Marketplace browsing & search.
  @Published private(set) var toolkits: [ConnectedApps.Toolkit] = []
  /// Official categories from Composio (`GET /toolkits/categories`).
  @Published private(set) var categories: [ConnectedApps.ToolkitCategory] = []
  @Published private(set) var loadingToolkits = false
  @Published private(set) var totalToolkits = 0
  @Published private(set) var catalogError: String?
  /// The app whose hosted sign-in is open in the person's browser.
  @Published private(set) var waitingFor: String?
  /// Last connection error per toolkit slug, cleared on retry or disconnect.
  @Published private(set) var connectionErrors: [String: String] = [:]

  func displayName(_ slug: String) -> String { ConnectedApps.name(slug, in: toolkits) }
  func toolkit(_ slug: String) -> ConnectedApps.Toolkit? {
    toolkits.first { $0.slug == slug }
  }
  /// The key once read or saved; `.some(nil)` is a failed read, kept until Settings opens again.
  private var key: String??
  /// Bumped by Turn off, so a Keychain read still in flight then does not cache the key again.
  private var generation = 0
  /// Bumped when cancelling or switching a pending browser sign-in poll.
  private var connectGeneration = 0
  /// Shared in-flight catalog fetch so multiple callers await the same request without racing.
  private var catalogTask: Task<Void, Error>?

  // MARK: the key

  private func apiKey() async throws -> String {
    switch key {
    case .some(.some(let cached)): return cached
    case .some(.none): throw BrokError.invalid(Self.unreadable)
    case .none: break
    }
    let item = Self.item
    let started = generation
    // Off the main thread: the Keychain can show a dialog, and nothing may wait on one here.
    let read: String? = await withCheckedContinuation { (done: CheckedContinuation<String?, Never>) in
      DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: item.read()) }
    }
    guard generation == started else { throw BrokError.invalid(ConnectedApps.offMessage) }
    if key == nil { key = .some(read) }
    guard let value = key ?? nil else { throw BrokError.invalid(Self.unreadable) }
    return value
  }
  static let unreadable =
    "Brok could not read the Composio key from the Keychain. The user can paste it again in Marketplace › Your apps."
  /// Marketplace › Your apps opened: the next call reads the Keychain again after a failed read.
  func forgetFailedRead() {
    if case .some(nil) = key { key = nil }
  }
  /// Checks the pasted key with one listing, then keeps it in the Keychain (this device only) and
  /// turns connected apps on. A key that does not answer is not saved.
  func turnOn(key raw: String) async throws {
    let pasted = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !pasted.isEmpty, !pasted.contains(where: \.isWhitespace) else {
      throw BrokError.invalid("Paste the whole key, without spaces.")
    }
    let listed = try await call("GET", "/connected_accounts", query: accountQuery, key: pasted)
    guard Self.item.replace(with: pasted) else { throw BrokError.invalid("The key could not be saved in the Keychain.") }
    key = .some(pasted)
    accounts = Self.accounts(listed)
    catalogError = nil
    connectionErrors = [:]
    GateSettings.shared.set(true, forKey: Self.switchKey)
    on = true
    Task { [weak self] in try? await self?.refreshToolkits() }
  }
  /// Forgets the key on this Mac and sets its permissions back to read only, never unattended.
  /// The apps stay connected at Composio until disconnected there or here.
  /// False when the Keychain kept the item; everything else is off either way.
  @discardableResult func turnOff() -> Bool {
    let removed = Self.item.replace(with: nil)
    generation += 1
    connectGeneration += 1
    catalogTask?.cancel()
    catalogTask = nil
    GateSettings.shared.set(false, forKey: Self.changesKey)
    GateSettings.shared.set(false, forKey: Self.unattendedKey)
    key = nil
    accounts = []
    refreshedAt = nil
    toolCache = [:]
    toolkits = []
    categories = []
    totalToolkits = 0
    catalogError = nil
    waitingFor = nil
    connectionErrors = [:]
    GateSettings.shared.set(false, forKey: Self.switchKey)
    on = false
    return removed
  }

  /// Cancels any active browser sign-in wait so the user can connect a different app immediately.
  func cancelConnect() {
    connectGeneration += 1
    waitingFor = nil
  }

  func clearConnectionError(for slug: String) {
    connectionErrors[slug] = nil
  }

  // MARK: accounts

  private var accountQuery: [URLQueryItem] {
    [URLQueryItem(name: "user_ids", value: Self.userID), URLQueryItem(name: "limit", value: "100")]
  }
  private static func accounts(_ listed: [String: Any]) -> [ConnectedApps.Account] {
    (listed["items"] as? [[String: Any]] ?? []).compactMap(ConnectedApps.Account.init)
  }
  func refresh() async throws {
    let listed = try await call("GET", "/connected_accounts", query: accountQuery)
    accounts = Self.accounts(listed)
    refreshedAt = Date()
    for account in accounts where account.status == "EXPIRED" || account.status == "FAILED" {
      RelayOrchestrator.shared?.needsRepair(
        "composio-\(account.id)-\(account.status)",
        "The connected app \(account.app) says “\(account.statusWords)”. Fix: connect it again in Marketplace › Your apps.")
    }
    if toolkits.isEmpty && !loadingToolkits {
      Task { [weak self] in try? await self?.refreshToolkits() }
    }
  }

  /// Loads accounts, categories, and the full toolkit catalog when entering the Marketplace.
  func ensureCatalogLoaded() async {
    guard on else { return }
    forgetFailedRead()
    do {
      try await refresh()
    } catch {
      if toolkits.isEmpty { catalogError = error.localizedDescription }
    }
    if toolkits.isEmpty {
      try? await refreshToolkits()
    }
  }

  /// Reloads accounts, categories, and the full toolkit catalog from Composio.
  func refreshCatalog() async throws {
    guard on else { return }
    forgetFailedRead()
    catalogError = nil
    try await refresh()
    try await refreshToolkits()
  }

  /// Loads the full catalog of apps (toolkits) and categories available through Composio
  /// (`GET /toolkits/categories` and `GET /toolkits?sort_by=usage`), paginating so users can
  /// browse every section and connect to any app Composio offers.
  func refreshToolkits() async throws {
    guard on else { return }
    if let existing = catalogTask {
      try await existing.value
      return
    }
    let started = generation
    loadingToolkits = true
    catalogError = nil
    let task = Task { @MainActor [weak self] () throws in
      guard let self else { return }
      defer {
        self.loadingToolkits = false
        self.catalogTask = nil
      }
      do {
        if let catListed = try? await self.call("GET", "/toolkits/categories", query: [URLQueryItem(name: "limit", value: "200")]) {
          guard self.generation == started, self.on else { return }
          let parsedCategories = (catListed["items"] as? [[String: Any]] ?? []).compactMap(ConnectedApps.ToolkitCategory.init)
          if !parsedCategories.isEmpty { self.categories = parsedCategories }
        }
        var ordered: [ConnectedApps.Toolkit] = []
        var seen: Set<String> = []
        var cursor: String? = nil
        var reportedTotal = 0
        for _ in 0..<10 {
          try Task.checkCancellation()
          guard self.generation == started, self.on else { return }
          var query = [
            URLQueryItem(name: "limit", value: "1000"),
            URLQueryItem(name: "sort_by", value: "usage"),
          ]
          if let cursor, !cursor.isEmpty { query.append(URLQueryItem(name: "cursor", value: cursor)) }
          let listed = try await self.call("GET", "/toolkits", query: query)
          let items = (listed["items"] as? [[String: Any]] ?? []).compactMap(ConnectedApps.Toolkit.init)
          for item in items where seen.insert(item.slug).inserted {
            ordered.append(item)
          }
          if let total = listed["total_items"] as? Int { reportedTotal = max(reportedTotal, total) }
          let next = listed["next_cursor"] as? String
          if next == nil || next?.isEmpty == true || items.isEmpty { break }
          cursor = next
        }
        guard self.generation == started, self.on else { return }
        self.toolkits = ordered
        self.totalToolkits = max(reportedTotal, self.toolkits.count)
        self.catalogError = nil
      } catch is CancellationError {
        return
      } catch {
        if self.generation == started && self.on {
          self.catalogError = error.localizedDescription
        }
        throw error
      }
    }
    catalogTask = task
    try await task.value
  }

  /// Queries Composio's live `/toolkits?search=` endpoint and merges any new results into the
  /// cached catalog while preserving usage ordering.
  func searchToolkits(_ raw: String) async throws -> [ConnectedApps.Toolkit] {
    guard on else { return [] }
    let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !q.isEmpty else { return toolkits }
    let listed = try await call(
      "GET", "/toolkits",
      query: [URLQueryItem(name: "search", value: String(q.prefix(120))), URLQueryItem(name: "limit", value: "100")])
    let found = (listed["items"] as? [[String: Any]] ?? []).compactMap(ConnectedApps.Toolkit.init)
    if !found.isEmpty {
      var updated = toolkits
      var indexBySlug = Dictionary(uniqueKeysWithValues: updated.enumerated().map { ($0.element.slug, $0.offset) })
      for item in found {
        if let idx = indexBySlug[item.slug] {
          updated[idx] = item
        } else {
          indexBySlug[item.slug] = updated.count
          updated.append(item)
        }
      }
      toolkits = updated
      totalToolkits = max(totalToolkits, toolkits.count)
    }
    return found
  }

  /// Connects one app: accepts either a Composio toolkit slug or display name, finds or makes its
  /// auth config, asks Composio for a hosted sign-in link, opens it in the person's default browser
  /// (never an agent tab), and watches the new account for up to five minutes.
  func connect(app raw: String) async throws {
    guard let app = ConnectedApps.resolveSlug(raw, in: toolkits) else {
      throw BrokError.invalid("Type the app's name or Composio slug, such as linear, jira, or googledrive.")
    }
    if let meta = toolkit(app), meta.noAuth {
      let msg = "\(meta.name) does not require authentication."
      connectionErrors[app] = msg
      throw BrokError.invalid(msg)
    }
    if waitingFor == app { return }
    connectGeneration += 1
    let attempt = connectGeneration
    connectionErrors[app] = nil
    waitingFor = app
    defer {
      if connectGeneration == attempt && waitingFor == app { waitingFor = nil }
    }
    do {
      let config = try await authConfig(app)
      let body = try JSONSerialization.data(withJSONObject: ["auth_config_id": config, "user_id": Self.userID])
      let link = try await call("POST", "/connected_accounts/link", body: body)
      let created = ConnectedApps.accountID(link["connected_account_id"] as? String)
      if let address = link["redirect_url"] as? String, let url = URL(string: address),
        url.scheme?.lowercased() == "https", url.host != nil
      {
        guard NSWorkspace.shared.open(url) else { throw BrokError.invalid("Brok could not open your browser.") }
        for _ in 0..<100 {
          try? await Task.sleep(nanoseconds: 3_000_000_000)
          guard on, connectGeneration == attempt, waitingFor == app else { return }
          try? await refresh()
          if let created, let account = accounts.first(where: { $0.id == created }), !account.pending {
            if account.active { return }
            throw BrokError.invalid(account.statusWords)
          }
        }
        return
      }
      // Some Composio toolkits activate immediately without a browser redirect.
      try? await refresh()
      if let created, let account = accounts.first(where: { $0.id == created }), account.active { return }
      throw BrokError.invalid("Composio did not send a sign-in link for \(displayName(app)).")
    } catch {
      if connectGeneration == attempt {
        connectionErrors[app] = error.localizedDescription
      }
      throw error
    }
  }
  /// The person's own enabled auth config for the app, else a new Composio-managed one, else a
  /// custom user-supplied auth config (API key, bearer token, basic auth, or DCR OAuth) so
  /// Composio's hosted Connect Link collects the credentials securely.
  private func authConfig(_ app: String) async throws -> String {
    let listed = try await call(
      "GET", "/auth_configs", query: [URLQueryItem(name: "toolkit_slug", value: app), URLQueryItem(name: "limit", value: "50")])
    let ready = (listed["items"] as? [[String: Any]] ?? []).first {
      ($0["status"] as? String)?.uppercased() == "ENABLED"
        && ConnectedApps.appSlug(($0["toolkit"] as? [String: Any])?["slug"] as? String) == app
    }
    if let id = ConnectedApps.accountID(ready?["id"] as? String) { return id }

    let meta = toolkit(app)
    let tryManaged = meta == nil || !(meta?.managedAuthSchemes.isEmpty ?? true) || meta?.preferredCustomAuthScheme == nil
    var managedError: Error?
    if tryManaged {
      do {
        let body = try JSONSerialization.data(withJSONObject: [
          "toolkit": ["slug": app], "auth_config": ["type": "use_composio_managed_auth"],
        ])
        let made = try await call("POST", "/auth_configs", body: body)
        if let id = ConnectedApps.accountID(((made["auth_config"] as? [String: Any])?["id"] as? String) ?? (made["id"] as? String)) {
          return id
        }
      } catch {
        managedError = error
      }
    }

    if let scheme = meta?.preferredCustomAuthScheme {
      let body = try JSONSerialization.data(withJSONObject: [
        "toolkit": ["slug": app],
        "auth_config": [
          "type": "use_custom_auth",
          "auth_scheme": scheme,
          "credentials": [String: String](),
        ],
      ])
      let made = try await call("POST", "/auth_configs", body: body)
      if let id = ConnectedApps.accountID(((made["auth_config"] as? [String: Any])?["id"] as? String) ?? (made["id"] as? String)) {
        return id
      }
    }

    if let managedError { throw managedError }
    throw BrokError.invalid("Composio has no ready sign-in for \(displayName(app)). Set one up in Composio's dashboard, then connect again.")
  }
  /// Disconnect: Composio deletes the account and revokes its sign-in at the app.
  func disconnect(_ account: ConnectedApps.Account) async throws {
    _ = try await call(
      "DELETE", "/connected_accounts/\(account.id)", query: [URLQueryItem(name: "revoke_on_delete", value: "true")])
    accounts.removeAll { $0.id == account.id }
    try? await refresh()
  }
  /// The account a call uses: the one named, else the app's only connected one. A listing under
  /// a minute old picks it, so a burst of calls does not list every account each time; `fresh`
  /// (a write's check after its card) always asks Composio, and a missing or not-ready account
  /// is always looked up again before it is refused.
  func account(app: String, id: String?, fresh: Bool = false) async throws -> ConnectedApps.Account {
    let age = refreshedAt.map { Date().timeIntervalSince($0) } ?? .infinity
    let known = accounts.contains { $0.app == app && $0.active && (id == nil || $0.id == id) }
    if fresh || age > Self.accountsFor || !known {
      do {
        try await refresh()
      } catch {
        // Composio did not answer the listing: an account seen ready in the last few minutes still
        // serves a read; anything else, or a write's check, fails as before.
        guard !fresh, known, age <= Self.accountsKept else { throw error }
      }
    }
    let mine = accounts.filter { $0.app == app }
    if let id {
      guard let named = mine.first(where: { $0.id == id }) else {
        throw BrokError.invalid("That account is not one of the user's \(ConnectedApps.name(app)) accounts. List them with connected_app_tools.")
      }
      guard named.active else { throw BrokError.invalid("That \(ConnectedApps.name(app)) account is not ready: \(named.statusWords).") }
      return named
    }
    let ready = mine.filter(\.active)
    guard ready.count == 1, let only = ready.first else {
      throw BrokError.invalid(ready.isEmpty
        ? ConnectedApps.noAccountMessage(app)
        : "The user has \(ready.count) \(ConnectedApps.name(app)) accounts. Pass account, from connected_app_tools.")
    }
    return only
  }
  /// How long a listing picks accounts without asking again, and how long one still serves a
  /// read when Composio does not answer.
  static let accountsFor: TimeInterval = 60
  static let accountsKept: TimeInterval = 600
  /// When `accounts` was last listed.
  private var refreshedAt: Date?
  /// Tool definitions read in the last few minutes, by slug. A write reads its tool fresh after
  /// its card, so the version it runs is the one Composio holds then.
  private var toolCache: [String: (tool: ConnectedApps.Tool, at: Date)] = [:]
  static let toolsFor: TimeInterval = 300

  /// The app a call names, as Composio's slug: a slug, an app's name ("Google Drive"), or, when
  /// it is missing or names no app, the app the tool's slug starts with.
  func resolveApp(_ raw: String?, tool: String?) -> String? {
    let connected = Array(Set(accounts.map(\.app)))
    if let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
      let lower = raw.lowercased()
      let compact = lower.filter { $0.isLetter || $0.isNumber }
      if let mine = connected.first(where: {
        $0 == lower || ConnectedApps.name($0, in: toolkits).lowercased() == lower || $0.filter { $0.isLetter || $0.isNumber } == compact
      }) {
        return mine
      }
      if let found = ConnectedApps.resolveSlug(raw, in: toolkits), connected.contains(found) || tool == nil { return found }
    }
    if let tool, let owner = ConnectedApps.app(ofTool: tool, among: connected) { return owner }
    if let raw, let found = ConnectedApps.resolveSlug(raw, in: toolkits) { return found }
    // An app not connected yet, named only by its tool: its account is asked for by name.
    return tool.flatMap { ConnectedApps.app(ofTool: $0, among: toolkits.map(\.slug) + ConnectedApps.suggested.map(\.slug)) }
  }

  // MARK: tools

  func tools(app: String, query: String?, cursor: String? = nil) async throws -> (tools: [ConnectedApps.Tool], total: Int, next: String?) {
    var items = [URLQueryItem(name: "toolkit_slug", value: app), URLQueryItem(name: "limit", value: String(ConnectedApps.listLimit))]
    if let query = query?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty {
      items.append(URLQueryItem(name: "query", value: String(query.prefix(200))))
    }
    if let cursor, !cursor.isEmpty {
      guard cursor.utf8.count <= 2048 else { throw BrokError.invalid("Invalid tool cursor.") }
      items.append(URLQueryItem(name: "cursor", value: cursor))
    }
    let listed = try await call("GET", "/tools", query: items)
    let blocked = Set(Self.blocked)
    let tools = (listed["items"] as? [[String: Any]] ?? []).compactMap(ConnectedApps.Tool.init)
      .filter { $0.app == app && !blocked.contains($0.slug) }
    return (tools, max(listed["total_items"] as? Int ?? tools.count, tools.count), listed["next_cursor"] as? String)
  }
  /// Composio's current definition of one tool: what the classifier and the card read. One read in
  /// the last few minutes serves again unless `fresh`.
  func tool(_ slug: String, fresh: Bool = false) async throws -> ConnectedApps.Tool {
    if !fresh, let cached = toolCache[slug], Date().timeIntervalSince(cached.at) < Self.toolsFor { return cached.tool }
    let raw = try await call("GET", "/tools/\(slug)")
    guard let tool = ConnectedApps.Tool(raw) else {
      throw BrokError.invalid("Composio has no tool \(slug). Call connected_app_tools with the app and a query (such as \"send email\") for the right slug.")
    }
    toolCache[slug] = (tool, Date())
    return tool
  }
  /// Runs a tool for one account, at the version that was checked, with `exact` (the JSON text
  /// the card showed) spliced in as the arguments byte for byte. A read is tried again when
  /// Composio is busy or out of reach; a write never is.
  func execute(_ tool: ConnectedApps.Tool, account: ConnectedApps.Account, exact: String, authorize: @escaping @MainActor () throws -> Void) async throws -> [String: Any] {
    var head: [String: Any] = ["connected_account_id": account.id, "user_id": Self.userID]
    if !tool.version.isEmpty { head["version"] = tool.version }
    let body = String(jsonString(head).dropLast()) + ",\"arguments\":" + exact + "}"
    return try await call(
      "POST", "/tools/execute/\(tool.slug)", body: Data(body.utf8), authorize: authorize, retries: tool.kind == .read ? 2 : 0)
  }

  // MARK: requests

  /// One request with the key in its header. Paths are built only from checked slugs and ids.
  /// Errors name the status and Composio's message, redacted, with the key scrubbed out.
  /// `retries`: how many more tries when Composio is busy (429, 5xx) or out of reach, a second
  /// apart and then longer; a listing gets two, a write's execute none. `authorize` runs again
  /// before every try, so a stopped task never sends a later one.
  private func call(
    _ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil, key given: String? = nil,
    authorize: (@MainActor () throws -> Void)? = nil, retries: Int? = nil
  ) async throws -> [String: Any] {
    let tries = 1 + max(0, retries ?? (method == "GET" ? 2 : 0))
    var attempt = 0
    while true {
      attempt += 1
      do {
        return try await callOnce(method, path, query: query, body: body, key: given, authorize: authorize)
      } catch is Busy where attempt < tries {
        do { try await Task.sleep(nanoseconds: UInt64(attempt) * 1_200_000_000) } catch { throw Refusal(status: 0, message: "Stopped before it was sent.") }
      } catch let busy as Busy {
        throw busy.error
      }
    }
  }
  /// A try that may go again: Composio busy or out of reach. `error` is what the caller hears.
  private struct Busy: Error { let error: Error }
  private func callOnce(
    _ method: String, _ path: String, query: [URLQueryItem], body: Data?, key given: String?,
    authorize: (@MainActor () throws -> Void)?
  ) async throws -> [String: Any] {
    // Failures before the request leaves are status 0: nothing was sent.
    let key: String
    if let given {
      key = given
    } else {
      do { key = try await apiKey() } catch { throw Refusal(status: 0, message: error.localizedDescription) }
    }
    guard var parts = URLComponents(string: Self.base + path) else { throw Refusal(status: 0, message: "Bad Composio address.") }
    if !query.isEmpty { parts.queryItems = query }
    guard let url = parts.url else { throw Refusal(status: 0, message: "Bad Composio address.") }
    var request = URLRequest(url: url, timeoutInterval: 60)
    request.httpMethod = method
    request.setValue(key, forHTTPHeaderField: "x-api-key")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let body {
      request.httpBody = body
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    // After credential awaits, immediately before transport dispatch. A step stopped here was
    // never sent: it did not run (`Refusal.turnedDown`), not an unknown outcome.
    do {
      try Task.checkCancellation()
      try authorize?()
    } catch is CancellationError {
      throw Refusal(status: 0, message: "Stopped before it was sent.")
    }
    let reply: (Data, URLResponse)
    do {
      reply = try await Self.session.data(for: request)
    } catch {
      let failure = BrokError.invalid("Brok could not reach Composio: \(error.localizedDescription)")
      // Out of reach before an answer: another try only where the caller allows one.
      if (error as? URLError).map({ Self.transient.contains($0.code) }) == true { throw Busy(error: failure) }
      throw failure
    }
    let (data, response) = reply
    guard let http = response as? HTTPURLResponse else { throw BrokError.invalid("No answer from Composio.") }
    guard data.count <= 8 * 1_048_576 else { throw BrokError.invalid("Composio's answer was too large.") }
    let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    guard (200..<300).contains(http.statusCode) else {
      let said = ((object["error"] as? [String: Any])?["message"] as? String) ?? ""
      let shown = AgentPrivacy.redact(said.replacingOccurrences(of: key, with: AgentPrivacy.replacement), limit: 300)
      switch http.statusCode {
      case 401:
        if given == nil {
          RelayOrchestrator.shared?.needsRepair(
            "composio-key", "Composio no longer accepts the saved key, so connected apps stop working. Fix: paste a new key in Marketplace › Your apps.")
        }
        throw Refusal(status: 401, message: "Composio did not accept the key.")
      case 429:
        throw Busy(error: Refusal(status: 429, message: "Composio is limiting requests right now. Try again in a minute."))
      default:
        // Composio's message can echo the app's own words: fenced as untrusted.
        let echoed: String = shown.isEmpty ? "." : ": \(UntrustedText.outside("connected_app", shown))"
        let refusal = Refusal(status: http.statusCode, message: "Composio answered \(http.statusCode)\(echoed)")
        if [500, 502, 503, 504].contains(http.statusCode) { throw Busy(error: refusal) }
        throw refusal
      }
    }
    return object
  }
  /// Transport failures that leave nothing sent or answered, worth one more try.
  private static let transient: Set<URLError.Code> = [
    .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost, .dnsLookupFailed, .cannotFindHost,
  ]
  /// Composio answered with an error status, or (status 0) the request never left. A 4xx other
  /// than a timeout means it was turned down, so a write it carried did not run; anything else
  /// leaves that unknown.
  struct Refusal: LocalizedError {
    let status: Int
    let message: String
    var errorDescription: String? { message }
    var turnedDown: Bool { status == 0 || ((400..<500).contains(status) && status != 408) }
  }
}

extension BrowserModel {
  /// connected_app_tools and connected_app_call, for Brok's own run only.
  /// - Unattended: nothing in a webhook run; nothing at all unless "Scheduled tasks may use this"
  ///   is on, and then reads only.
  /// - Reads run like a page read.
  /// - A write needs "Read and change", the main assistant acting and a pinned tool version. Its
  ///   arguments must pass redaction unchanged, and it follows the run's own level: a card binds
  ///   the account, tool, version and exact arguments, and is deferred when nobody is there.
  ///   Every write counts first; past `ConnectedApps.writeLimit` a level that asks allows more first.
  ///   Both answers go to agent history, failing closed. A write is never retried; a lost answer
  ///   reports that it is unknown whether it ran.
  func connectedApp(
    _ name: String, task id: String, operationID: UUID, arguments a: [String: Any]
  ) async throws -> [String: Any] {
    guard ComposioApps.available else { throw BrokError.invalid(ConnectedApps.offMessage) }
    let unattended = isUnattended(task: id)
    let authorityRelay = relayTask(id, tasks[id]) ?? RelayOrchestrator.shared
    let actionEpoch = authorityRelay?.actionEpoch
    // Brok reuses a task across turns; a still-present task is not the original run.
    guard let dispatchRun = agentTabs.hub?.runs.first(where: { $0.taskID == id && $0.isActive }) else {
      throw BrokError.invalid("The task has no active run")
    }
    if unattended {
      guard !webhookRun(task: id) else { throw BrokError.invalid(ConnectedApps.webhookMessage) }
      guard ComposioApps.unattendedAllowed else { throw BrokError.invalid(ConnectedApps.unattendedOffMessage) }
    }
    let apps = ComposioApps.shared
    if name == ConnectedApps.listTool {
      let rawApp = (a["app"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
      let rawTool = (a["tool"] as? String).flatMap { $0.isEmpty ? nil : $0 }
      guard !rawApp.isEmpty || rawTool != nil else {
        try await apps.refresh()
        return ConnectedApps.accountListing(apps.accounts, actsIn: actsInApp(taskID: id))
      }
      if apps.accounts.isEmpty { try? await apps.refresh() }
      guard let app = ConnectedApps.appSlug(apps.resolveApp(rawApp, tool: rawTool.flatMap(ConnectedApps.toolSlug))) else {
        throw BrokError.invalid("app is a slug or name from connected_app_tools.")
      }
      if let rawTool {
        guard let slug = ConnectedApps.toolSlug(rawTool) else { throw BrokError.invalid("tool is a tool's slug.") }
        guard !ComposioApps.blocked.contains(slug) else { throw BrokError.invalid(ConnectedApps.blockedMessage(slug)) }
        let tool = try await apps.tool(slug)
        guard tool.app == app else { throw BrokError.invalid(Self.otherApp(slug, owner: tool.app, asked: app)) }
        return ConnectedApps.toolDetail(tool)
      }
      let listed = try await apps.tools(app: app, query: a["query"] as? String, cursor: a["cursor"] as? String)
      var page = ConnectedApps.toolListing(listed.tools, total: listed.total)
      if let next = listed.next, !next.isEmpty { page["next_cursor"] = next }
      return page
    }
    guard let slug = ConnectedApps.toolSlug(a["tool"] as? String) else {
      throw BrokError.invalid("tool is a tool's slug from connected_app_tools.")
    }
    if apps.accounts.isEmpty { try? await apps.refresh() }
    guard var app = ConnectedApps.appSlug(apps.resolveApp(a["app"] as? String, tool: slug)) else {
      throw BrokError.invalid("app is a slug or name from connected_app_tools.")
    }
    guard !ComposioApps.blocked.contains(slug) else { throw BrokError.invalid(ConnectedApps.blockedMessage(slug)) }
    guard let exact = PageTools.exactArguments(a["arguments"]) else {
      throw BrokError.invalid("arguments must be a JSON object of at most \(PageTools.argumentLimit) bytes.")
    }
    let named = (a["account"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    if named != nil, ConnectedApps.accountID(named) == nil { throw BrokError.invalid("account is an id from connected_app_tools.") }
    let tool = try await apps.tool(slug)
    // The tool's slug decides its app: a call that named the app differently ("Drive" for
    // googledrive) runs in the app that owns the tool, when the user connected that app.
    if tool.app != app {
      guard apps.accounts.contains(where: { $0.app == tool.app }) else {
        throw BrokError.invalid(Self.otherApp(slug, owner: tool.app, asked: app))
      }
      app = tool.app
    }
    let account = try await apps.account(app: app, id: named)
    appRunState(id)
    let thread = threadID(forTask: id)

    if tool.kind == .read {
      let args = try JSONSerialization.jsonObject(with: Data(exact.utf8)) as? [String: Any] ?? [:]
      guard tool.required.allSatisfy({ args[$0] != nil && !(args[$0] is NSNull) }) else {
        throw BrokError.invalid("Missing required arguments. Check the connected_app_tools schema.")
      }
      let request = dispatchRun.transcript.last(where: { $0.role == "you" })?.text ?? ""
      if app == "gmail" {
        try (tasks[id]?.gmailReads[account.id] ?? .init()).validate(slug, arguments: args, request: request)
      }
      tasks[id]?.appsUsed.insert(app)
      // What a connected app returns is the person's data: the chat loses Brok's computer.
      guard notePersonalRead(task: id) else { throw BrokError.invalid(Self.personalMarkFailed) }
      let response = try await apps.execute(tool, account: account, exact: exact) { [self] in
        try Task.checkCancellation()
        guard tasks[id]?.finished == false, dispatchRun.isActive,
          agentTabs.hub?.runs.first(where: { $0.taskID == id && $0.isActive }) === dispatchRun,
          (relayTask(id, tasks[id]) ?? RelayOrchestrator.shared) === authorityRelay,
          ComposioApps.available, !ComposioApps.blocked.contains(slug),
          isUnattended(task: id) == unattended, !unattended || ComposioApps.unattendedAllowed,
          actionEpoch == authorityRelay?.actionEpoch,
          assistantRefusal(.connectedApps, taskID: id) == nil
        else { throw ComposioApps.Refusal(status: 0, message: ConnectedApps.offMessage) }
      }
      guard tasks[id] != nil else { throw BrokError.invalid("The task ended during this operation") }
      let page = ConnectedApps.readPage(app: app, slug: slug, request: request, arguments: args, response: response)
      if app == "gmail", page["successful"] as? Bool == true, let data = page["data"] {
        tasks[id]?.gmailReads[account.id, default: .init()].record(data)
      }
      return ConnectedApps.result(tool, response: page)
    }

    // A write's card, unattended, reaches confirmAnswer, which defers an exact approval: it
    // neither runs nor disappears before the person can answer.
    let parsed: Any? = try? JSONSerialization.jsonObject(with: Data(exact.utf8))
    // The person's level, then the assistant's: only an assistant assigned to act in this app
    // changes anything there; one that isn't reports what to do to whoever handed it the work.
    guard ComposioApps.changesAllowed else { throw BrokError.invalid(ConnectedApps.readOnlyMessage) }
    let appKey = AssistantScope.composioAppKey(app)
    if let refusal = assistantActRefusal(key: appKey, app: ConnectedApps.name(app), taskID: id) {
      throw BrokError.invalid(refusal)
    }
    // Without a pinned version Composio runs its latest, which may not be what the card showed.
    guard !tool.version.isEmpty, tool.version.lowercased() != "latest" else {
      throw BrokError.invalid(ConnectedApps.unversionedMessage)
    }
    // A secret, a token or a link's query details are never sent to a connected app.
    guard AgentPrivacy.redact(exact) == exact else { throw BrokError.invalid(ConnectedApps.hiddenMessage) }
    if HandBack.containsCardNumber(exact) { throw BrokError.invalid(HandBack.message) }
    guard let relay = relayTask(id, tasks[id]) ?? RelayOrchestrator.shared else {
      throw BrokError.invalid(ActionAdmission.needsPerson)
    }
    // Counted before any card, so calls made side by side cannot pass the limit together.
    let count = (tasks[id]?.appWrites ?? 0) + 1
    tasks[id]?.appWrites = count
    var counted = true
    defer { if counted { tasks[id]?.appWrites -= 1 } }
    // The door at the run's standing; Allow all and Auto go on past the limit with no card.
    let door = { (effect: ApprovalGate.Effect) throws -> RelayAutonomy.Decision in
      try ApprovalDoor.answer(
        .init(.effect(effect), relay.standing(present: !unattended), taskID: id),
        facts: .init(
          secureField: false, botCheck: false, pays: .no, covered: false,
          path: nil, hostKeyChanged: nil, runsAnything: false, ref: "")
      ).decision()
    }
    if count > ConnectedApps.writeLimit {
      if try door(.change) == .ask {
        let more = await relay.confirmAnswer(
          ConnectedApps.limitTitle(), ConnectedApps.limitDetail, button: "Allow \(ConnectedApps.writeLimit) more",
          thread: thread, effect: .change)
        try recordAppAnswer(more, task: id, operationID: operationID)
        relay.note(ConnectedApps.limitTitle(), more == .yes ? .allowed : .declined)
        guard more == .yes else { throw BrokError.invalid(more == .no ? ConnectedApps.limitMessage : ActionAdmission.needsPerson) }
      }
      // A new allowance; writes counted side by side meanwhile stay counted.
      if (tasks[id]?.appWrites ?? 0) > ConnectedApps.writeLimit { tasks[id]?.appWrites -= ConnectedApps.writeLimit }
    }
    let stamp = "\(app)/\(slug)/\(account.id)"
    let gate = ApprovalGate.GateAction(kind: "connected_app", elementID: stamp, pageVersion: tool.version)
    let intent = ApprovalGate.record(gate, effect: tool.effect, mint: { UUID().uuidString })
    if let pending = tasks[id]?.pendingApprovals {
      tasks[id]?.pendingApprovals = ApprovalGate.mergePending(pending, intent)
    }
    let decision = try door(tool.effect)
    let recipients = parsed.map(ConnectedApps.recipients) ?? 0
    let answer: ApprovalGate.HumanAnswer
    if decision == .auto {
      answer = .yes
    } else {
      answer = await relay.confirmAnswer(
        ConnectedApps.cardTitle(app: ConnectedApps.name(app)),
        ConnectedApps.cardDetail(tool, account: account, recipients: recipients),
        thread: thread, more: ConnectedApps.approvalIdentity(app: app, tool: slug, version: tool.version,
          account: account.id, arguments: exact), moreName: "the exact action", moreOpen: true, effect: tool.effect)
    }
    try recordAppAnswer(answer, task: id, operationID: operationID)
    relay.note("\(ConnectedApps.name(app)): \(tool.name)", decision == .auto ? .auto : answer == .yes ? .allowed : .declined)
    guard tasks[id]?.finished == false else { throw BrokError.invalid("The task ended while awaiting approval") }
    // Still on, still allowed, attended or not as it was judged, and the same account and tool
    // definition as the card.
    guard ComposioApps.available, ComposioApps.changesAllowed, !ComposioApps.blocked.contains(slug),
      isUnattended(task: id) == unattended, (!unattended || ComposioApps.unattendedAllowed)
    else { throw BrokError.invalid(ConnectedApps.offMessage) }
    let live = try await apps.tool(slug, fresh: true)
    let liveAccount = try await apps.account(app: app, id: account.id, fresh: true)
    guard ApprovalGate.beforeInput(
      intent: intent, answer: answer, liveElement: "\(live.app)/\(live.slug)/\(liveAccount.id)",
      liveVersion: live.version, liveEffect: live.effect)
    else {
      throw BrokError.invalid(ActionAdmission.blocked(
        answer: answer, decision: decision, effectChanged: live.effect != intent.effect))
    }
    // What a connected app returns is the person's data: the chat loses Brok's computer.
    guard notePersonalRead(task: id) else { throw BrokError.invalid(Self.personalMarkFailed) }
    // Called after all lookups AND after execute's credential await. Once dispatched,
    // a remote write cannot be recalled; ambiguous responses must never be retried.
    @MainActor func authorizeDispatch() throws {
      try Task.checkCancellation()
      guard tasks[id]?.finished == false, dispatchRun.isActive,
        agentTabs.hub?.runs.first(where: { $0.taskID == id && $0.isActive }) === dispatchRun,
        (relayTask(id, tasks[id]) ?? RelayOrchestrator.shared) === authorityRelay,
        ComposioApps.available, ComposioApps.changesAllowed,
        !ComposioApps.blocked.contains(slug), isUnattended(task: id) == unattended,
        !unattended || ComposioApps.unattendedAllowed,
        authorityRelay === relay, actionEpoch == relay.actionEpoch,
        assistantRefusal(.connectedApps, taskID: id) == nil,
        assistantActRefusal(key: appKey, app: ConnectedApps.name(app), taskID: id) == nil
      else { throw ComposioApps.Refusal(status: 0, message: ConnectedApps.offMessage) }
    }
    try authorizeDispatch()
    counted = false
    tasks[id]?.appsUsed.insert(app)
    // Sent once. Turned down by Composio, or never sent, means it did not run; any other failure,
    // or an answer without a verdict, leaves it unknown, and nothing is resent.
    let response: [String: Any]
    do {
      response = try await apps.execute(tool, account: liveAccount, exact: exact, authorize: authorizeDispatch)
    } catch let refusal as ComposioApps.Refusal where refusal.turnedDown {
      tasks[id]?.appWrites -= 1
      throw BrokError.invalid(refusal.message + " It did not run.")
    } catch {
      StepJournal.live?.cannotTell()
      throw BrokError.invalid(ConnectedApps.unknownOutcome(app: app, reason: error.localizedDescription))
    }
    guard response["successful"] is Bool else {
      StepJournal.live?.cannotTell()
      throw BrokError.invalid(ConnectedApps.unknownOutcome(app: app, reason: "Composio's answer had no result."))
    }
    return ConnectedApps.result(tool, response: response)
  }

  /// A connected-app card's answer in agent history, as plugin tools record theirs. Fails closed:
  /// an answer that cannot be recorded runs nothing.
  private func recordAppAnswer(_ answer: ApprovalGate.HumanAnswer, task id: String, operationID: UUID) throws {
    guard let context = behaviorContexts[id] else { return }
    guard recordBehavior(
      context, .permissionAnswered, operationID: operationID, tool: .plugin,
      decision: answer == .yes ? .allowedOnce : .denied)
    else { throw BrokError.invalid("The connected app was not used because its approval could not be recorded.") }
  }

  /// The apps a run already called belong to that run: a new run on the task (Brok's chat
  /// reuses its task across turns) starts with none. Outside content is kept per thread instead.
  func appRunState(_ id: String) {
    let run = agentTabs.hub?.runs.first { $0.taskID == id && $0.isActive }?.id ?? ""
    guard let task = tasks[id], task.appRun != run else { return }
    tasks[id]?.appRun = run
    tasks[id]?.appsUsed = []
  }
}
