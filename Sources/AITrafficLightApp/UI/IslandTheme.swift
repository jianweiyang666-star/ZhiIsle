import AITrafficLightCore
import SwiftUI

public enum IslandMood: String, CaseIterable, Sendable {
    case idle
    case working
    case done
    case attention

    public static func resolve(red: Int, yellow: Int, green: Int) -> IslandMood {
        if red > 0 { return .attention }
        if yellow > 0 { return .working }
        if green > 0 { return .done }
        return .idle
    }

    public var displayName: String {
        switch self {
        case .idle: return "空闲"
        case .working: return "进行中"
        case .done: return "已完成"
        case .attention: return "待处理"
        }
    }

    public var accentColor: Color {
        switch self {
        case .idle: return Color.white.opacity(0.65)
        case .working: return Color(red: 0.99, green: 0.76, blue: 0.24)
        case .done: return Color(red: 0.22, green: 0.87, blue: 0.56)
        case .attention: return Color(red: 1.0, green: 0.36, blue: 0.38)
        }
    }

    public var ambientGlow: Color {
        switch self {
        case .idle: return Color.white.opacity(0.10)
        case .working: return Color(red: 0.90, green: 0.69, blue: 0.48).opacity(0.28)
        case .done: return Color(red: 0.22, green: 0.88, blue: 0.56).opacity(0.32)
        case .attention: return Color(red: 1.0, green: 0.34, blue: 0.36).opacity(0.38)
        }
    }
}

public enum IslandTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case xiaozhi

    public var id: String { rawValue }

    public var displayName: String { "小智" }

    public var menuTitle: String { "小智（专属手绘动效）" }

    public var symbolName: String { "cup.and.saucer.fill" }

    public var chipAccent: Color {
        Color(red: 0.84, green: 0.61, blue: 0.42)
    }

    public func headline(mood: IslandMood, red: Int, yellow: Int, green: Int) -> String {
        switch mood {
        case .attention:
            return red > 0 ? "小智推眼镜思考：\(red) 条等你拍板 💡" : "小智托腮亮灯泡等你确认啦 💡"
        case .working:
            return yellow > 0 ? "小智端电脑盯着 \(yellow) 个任务 💻" : "小智边喝手冲边认真写代码 💻"
        case .done:
            return green > 0 ? "小智举咖啡比耶！\(green) 个快验收 ☕" : "任务搞定，小智干杯庆祝一下 ☕"
        case .idle:
            return "小智摘掉眼镜盖被补觉中 zZz"
        }
    }

    public func subtitle(mood: IslandMood, red: Int, yellow: Int, green: Int) -> String {
        var parts: [String] = []
        if red > 0 { parts.append("\(red) 待处理") }
        if yellow > 0 { parts.append("\(yellow) 进行中") }
        if green > 0 { parts.append("\(green) 已完成未读") }
        if !parts.isEmpty {
            return parts.joined(separator: " · ")
        }
        return "点我干杯互动 · 支持 8 大 AI Agent 平台监控"
    }

    public func pokeMessage(count: Int) -> String {
        let pool = [
            "来口深烘美式，代码思路瞬间在线 ☕",
            "推一下眼镜，灵感灯泡叮一下就亮 💡",
            "刚跑完步活动筋骨，随时陪你开干 ✨"
        ]
        return pool[abs(count) % pool.count]
    }
}
