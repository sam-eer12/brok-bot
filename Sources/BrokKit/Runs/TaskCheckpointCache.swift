import Foundation

public struct TaskCheckpoint: Codable, Equatable, Sendable {
    public struct Step: Codable, Equatable, Sendable {
        public var id: String
        public var tool: String
        public var label: String
        public var failed: Bool
        public var error: String?
        /// A bounded, redacted excerpt of the tool's reply, absent in older caches.
        public var output: String?

        public init(
            id: String,
            tool: String,
            label: String,
            failed: Bool = false,
            error: String? = nil,
            output: String? = nil
        ) {
            self.id = id
            self.tool = tool
            self.label = label
            self.failed = failed
            self.error = error
            self.output = output
        }
    }

    public var threadID: String
    /// Match the chat history boundary between Brok's tools and the user's own CLI setup.
    public var ownSetup: Bool?
    public var taskPrompt: String
    public var steps: [Step]
    public var partialOutput: String
    public var failureReason: String?
    public var updatedAt: Date
    public var expiresAt: Date

    public init(
        threadID: String,
        taskPrompt: String,
        steps: [Step],
        partialOutput: String,
        failureReason: String? = nil,
        updatedAt: Date,
        expiresAt: Date,
        ownSetup: Bool? = nil
    ) {
        self.threadID = threadID
        self.ownSetup = ownSetup
        self.taskPrompt = taskPrompt
        self.steps = steps
        self.partialOutput = partialOutput
        self.failureReason = failureReason
        self.updatedAt = updatedAt
        self.expiresAt = expiresAt
    }
}

public final class TaskCheckpointCache: @unchecked Sendable {
    public static let defaultTTL: TimeInterval = 15 * 60
    public static let path = "relay/task-checkpoints.json"

    /// Something that happens to a chat that holds a checkpoint.
    public enum Event: Equatable, Sendable {
        /// A run on the chat ended with this outcome.
        case ended(RunRecord.Outcome)
        /// The person deleted the chat.
        case threadDeleted
        /// The person rewound the chat to an earlier message (Try again).
        case rewound
    }

    /// What an event does to the chat's checkpoint.
    public enum Action: Equatable, Sendable {
        /// Nothing is left to resume.
        case clear
        /// Save the run's progress so the next attempt resumes from it.
        case save
        /// Leave the checkpoint as it is.
        case keep
    }

    /// The one table of checkpoint lifecycle rules: a finished task and a deleted chat clear it; a
    /// stuck or stopped run saves it; a rewind keeps it, so Try again resumes instead of restarting;
    /// a run that waits on the person, or is still running, changes nothing.
    public static func action(for event: Event) -> Action {
        switch event {
        case .ended(.done), .threadDeleted: return .clear
        case .ended(.stuck), .ended(.stopped): return .save
        case .ended(.waiting), .ended(.running), .rewound: return .keep
        }
    }

    static let blockOpen = "[Task Checkpoint"
    static let blockClose = "[/Task Checkpoint]"

    /// `text` without any checkpoint block (`resumeBlock`) an earlier attempt pasted into it, and
    /// without the blank lines that led into each one. A block with no end is left as it is.
    public static func strippingResumeBlocks(_ text: String) -> String {
        var output = text
        var searchFrom = output.startIndex
        while let open = output.range(of: blockOpen, range: searchFrom..<output.endIndex) {
            guard let close = output.range(of: blockClose, range: open.upperBound..<output.endIndex) else { break }
            var start = open.lowerBound
            while start > output.startIndex {
                let before = output.index(before: start)
                guard output[before].isWhitespace else { break }
                start = before
            }
            output.removeSubrange(start..<close.upperBound)
            searchFrom = start
        }
        return output
    }

    /// A resend's message: `base` with any earlier checkpoint block taken out, then the current
    /// `block` once, then each non-empty line. Repeated recoveries never nest blocks.
    public static func resumeMessage(_ base: String, block: String?, _ lines: String?...) -> String {
        let parts: [String?] = [strippingResumeBlocks(base).trimmingCharacters(in: .whitespacesAndNewlines), block] + lines
        return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    public static let maxSteps = 40
    public static let maxToolOutputChars = 4_000
    private static let maxCombinedToolChars = 16_000
    private static let maxPromptChars = 1500
    private static let maxOutputChars = 3000
    private static let maxFailureChars = 500

    private let lock = NSLock()
    private let file: URL?
    private let now: () -> Date
    private var entries: [String: TaskCheckpoint] = [:]

    public init(file: URL? = nil, now: @escaping () -> Date = Date.init) {
        self.file = file
        self.now = now
        self.entries = Self.load(from: file, now: now())
    }

    public func record(
        threadID: String,
        taskPrompt: String,
        steps: [TaskCheckpoint.Step],
        partialOutput: String,
        failureReason: String? = nil,
        ttl: TimeInterval = TaskCheckpointCache.defaultTTL,
        movingTo destination: String? = nil,
        ownSetup: Bool = false
    ) {
        let key = threadID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }

        lock.lock()
        defer { lock.unlock() }

        let current = now()
        let pruned = pruneLocked(now: current)
        let target = destination ?? key
        guard !target.isEmpty else { return }
        // A background handoff changes ownership in the same write as the final stop.
        // Even when this attempt made no progress, transfer any earlier work with its original TTL.
        let existing = entries[key].flatMap { ($0.ownSetup ?? false) == ownSetup ? $0 : nil }
        if target != key, var moved = existing {
            entries.removeValue(forKey: key)
            moved.threadID = target
            entries[target] = moved
        }
        let cleanOutput = Self.trim(partialOutput, limit: Self.maxOutputChars)
        guard !steps.isEmpty || !cleanOutput.isEmpty else {
            if pruned || target != key { saveLocked() }
            return
        }
        let mergedSteps = Self.merge(existing: existing?.steps ?? [], incoming: steps)

        let cleanPrompt = Self.trim(taskPrompt, limit: Self.maxPromptChars)
        let finalPrompt = cleanPrompt.isEmpty ? (existing?.taskPrompt ?? "") : cleanPrompt

        let finalOutput = cleanOutput.isEmpty ? (existing?.partialOutput ?? "") : cleanOutput

        let cleanFailure = failureReason.map { Self.trim($0, limit: Self.maxFailureChars) }
        let finalFailure: String? = {
            if let cleanFailure, !cleanFailure.isEmpty { return cleanFailure }
            return existing?.failureReason
        }()

        entries[target] = TaskCheckpoint(
            threadID: target,
            taskPrompt: finalPrompt,
            steps: mergedSteps,
            partialOutput: finalOutput,
            failureReason: finalFailure,
            updatedAt: current,
            expiresAt: current.addingTimeInterval(max(1, ttl)),
            ownSetup: ownSetup
        )
        saveLocked()
    }

    public func seed(
        from sourceThreadID: String,
        to targetThreadID: String,
        fallbackPrompt: String = "",
        steps: [TaskCheckpoint.Step] = [],
        partialOutput: String = "",
        failureReason: String? = nil,
        ttl: TimeInterval = TaskCheckpointCache.defaultTTL
    ) {
        let srcKey = sourceThreadID.trimmingCharacters(in: .whitespacesAndNewlines)
        let dstKey = targetThreadID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dstKey.isEmpty else { return }

        lock.lock()
        defer { lock.unlock() }

        let current = now()
        pruneLocked(now: current)

        let source = srcKey.isEmpty ? nil : entries[srcKey]
        let ownSetup = (source ?? entries[dstKey])?.ownSetup ?? false
        let existing = entries[dstKey].flatMap { ($0.ownSetup ?? false) == ownSetup ? $0 : nil }

        var mergedSteps = Self.merge(existing: existing?.steps ?? [], incoming: source?.steps ?? [])
        mergedSteps = Self.merge(existing: mergedSteps, incoming: steps)

        let cleanFallback = Self.trim(fallbackPrompt, limit: Self.maxPromptChars)
        let finalPrompt = !cleanFallback.isEmpty
            ? cleanFallback
            : ((source?.taskPrompt.isEmpty == false ? source?.taskPrompt : existing?.taskPrompt) ?? "")

        let cleanOutput = Self.trim(partialOutput, limit: Self.maxOutputChars)
        let finalOutput = !cleanOutput.isEmpty
            ? cleanOutput
            : ((source?.partialOutput.isEmpty == false ? source?.partialOutput : existing?.partialOutput) ?? "")

        let cleanFailure = failureReason.map { Self.trim($0, limit: Self.maxFailureChars) }
        let finalFailure: String? = {
            if let cleanFailure, !cleanFailure.isEmpty { return cleanFailure }
            return source?.failureReason ?? existing?.failureReason
        }()

        guard !mergedSteps.isEmpty || !finalOutput.isEmpty else { return }

        entries[dstKey] = TaskCheckpoint(
            threadID: dstKey,
            taskPrompt: finalPrompt,
            steps: mergedSteps,
            partialOutput: finalOutput,
            failureReason: finalFailure,
            updatedAt: current,
            expiresAt: current.addingTimeInterval(max(1, ttl)),
            ownSetup: ownSetup
        )
        saveLocked()
    }

    public func active(for threadID: String) -> TaskCheckpoint? {
        let key = threadID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }

        lock.lock()
        defer { lock.unlock() }

        let current = now()
        let removed = pruneLocked(now: current)
        if removed { saveLocked() }
        return entries[key]
    }

    public func clear(threadID: String) {
        let key = threadID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }

        lock.lock()
        defer { lock.unlock() }

        if entries.removeValue(forKey: key) != nil {
            saveLocked()
        }
    }

    public func clearAll() {
        lock.lock()
        defer { lock.unlock() }

        guard !entries.isEmpty else { return }
        entries.removeAll()
        saveLocked()
    }

    public func resumeBlock(for threadID: String, ownSetup: Bool = false) -> String? {
        guard let checkpoint = active(for: threadID), (checkpoint.ownSetup ?? false) == ownSetup else { return nil }
        guard !checkpoint.steps.isEmpty || !checkpoint.partialOutput.isEmpty else { return nil }

        let remainingSeconds = max(1, Int(checkpoint.expiresAt.timeIntervalSince(now())))
        let remainingMinutes = max(1, (remainingSeconds + 59) / 60)

        var lines: [String] = [
            "\(Self.blockOpen) — cached progress, \(remainingMinutes)m TTL remaining]",
            "Use this progress only if the current request continues the previous task. Reuse relevant results and avoid repeating completed actions. For a new request, ignore this checkpoint."
        ]

        if !checkpoint.taskPrompt.isEmpty {
            lines.append("Original task:\n\(checkpoint.taskPrompt)")
        }

        let completed = checkpoint.steps.filter { !$0.failed }
        if !completed.isEmpty {
            lines.append("Completed steps:")
            for step in completed {
                let text = step.label.isEmpty ? step.tool : step.label
                lines.append("- [done] \(text)")
                if let output = step.output, !output.isEmpty {
                    lines.append(UntrustedText.outside("tool_result", output))
                }
            }
        }

        let failed = checkpoint.steps.filter(\.failed)
        if !failed.isEmpty {
            lines.append("Failed steps:")
            for step in failed {
                let text = step.label.isEmpty ? step.tool : step.label
                if let err = step.error, !err.isEmpty {
                    lines.append("- [failed] \(text) (\(err))")
                } else {
                    lines.append("- [failed] \(text)")
                }
            }
        }

        if !checkpoint.partialOutput.isEmpty {
            lines.append("Partial progress / findings so far:\n\(checkpoint.partialOutput)")
        }

        if let reason = checkpoint.failureReason, !reason.isEmpty {
            lines.append("Last stop or failure reason: \(reason)")
        }

        // A result or quoted message must never terminate or nest the recovery block.
        let body = lines.dropFirst().joined(separator: "\n\n")
            .replacingOccurrences(of: Self.blockOpen, with: "［Task Checkpoint")
            .replacingOccurrences(of: Self.blockClose, with: "［/Task Checkpoint]")
            .replacingOccurrences(of: "<(\\s*/?\\s*system-reminder)", with: "&lt;$1", options: [.regularExpression, .caseInsensitive])
        return [lines[0], body, Self.blockClose].joined(separator: "\n\n")
    }

    @discardableResult
    private func pruneLocked(now: Date) -> Bool {
        let before = entries.count
        entries = entries.filter { $0.value.expiresAt > now }
        return entries.count != before
    }

    private static func merge(
        existing: [TaskCheckpoint.Step],
        incoming: [TaskCheckpoint.Step]
    ) -> [TaskCheckpoint.Step] {
        var result = existing
        var indexByID: [String: Int] = [:]
        for (idx, step) in result.enumerated() {
            indexByID[step.id] = idx
        }
        for step in incoming {
            if let idx = indexByID[step.id] {
                let output = step.output ?? result[idx].output
                result[idx] = step
                result[idx].output = output
            } else {
                indexByID[step.id] = result.count
                result.append(step)
            }
        }
        if result.count > maxSteps {
            result = Array(result.suffix(maxSteps))
        }
        var remaining = maxCombinedToolChars
        for index in result.indices.reversed() {
            guard let output = result[index].output else { continue }
            let clean = AgentPrivacy.redact(output, limit: min(remaining, maxToolOutputChars))
            result[index].output = clean.isEmpty ? nil : clean
            remaining -= clean.count
        }
        return result
    }

    private static func trim(_ text: String, limit: Int) -> String {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count > limit else { return cleaned }
        return String(cleaned.prefix(limit)) + "…"
    }

    private static func load(from file: URL?, now: Date) -> [String: TaskCheckpoint] {
        guard let file, let data = try? Data(contentsOf: file) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode([String: TaskCheckpoint].self, from: data) else {
            return [:]
        }
        return decoded.filter {
            $0.value.expiresAt > now && (!$0.value.steps.isEmpty || !$0.value.partialOutput.isEmpty)
        }
    }

    private func saveLocked() {
        guard let file else { return }
        let dir = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(entries) else { return }
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
