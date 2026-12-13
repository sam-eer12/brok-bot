import Foundation

extension ConnectedApps {
  public static func progressOnly(_ text: String) -> Bool {
    let line = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      .replacingOccurrences(of: "’", with: "'")
    guard line.count < 420, !line.contains("\n\n") else { return false }
    return line.isEmpty || line.range(
      of: #"(?:^|[.!]\s+)(?:let me|i'll|i will|i'm going to|i am going to|i'm|i am|now) (?:now )?(?:fetch|check|look|read|search|pull|compare|retrieve|gather|list|count|review|get|rank)\w*[^.!?]*[.…!]*$"#,
      options: .regularExpression) != nil
  }

  /// Scoped to one task and connected account. Never use arbitrary nested IDs (threads,
  /// labels or attachments) as message identifiers.
  public struct GmailReadScope: Sendable {
    private var ids = Set<String>()
    public init() {}

    public mutating func record(_ data: Any) {
      guard let object = data as? [String: Any],
        let messages = object["messages"] as? [[String: Any]] else { return }
      for message in messages where ids.count < 5000 {
        if let id = (message["messageId"] ?? message["id"]) as? String, !id.isEmpty { ids.insert(id) }
      }
    }

    static func internships(_ request: String) -> Bool {
      request.range(of: #"\bintern(?:ship)?s?\b"#, options: [.caseInsensitive, .regularExpression]) != nil
    }

    static func isSearch(_ slug: String) -> Bool {
      ["GMAIL_FETCH_EMAILS", "GMAIL_LIST_MESSAGES", "GMAIL_SEARCH_MESSAGES", "GMAIL_SEARCH_EMAILS"].contains(slug)
    }

    public func validate(_ slug: String, arguments: [String: Any], request: String) throws {
      let internships = Self.internships(request)
      switch slug {
      case _ where Self.isSearch(slug):
        let query = ((arguments["query"] ?? arguments["q"]) as? String ?? "").lowercased()
        if internships {
          guard query.range(of: #"\b(intern\w*|interview\w*|assessment\w*|application\w*|recruit\w*|shortlist\w*|offer\w*|reject\w*|next steps|coding challenge)\b"#, options: .regularExpression) != nil,
            ["promotions", "social"].allSatisfy({ query.contains("-category:" + $0) || request.lowercased().contains($0) })
          else { throw BrokError.invalid("Use a targeted Gmail query such as {internship intern interview assessment shortlisted application \"next steps\" rejection offer} -category:promotions -category:social. Preserve requested dates and senders.") }
        } else if slug.contains("SEARCH"), query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          throw BrokError.invalid("Provide a Gmail search query preserving the user's filters.")
        }
      case "GMAIL_FETCH_MESSAGE_BY_MESSAGE_ID", "GMAIL_GET_MESSAGE", "GMAIL_GET_MESSAGE_BY_ID":
        guard let id = (arguments["message_id"] ?? arguments["messageId"] ?? arguments["id"]) as? String,
          !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          !internships || ids.contains(id) || request.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(Substring(id))
        else { throw BrokError.invalid("Use the exact message ID from the Gmail search for this account, never a thread ID.") }
      default: break
      }
    }
  }
}

extension ConnectedApps {
  /// Keep pagination metadata and useful search fields together inside the untrusted
  /// result. Unknown response shapes pass through intact.
  public static func readPage(app: String, slug: String, request: String, arguments: [String: Any],
                              response: [String: Any]) -> [String: Any] {
    guard response["successful"] as? Bool == true else { return response }
    var output = response
    var page = response["data"] as? [String: Any] ?? [:]
    if app == "gmail", GmailReadScope.isSearch(slug), GmailReadScope.internships(request),
      let messages = page["messages"] as? [[String: Any]],
      messages.allSatisfy({ ($0["messageId"] ?? $0["id"]) is String }) {
      let fields: Set<String> = ["messageId", "id", "threadId", "subject", "sender", "from", "date",
                                 "messageTimestamp", "snippet", "labelIds", "labels"]
      let results = messages.compactMap { message -> [String: Any]? in
        let labels = (message["labelIds"] ?? message["labels"]) as? [String] ?? []
        for category in ["promotions", "social"] where !request.lowercased().contains(category) {
          if labels.contains("CATEGORY_" + category.uppercased()) { return nil }
        }
        var summary = message.filter { fields.contains($0.key) }
        let subject = message["subject"] as? String ?? ""
        if subject.range(of: #"\b(job alerts?|new jobs|jobs for you|recommended jobs)\b"#,
                         options: [.regularExpression, .caseInsensitive]) != nil {
          summary["group"] = "job alerts"
        }
        return summary
      }
      page["messages"] = results
      page["excluded_by_category"] = messages.count - results.count
      page["summary_only"] = true
      output["data"] = page
    } else if app == "github", request.localizedCaseInsensitiveContains("commit"),
      slug.contains("LIST"), slug.contains("REPOSITOR") {
      let key = ["repositories", "items", "data"].first { page[$0] is [[String: Any]] }
      guard let repos = (key.flatMap { page[$0] } ?? response["data"]) as? [[String: Any]], !repos.isEmpty,
        repos.allSatisfy({ $0["full_name"] is String }) else { return response }
      let fields: Set<String> = ["full_name", "default_branch", "fork", "archived", "private", "html_url"]
      page[key ?? "repositories"] = repos.map { repo in repo.filter { fields.contains($0.key) } }
      page["summary_only"] = true
      if let number = arguments["page"] as? Int, (1..<100000).contains(number),
        let size = arguments["per_page"] as? Int, repos.count == size {
        page["check_next_page"] = number + 1
      }
      output["data"] = page
    }
    return output
  }
}
