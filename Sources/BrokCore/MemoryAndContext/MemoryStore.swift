import Foundation

public enum MemoryScopeKind: String, Codable, CaseIterable, Sendable, Equatable {
  case person
  case team
  case assistant
}

public enum MemoryArea: String, Codable, CaseIterable, Sendable, Equatable {
  case about
  case preferences
  case people
  case routines
  case lessons
}

public enum MemoryStatus: String, Codable, CaseIterable, Sendable, Equatable {
  case confirmed
  case tentative
  case archived
}

public enum MemoryProvenanceSource: String, Codable, CaseIterable, Sendable, Equatable {
  case person
  case mailStyle = "mail_style"
  case imported
  case migrated
}

public struct MemoryEntry: Codable, Equatable, Identifiable, Sendable {
  public var id: String
  public var scopeKind: MemoryScopeKind
  public var scopeID: String
  public var area: MemoryArea
  public var slug: String
  public var abstract: String?
  public var body: String
  public var status: MemoryStatus
  public var provenanceSource: MemoryProvenanceSource
  public var provenanceRef: String?
  public var provenanceApp: String?
  public var supportQuote: String?
  public var evidenceCount: Int
  public var createdAtMs: Int64
  public var updatedAtMs: Int64
  public var archivedAtMs: Int64?

  public init(
    id: String = UUID().uuidString,
    scopeKind: MemoryScopeKind = .person,
    scopeID: String = "",
    area: MemoryArea,
    slug: String,
    abstract: String? = nil,
    body: String,
    status: MemoryStatus = .confirmed,
    provenanceSource: MemoryProvenanceSource = .person,
    provenanceRef: String? = nil,
    provenanceApp: String? = nil,
    supportQuote: String? = nil,
    evidenceCount: Int = 1,
    createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
    updatedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
    archivedAtMs: Int64? = nil
  ) {
    self.id = id
    self.scopeKind = scopeKind
    self.scopeID = scopeKind == .person ? "" : scopeID
    self.area = area
    self.slug = slug
    self.abstract = abstract
    self.body = String(body.prefix(4000))
    self.status = status
    self.provenanceSource = provenanceSource
    self.provenanceRef = provenanceRef
    self.provenanceApp = provenanceApp
    self.supportQuote = supportQuote.map { String($0.prefix(400)) }
    self.evidenceCount = max(1, evidenceCount)
    self.createdAtMs = createdAtMs
    self.updatedAtMs = updatedAtMs
    self.archivedAtMs = archivedAtMs
  }
}

public struct MemoryScopeFilter: Sendable, Equatable {
  public var kind: MemoryScopeKind
  public var id: String

  public init(kind: MemoryScopeKind, id: String = "") {
    self.kind = kind
    self.id = kind == .person ? "" : id
  }

  public static var person: MemoryScopeFilter { MemoryScopeFilter(kind: .person, id: "") }
}

public struct LearnedSkillRecord: Codable, Equatable, Identifiable, Sendable {
  public var id: String
  public var scopeKind: MemoryScopeKind
  public var scopeID: String
  public var slug: String
  public var title: String
  public var triggers: [String]
  public var markdownSteps: String
  public var createdAtMs: Int64
  public var updatedAtMs: Int64

  public init(
    id: String = UUID().uuidString,
    scopeKind: MemoryScopeKind = .person,
    scopeID: String = "",
    slug: String,
    title: String,
    triggers: [String],
    markdownSteps: String,
    createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
    updatedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
  ) {
    self.id = id
    self.scopeKind = scopeKind
    self.scopeID = scopeKind == .person ? "" : scopeID
    self.slug = slug
    self.title = title
    self.triggers = triggers
    self.markdownSteps = markdownSteps
    self.createdAtMs = createdAtMs
    self.updatedAtMs = updatedAtMs
  }
}

/// Unified 5-area × 3-scope SQLite memory store (`memory.sqlite`) with FTS5 full-text recall.
public actor MemoryStore {
  private let db: SQLiteDatabase

  public init(databaseURL: URL) throws {
    self.db = try SQLiteDatabase(url: databaseURL)
    try Self.createSchema(in: db)
  }

  public init(inMemory: Bool = true) throws {
    self.db = try SQLiteDatabase(path: inMemory ? ":memory:" : BrokPaths.defaultPaths.memoryDatabaseURL.path)
    try Self.createSchema(in: db)
  }

  private static func createSchema(in db: SQLiteDatabase) throws {
    try db.executeScript("""
      CREATE TABLE IF NOT EXISTS memory_entries (
        id TEXT PRIMARY KEY,
        scope_kind TEXT NOT NULL CHECK (scope_kind IN ('person', 'team', 'assistant')),
        scope_id TEXT NOT NULL DEFAULT '',
        area TEXT NOT NULL CHECK (area IN ('about', 'preferences', 'people', 'routines', 'lessons')),
        slug TEXT NOT NULL,
        abstract TEXT,
        body TEXT NOT NULL CHECK (length(body) <= 4000),
        status TEXT NOT NULL CHECK (status IN ('confirmed', 'tentative', 'archived')),
        provenance_source TEXT NOT NULL,
        provenance_ref TEXT,
        provenance_app TEXT,
        support_quote TEXT CHECK (support_quote IS NULL OR length(support_quote) <= 400),
        evidence_count INTEGER NOT NULL DEFAULT 1,
        created_at_ms INTEGER NOT NULL,
        updated_at_ms INTEGER NOT NULL,
        archived_at_ms INTEGER,
        UNIQUE(scope_kind, scope_id, area, slug, archived_at_ms)
      );

      CREATE INDEX IF NOT EXISTS idx_memory_scope_status
        ON memory_entries(scope_kind, scope_id, status, area);

      CREATE UNIQUE INDEX IF NOT EXISTS idx_memory_active_unique
        ON memory_entries(scope_kind, scope_id, area, slug) WHERE archived_at_ms IS NULL;

      CREATE VIRTUAL TABLE IF NOT EXISTS memory_fts USING fts5(
        area,
        slug,
        abstract,
        body,
        content='memory_entries',
        content_rowid='rowid'
      );

      CREATE TRIGGER IF NOT EXISTS memory_entries_ai AFTER INSERT ON memory_entries BEGIN
        INSERT INTO memory_fts(rowid, area, slug, abstract, body)
        VALUES (new.rowid, new.area, new.slug, COALESCE(new.abstract, ''), new.body);
      END;

      CREATE TRIGGER IF NOT EXISTS memory_entries_ad AFTER DELETE ON memory_entries BEGIN
        INSERT INTO memory_fts(memory_fts, rowid, area, slug, abstract, body)
        VALUES ('delete', old.rowid, old.area, old.slug, COALESCE(old.abstract, ''), old.body);
      END;

      CREATE TRIGGER IF NOT EXISTS memory_entries_au AFTER UPDATE ON memory_entries BEGIN
        INSERT INTO memory_fts(memory_fts, rowid, area, slug, abstract, body)
        VALUES ('delete', old.rowid, old.area, old.slug, COALESCE(old.abstract, ''), old.body);
        INSERT INTO memory_fts(rowid, area, slug, abstract, body)
        VALUES (new.rowid, new.area, new.slug, COALESCE(new.abstract, ''), new.body);
      END;

      CREATE TABLE IF NOT EXISTS learned_skills (
        id TEXT PRIMARY KEY,
        scope_kind TEXT NOT NULL CHECK (scope_kind IN ('person', 'team', 'assistant')),
        scope_id TEXT NOT NULL DEFAULT '',
        slug TEXT NOT NULL,
        title TEXT NOT NULL,
        triggers_json TEXT NOT NULL,
        markdown_steps TEXT NOT NULL,
        created_at_ms INTEGER NOT NULL,
        updated_at_ms INTEGER NOT NULL,
        UNIQUE(scope_kind, scope_id, slug)
      );
      """)
  }

  public func upsert(_ entry: MemoryEntry) throws -> MemoryEntry {
    let normalizedScopeID = entry.scopeKind == .person ? "" : entry.scopeID
    let clippedBody = String(entry.body.prefix(4000))
    let clippedQuote = entry.supportQuote.map { String($0.prefix(400)) }
    let archivedAt = entry.status == .archived ? (entry.archivedAtMs ?? entry.updatedAtMs) : nil

    return try db.transaction {
      // Check for an active entry with the same scope/area/slug
      let existing = try db.query("""
        SELECT id, evidence_count, created_at_ms
        FROM memory_entries
        WHERE scope_kind = ? AND scope_id = ? AND area = ? AND slug = ? AND archived_at_ms IS NULL
        LIMIT 1;
        """, bindings: [
          .text(entry.scopeKind.rawValue),
          .text(normalizedScopeID),
          .text(entry.area.rawValue),
          .text(entry.slug),
        ])

      if let row = existing.first, let existingID = row["id"]?.stringValue {
        let prevCount = Int(row["evidence_count"]?.intValue ?? 1)
        let prevCreated = row["created_at_ms"]?.intValue ?? entry.createdAtMs
        let newCount = max(prevCount + 1, entry.evidenceCount)

        try db.execute("""
          UPDATE memory_entries
          SET abstract = ?,
              body = ?,
              status = ?,
              provenance_source = ?,
              provenance_ref = ?,
              provenance_app = ?,
              support_quote = ?,
              evidence_count = ?,
              updated_at_ms = ?,
              archived_at_ms = ?
          WHERE id = ?;
          """, bindings: [
            entry.abstract.map(SQLiteValue.text) ?? .null,
            .text(clippedBody),
            .text(entry.status.rawValue),
            .text(entry.provenanceSource.rawValue),
            entry.provenanceRef.map(SQLiteValue.text) ?? .null,
            entry.provenanceApp.map(SQLiteValue.text) ?? .null,
            clippedQuote.map(SQLiteValue.text) ?? .null,
            .integer(Int64(newCount)),
            .integer(entry.updatedAtMs),
            archivedAt.map(SQLiteValue.integer) ?? .null,
            .text(existingID),
          ])

        var updated = entry
        updated.id = existingID
        updated.scopeID = normalizedScopeID
        updated.body = clippedBody
        updated.supportQuote = clippedQuote
        updated.evidenceCount = newCount
        updated.createdAtMs = prevCreated
        updated.archivedAtMs = archivedAt
        return updated
      }

      try db.execute("""
        INSERT INTO memory_entries (
          id, scope_kind, scope_id, area, slug, abstract, body, status,
          provenance_source, provenance_ref, provenance_app, support_quote,
          evidence_count, created_at_ms, updated_at_ms, archived_at_ms
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """, bindings: [
          .text(entry.id),
          .text(entry.scopeKind.rawValue),
          .text(normalizedScopeID),
          .text(entry.area.rawValue),
          .text(entry.slug),
          entry.abstract.map(SQLiteValue.text) ?? .null,
          .text(clippedBody),
          .text(entry.status.rawValue),
          .text(entry.provenanceSource.rawValue),
          entry.provenanceRef.map(SQLiteValue.text) ?? .null,
          entry.provenanceApp.map(SQLiteValue.text) ?? .null,
          clippedQuote.map(SQLiteValue.text) ?? .null,
          .integer(Int64(entry.evidenceCount)),
          .integer(entry.createdAtMs),
          .integer(entry.updatedAtMs),
          archivedAt.map(SQLiteValue.integer) ?? .null,
        ])

      var inserted = entry
      inserted.scopeID = normalizedScopeID
      inserted.body = clippedBody
      inserted.supportQuote = clippedQuote
      inserted.archivedAtMs = archivedAt
      return inserted
    }
  }

  public func read(id: String) throws -> MemoryEntry? {
    let rows = try db.query("SELECT * FROM memory_entries WHERE id = ? LIMIT 1;", bindings: [.text(id)])
    return rows.first.flatMap(Self.decodeEntry)
  }

  public func archive(id: String, nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) throws -> Bool {
    try db.execute("""
      UPDATE memory_entries
      SET status = 'archived', archived_at_ms = COALESCE(archived_at_ms, ?), updated_at_ms = ?
      WHERE id = ? AND status != 'archived';
      """, bindings: [.integer(nowMs), .integer(nowMs), .text(id)])
    return db.changes() == 1
  }

  public func activeEntries(
    scopes: [MemoryScopeFilter] = [.person],
    connectedApps: Set<String> = []
  ) throws -> [MemoryEntry] {
    guard !scopes.isEmpty else { return [] }
    let scopeSQL = scopes.map { _ in "(scope_kind = ? AND scope_id = ?)" }.joined(separator: " OR ")
    var bindings: [SQLiteValue] = []
    for scope in scopes {
      bindings.append(.text(scope.kind.rawValue))
      bindings.append(.text(scope.id))
    }

    let rows = try db.query("""
      SELECT * FROM memory_entries
      WHERE status != 'archived'
        AND archived_at_ms IS NULL
        AND (\(scopeSQL))
      ORDER BY area ASC, slug ASC;
      """, bindings: bindings)

    return rows.compactMap(Self.decodeEntry).filter { entry in
      guard let app = entry.provenanceApp, !app.isEmpty else { return true }
      return connectedApps.contains(app)
    }
  }

  /// Renders the prompt-ready L0 Index (`area/slug: body`, appending `(tentative)` where applicable).
  public func l0Index(
    teamID: String? = nil,
    assistantID: String? = nil,
    connectedApps: Set<String> = []
  ) throws -> String {
    var scopes: [MemoryScopeFilter] = [.person]
    if let teamID, !teamID.isEmpty {
      scopes.append(MemoryScopeFilter(kind: .team, id: teamID))
    }
    if let assistantID, !assistantID.isEmpty {
      scopes.append(MemoryScopeFilter(kind: .assistant, id: assistantID))
    }
    let entries = try activeEntries(scopes: scopes, connectedApps: connectedApps)
    return entries.map { entry in
      let suffix = entry.status == .tentative ? " (tentative)" : ""
      let text = entry.abstract?.isEmpty == false ? entry.abstract! : entry.body
      return "\(entry.area.rawValue)/\(entry.slug): \(text)\(suffix)"
    }.joined(separator: "\n")
  }

  public func find(
    query: String,
    scopes: [MemoryScopeFilter] = [.person],
    connectedApps: Set<String> = [],
    limit: Int = 20
  ) throws -> [MemoryEntry] {
    guard !scopes.isEmpty else { return [] }
    let ftsQuery = TurnFenceStore.sanitizeFTSQuery(query)
    if ftsQuery == "\"\"" {
      return Array(try activeEntries(scopes: scopes, connectedApps: connectedApps).prefix(limit))
    }

    let scopeSQL = scopes.map { _ in "(m.scope_kind = ? AND m.scope_id = ?)" }.joined(separator: " OR ")
    var bindings: [SQLiteValue] = [.text(ftsQuery)]
    for scope in scopes {
      bindings.append(.text(scope.kind.rawValue))
      bindings.append(.text(scope.id))
    }
    bindings.append(.integer(Int64(max(1, limit))))

    let rows = try db.query("""
      SELECT m.*
      FROM memory_fts
      JOIN memory_entries m ON m.rowid = memory_fts.rowid
      WHERE memory_fts MATCH ?
        AND m.status != 'archived'
        AND m.archived_at_ms IS NULL
        AND (\(scopeSQL))
      ORDER BY bm25(memory_fts)
      LIMIT ?;
      """, bindings: bindings)

    return rows.compactMap(Self.decodeEntry).filter { entry in
      guard let app = entry.provenanceApp, !app.isEmpty else { return true }
      return connectedApps.contains(app)
    }
  }

  public func allEntries(scope: MemoryScopeFilter? = nil, includeArchived: Bool = true) throws -> [MemoryEntry] {
    var clauses: [String] = []
    var bindings: [SQLiteValue] = []
    if let scope {
      clauses.append("scope_kind = ? AND scope_id = ?")
      bindings.append(.text(scope.kind.rawValue))
      bindings.append(.text(scope.id))
    }
    if !includeArchived {
      clauses.append("status != 'archived' AND archived_at_ms IS NULL")
    }
    let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
    let rows = try db.query("SELECT * FROM memory_entries \(whereSQL) ORDER BY area ASC, slug ASC;", bindings: bindings)
    return rows.compactMap(Self.decodeEntry)
  }

  public func exportMarkdown(
    scopes: [MemoryScopeFilter] = [.person],
    connectedApps: Set<String> = []
  ) throws -> String {
    let entries = try activeEntries(scopes: scopes, connectedApps: connectedApps)
    var lines: [String] = ["# Brok Memory Export", ""]
    for area in MemoryArea.allCases {
      let group = entries.filter { $0.area == area }
      guard !group.isEmpty else { continue }
      lines.append("## \(area.rawValue)")
      for item in group {
        let statusTag = item.status == .tentative ? " [tentative]" : ""
        lines.append("- `\(item.slug)`\(statusTag): \(item.body)")
      }
      lines.append("")
    }
    return lines.joined(separator: "\n")
  }

  @discardableResult
  public func importMarkdown(
    _ markdown: String,
    scopeKind: MemoryScopeKind = .person,
    scopeID: String = "",
    nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
  ) throws -> Int {
    var currentArea: MemoryArea = .about
    var imported = 0
    for rawLine in markdown.components(separatedBy: .newlines) {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      if line.hasPrefix("## ") {
        let areaName = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces).lowercased()
        if let area = MemoryArea(rawValue: areaName) {
          currentArea = area
        }
        continue
      }
      guard line.hasPrefix("- `") else { continue }
      let rest = line.dropFirst(3)
      guard let backtickEnd = rest.firstIndex(of: "`") else { continue }
      let slug = String(rest[..<backtickEnd])
      let afterSlug = rest[rest.index(after: backtickEnd)...]
      guard let colonIdx = afterSlug.firstIndex(of: ":") else { continue }
      let prefixMeta = String(afterSlug[..<colonIdx])
      let body = String(afterSlug[afterSlug.index(after: colonIdx)...]).trimmingCharacters(in: .whitespaces)
      guard !slug.isEmpty, !body.isEmpty else { continue }
      let status: MemoryStatus = prefixMeta.contains("[tentative]") ? .tentative : .confirmed

      _ = try upsert(MemoryEntry(
        scopeKind: scopeKind,
        scopeID: scopeID,
        area: currentArea,
        slug: slug,
        body: body,
        status: status,
        provenanceSource: .imported,
        createdAtMs: nowMs,
        updatedAtMs: nowMs
      ))
      imported += 1
    }
    return imported
  }

  // MARK: - Learned Skills

  public func upsertLearnedSkill(_ skill: LearnedSkillRecord) throws {
    let triggersData = try JSONEncoder().encode(skill.triggers)
    let triggersJSON = String(decoding: triggersData, as: UTF8.self)
    try db.execute("""
      INSERT INTO learned_skills (
        id, scope_kind, scope_id, slug, title, triggers_json, markdown_steps, created_at_ms, updated_at_ms
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(scope_kind, scope_id, slug) DO UPDATE SET
        title = excluded.title,
        triggers_json = excluded.triggers_json,
        markdown_steps = excluded.markdown_steps,
        updated_at_ms = excluded.updated_at_ms;
      """, bindings: [
        .text(skill.id),
        .text(skill.scopeKind.rawValue),
        .text(skill.scopeID),
        .text(skill.slug),
        .text(skill.title),
        .text(triggersJSON),
        .text(skill.markdownSteps),
        .integer(skill.createdAtMs),
        .integer(skill.updatedAtMs),
      ])
  }

  public func learnedSkills(scope: MemoryScopeFilter? = nil) throws -> [LearnedSkillRecord] {
    let rows: [[String: SQLiteValue]]
    if let scope {
      rows = try db.query(
        "SELECT * FROM learned_skills WHERE scope_kind = ? AND scope_id = ? ORDER BY updated_at_ms DESC;",
        bindings: [.text(scope.kind.rawValue), .text(scope.id)]
      )
    } else {
      rows = try db.query("SELECT * FROM learned_skills ORDER BY updated_at_ms DESC;")
    }
    return rows.compactMap(Self.decodeSkill)
  }

  private static func decodeEntry(_ row: [String: SQLiteValue]) -> MemoryEntry? {
    guard let id = row["id"]?.stringValue,
          let scopeKindRaw = row["scope_kind"]?.stringValue,
          let scopeKind = MemoryScopeKind(rawValue: scopeKindRaw),
          let scopeID = row["scope_id"]?.stringValue,
          let areaRaw = row["area"]?.stringValue,
          let area = MemoryArea(rawValue: areaRaw),
          let slug = row["slug"]?.stringValue,
          let body = row["body"]?.stringValue,
          let statusRaw = row["status"]?.stringValue,
          let status = MemoryStatus(rawValue: statusRaw),
          let provSourceRaw = row["provenance_source"]?.stringValue,
          let provSource = MemoryProvenanceSource(rawValue: provSourceRaw),
          let evidenceCount = row["evidence_count"]?.intValue,
          let createdAtMs = row["created_at_ms"]?.intValue,
          let updatedAtMs = row["updated_at_ms"]?.intValue
    else { return nil }

    return MemoryEntry(
      id: id,
      scopeKind: scopeKind,
      scopeID: scopeID,
      area: area,
      slug: slug,
      abstract: row["abstract"]?.stringValue,
      body: body,
      status: status,
      provenanceSource: provSource,
      provenanceRef: row["provenance_ref"]?.stringValue,
      provenanceApp: row["provenance_app"]?.stringValue,
      supportQuote: row["support_quote"]?.stringValue,
      evidenceCount: Int(evidenceCount),
      createdAtMs: createdAtMs,
      updatedAtMs: updatedAtMs,
      archivedAtMs: row["archived_at_ms"]?.intValue
    )
  }

  private static func decodeSkill(_ row: [String: SQLiteValue]) -> LearnedSkillRecord? {
    guard let id = row["id"]?.stringValue,
          let scopeKindRaw = row["scope_kind"]?.stringValue,
          let scopeKind = MemoryScopeKind(rawValue: scopeKindRaw),
          let scopeID = row["scope_id"]?.stringValue,
          let slug = row["slug"]?.stringValue,
          let title = row["title"]?.stringValue,
          let triggersJSON = row["triggers_json"]?.stringValue,
          let markdownSteps = row["markdown_steps"]?.stringValue,
          let createdAtMs = row["created_at_ms"]?.intValue,
          let updatedAtMs = row["updated_at_ms"]?.intValue
    else { return nil }
    let triggers = (try? JSONDecoder().decode([String].self, from: Data(triggersJSON.utf8))) ?? []
    return LearnedSkillRecord(
      id: id,
      scopeKind: scopeKind,
      scopeID: scopeID,
      slug: slug,
      title: title,
      triggers: triggers,
      markdownSteps: markdownSteps,
      createdAtMs: createdAtMs,
      updatedAtMs: updatedAtMs
    )
  }
}
