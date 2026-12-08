import Foundation

public enum AIApp: String, Codable, CaseIterable, Sendable {
    case antigravity
    case codex
    case claude
    case workBuddy = "workbuddy"
    case cursor
    case qwenWork = "qwenwork"
    case openCode = "opencode"
    case cline

    public var displayName: String {
        switch self {
        case .antigravity: return "Antigravity"
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        case .workBuddy: return "WorkBuddy"
        case .cursor: return "Cursor"
        case .qwenWork: return "千问办公"
        case .openCode: return "OpenCode"
        case .cline: return "Cline / Roo Code"
        }
    }

    public var shortTag: String {
        switch self {
        case .antigravity: return "Gemini"
        case .codex: return "Codex"
        case .claude: return "Claude"
        case .workBuddy: return "WorkBuddy"
        case .cursor: return "Cursor"
        case .qwenWork: return "千问办公"
        case .openCode: return "OpenCode"
        case .cline: return "Cline/Roo"
        }
    }

    public var selectorTitle: String {
        switch self {
        case .antigravity: return "Gemini (AGY)"
        case .codex: return "Codex (GPT)"
        case .claude: return "Claude Code"
        case .workBuddy: return "WorkBuddy"
        case .cursor: return "Cursor"
        case .qwenWork: return "千问办公"
        case .openCode: return "OpenCode"
        case .cline: return "Cline / Roo"
        }
    }
}

public enum TaskLightState: String, Codable, CaseIterable, Sendable {
    case red
    case green
    case yellow

    public var priority: Int {
        switch self {
        case .red: return 0
        case .green: return 1
        case .yellow: return 2
        }
    }

    public var displayTitle: String {
        switch self {
        case .red: return "待处理"
        case .green: return "已完成 · 未读"
        case .yellow: return "进行中"
        }
    }
}

public enum RawConversationStatus: Equatable, Sendable {
    case needsInput(reason: String, stamp: TimeInterval)
    case running
    case completed(stamp: TimeInterval)
    case idle(stamp: TimeInterval)
}

public struct ObservedConversation: Equatable, Sendable {
    public let app: AIApp
    public let conversationId: String
    public let title: String
    public let subtitle: String
    public let rawStatus: RawConversationStatus
    public let updatedAt: Date
    public let projectName: String?

    public var uniqueKey: String {
        "\(app.rawValue):\(conversationId)"
    }

    public init(
        app: AIApp,
        conversationId: String,
        title: String,
        subtitle: String,
        rawStatus: RawConversationStatus,
        updatedAt: Date,
        projectName: String? = nil
    ) {
        self.app = app
        self.conversationId = conversationId
        self.title = title
        self.subtitle = subtitle
        self.rawStatus = rawStatus
        self.updatedAt = updatedAt
        self.projectName = projectName
    }
}

public struct TaskItem: Identifiable, Equatable, Sendable {
    public let uniqueKey: String
    public let app: AIApp
    public let conversationId: String
    public let title: String
    public let subtitle: String
    public let state: TaskLightState
    public let stateTimestamp: TimeInterval
    public let updatedAt: Date
    public let projectName: String?

    public var id: String { uniqueKey }

    public init(
        uniqueKey: String,
        app: AIApp,
        conversationId: String,
        title: String,
        subtitle: String,
        state: TaskLightState,
        stateTimestamp: TimeInterval,
        updatedAt: Date,
        projectName: String? = nil
    ) {
        self.uniqueKey = uniqueKey
        self.app = app
        self.conversationId = conversationId
        self.title = title
        self.subtitle = subtitle
        self.state = state
        self.stateTimestamp = stateTimestamp
        self.updatedAt = updatedAt
        self.projectName = projectName
    }
}
