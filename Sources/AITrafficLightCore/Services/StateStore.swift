import Foundation

public final class StateStore: @unchecked Sendable {
    public let storageURL: URL
    private let lock = NSLock()
    private var state: PersistedState
    private var previouslyActiveKeys: Set<String> = []

    public static func defaultStorageURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("AITrafficLight", isDirectory: true)
            .appendingPathComponent("state.json", isDirectory: false)
    }

    public init(storageURL: URL = StateStore.defaultStorageURL(), initialNow: Date = Date()) {
        self.storageURL = storageURL
        if let data = try? Data(contentsOf: storageURL) {
            if let decoded = try? JSONDecoder().decode(PersistedState.self, from: data) {
                self.state = decoded
            } else {
                // Back up corrupted state file before resetting so history isn't silently destroyed
                let backupURL = storageURL.appendingPathExtension("corrupt")
                try? FileManager.default.removeItem(at: backupURL)
                try? FileManager.default.copyItem(at: storageURL, to: backupURL)
                self.state = PersistedState(baselineTimestamp: initialNow.timeIntervalSince1970)
                saveLocked()
            }
        } else {
            self.state = PersistedState(baselineTimestamp: initialNow.timeIntervalSince1970)
            saveLocked()
        }
    }

    public var currentPersistedState: PersistedState {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    public func reconcile(observed: [ObservedConversation]) -> [TaskItem] {
        lock.lock()
        defer { lock.unlock() }

        var resultByKey: [String: TaskItem] = [:]
        resultByKey.reserveCapacity(observed.count)

        func insertDedup(_ candidate: TaskItem) {
            if let existing = resultByKey[candidate.uniqueKey] {
                if candidate.state.priority < existing.state.priority
                    || (candidate.state.priority == existing.state.priority && candidate.updatedAt > existing.updatedAt) {
                    resultByKey[candidate.uniqueKey] = candidate
                }
            } else {
                resultByKey[candidate.uniqueKey] = candidate
            }
        }

        for item in observed {
            let key = item.uniqueKey
            switch item.rawStatus {
            case .needsInput(let reason, let stamp):
                let dismissedAt = state.dismissedRedStamps[key]
                if dismissedAt == nil || stamp > dismissedAt! + 1.0 {
                    previouslyActiveKeys.insert(key)
                    insertDedup(TaskItem(
                        uniqueKey: key,
                        app: item.app,
                        conversationId: item.conversationId,
                        title: item.title,
                        subtitle: reason.isEmpty ? item.subtitle : reason,
                        state: .red,
                        stateTimestamp: stamp,
                        updatedAt: item.updatedAt,
                        projectName: item.projectName
                    ))
                }

            case .running:
                previouslyActiveKeys.insert(key)
                insertDedup(TaskItem(
                    uniqueKey: key,
                    app: item.app,
                    conversationId: item.conversationId,
                    title: item.title,
                    subtitle: item.subtitle.isEmpty ? "正在运行中" : item.subtitle,
                    state: .yellow,
                    stateTimestamp: item.updatedAt.timeIntervalSince1970,
                    updatedAt: item.updatedAt,
                    projectName: item.projectName
                ))

            case .completed(let stamp):
                let isPostBaseline = stamp > state.baselineTimestamp
                let wasActiveInSession = previouslyActiveKeys.contains(key)
                let acknowledgedAt = state.acknowledgedCompletedStamps[key]
                let notYetAcknowledged = (acknowledgedAt == nil) || (stamp > acknowledgedAt! + 1.0)

                if (wasActiveInSession || isPostBaseline) && notYetAcknowledged {
                    insertDedup(TaskItem(
                        uniqueKey: key,
                        app: item.app,
                        conversationId: item.conversationId,
                        title: item.title,
                        subtitle: item.subtitle.isEmpty ? "已完成，待查看" : item.subtitle,
                        state: .green,
                        stateTimestamp: stamp,
                        updatedAt: item.updatedAt,
                        projectName: item.projectName
                    ))
                }

            case .idle:
                break
            }
        }

        var result = Array(resultByKey.values)
        result.sort { lhs, rhs in
            if lhs.state.priority != rhs.state.priority {
                return lhs.state.priority < rhs.state.priority
            }
            return lhs.updatedAt > rhs.updatedAt
        }
        return result
    }

    public func markRead(task: TaskItem, now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }

        let ackStamp = max(task.stateTimestamp, now.timeIntervalSince1970)
        switch task.state {
        case .green:
            state.acknowledgedCompletedStamps[task.uniqueKey] = ackStamp
            previouslyActiveKeys.remove(task.uniqueKey)
        case .red:
            state.dismissedRedStamps[task.uniqueKey] = ackStamp
        case .yellow:
            return
        }
        pruneOldStampsLocked(now: now)
        saveLocked()
    }

    public func markAllGreenRead(currentTasks: [TaskItem], now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }

        var changed = false
        for task in currentTasks where task.state == .green {
            let ackStamp = max(task.stateTimestamp, now.timeIntervalSince1970)
            state.acknowledgedCompletedStamps[task.uniqueKey] = ackStamp
            previouslyActiveKeys.remove(task.uniqueKey)
            changed = true
        }
        if changed {
            pruneOldStampsLocked(now: now)
            saveLocked()
        }
    }

    private func pruneOldStampsLocked(now: Date) {
        let cutoff = now.timeIntervalSince1970 - 30 * 24 * 3600
        state.baselineTimestamp = max(state.baselineTimestamp, cutoff)
        state.acknowledgedCompletedStamps = state.acknowledgedCompletedStamps.filter { $0.value > cutoff }
        state.dismissedRedStamps = state.dismissedRedStamps.filter { $0.value > cutoff }
    }

    private func saveLocked() {
        let dir = storageURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: storageURL, options: .atomic)
        }
    }
}
