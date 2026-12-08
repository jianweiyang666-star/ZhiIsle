import AppKit
import SwiftUI

@MainActor
enum SnapshotPreviewRenderer {
    static func renderAll(to outputDir: URL) throws {
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        try savePNG(
            view: xiaozhiMoodsMatrixView,
            to: outputDir.appendingPathComponent("01_xiaozhi_moods.png")
        )
        try savePNG(
            view: expandedIslandPreview(mood: .working, isNotch: true),
            to: outputDir.appendingPathComponent("02_expanded_working.png")
        )
        try savePNG(
            view: expandedIslandPreview(mood: .attention, isNotch: true),
            to: outputDir.appendingPathComponent("03_expanded_attention.png")
        )
        try savePNG(
            view: expandedIslandPreview(mood: .done, isNotch: false),
            to: outputDir.appendingPathComponent("04_expanded_done.png")
        )
        try savePNG(
            view: xiaozhiExcursionShowcaseView,
            to: outputDir.appendingPathComponent("05_xiaozhi_excursion.png")
        )
    }

    private static var xiaozhiMoodsMatrixView: some View {
        let moods: [IslandMood] = [.idle, .working, .attention, .done]
        return VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("小智灵动岛 · 专属手绘 4 状态动效")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text("盖被补觉 · 端电脑手冲 · 推眼镜亮灯泡思考 · 举咖啡比耶庆祝")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.65))
            }

            HStack(spacing: 14) {
                ForEach(moods, id: \.self) { mood in
                    VStack(spacing: 8) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color.black)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .strokeBorder(
                                            mood == .idle ? Color.white.opacity(0.14) : mood.accentColor.opacity(0.40),
                                            lineWidth: 0.9
                                        )
                                )
                            CompanionRendererView(theme: .xiaozhi, mood: mood, size: 68, staticTime: 1.15)
                        }
                        .frame(width: 116, height: 92)

                        HStack(spacing: 5) {
                            Circle().fill(mood.accentColor).frame(width: 7, height: 7)
                            Text(mood.displayName)
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.88))
                        }
                    }
                }
            }
        }
        .padding(26)
        .background(Color(red: 0.08, green: 0.09, blue: 0.12))
        .preferredColorScheme(.dark)
    }

    private static var xiaozhiExcursionShowcaseView: some View {
        let rows: [(String, IslandMood, Double)] = [
            ("1. 跳出左框 · 左侧留手冲热咖啡徽章，小智跃出巡游", .working, 4.95),
            ("2. 4 帧流畅奔跑 · 沿灵动岛底边快跑（带焦糖银霜星芒光流）", .working, 7.10),
            ("3. 4 帧欢呼跳舞 · 停驻底边蹦跳庆祝（脚下暖金光环 + 音符）", .working, 10.65),
            ("4. 果冻回弹回框 · 跳回左框瞬间暖金银霜涟漪迸发", .working, 21.56),
            ("5. 待处理秒归位 · 一旦出现红灯立刻回框推眼镜亮灯泡", .attention, 8.50)
        ]

        return VStack(alignment: .leading, spacing: 14) {
            Text("小智灵动岛 · 专属绕岛巡游 & 回框特效")
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .foregroundStyle(.white)

            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                excursionDemoRow(label: row.0, mood: row.1, time: row.2)
            }
        }
        .padding(22)
        .background(
            LinearGradient(
                colors: [Color(red: 0.14, green: 0.16, blue: 0.24), Color(red: 0.09, green: 0.10, blue: 0.16)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .preferredColorScheme(.dark)
    }

    private static func excursionDemoRow(label: String, mood: IslandMood, time: Double) -> some View {
        let coord = MonitorCoordinator()
        coord.theme = .xiaozhi
        coord.hasNotchScreen = true
        coord.dockMode = .notch
        coord.notchPhysicalWidth = 176
        coord.notchHeight = 32
        coord.previewMoodOverride = mood
        coord.isDrawerOpen = false

        let size = IslandMetrics.compactIslandSize(for: coord)
        let overlayW = size.width + IslandPerimeterMetrics.sideMargin * 2
        let overlayH = size.height + IslandPerimeterMetrics.bottomMargin + 6

        return VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.82))

            ZStack(alignment: .top) {
                LinearGradient(
                    colors: [Color(red: 0.54, green: 0.78, blue: 0.88), Color(red: 0.70, green: 0.86, blue: 0.94)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 560, height: 70)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                DynamicIslandView(
                    coordinator: coord,
                    onTapExpand: { _ in },
                    onHoverChanged: { _ in },
                    onCycleDockMode: {},
                    onResetPosition: {},
                    onClose: {},
                    staticTime: time
                )
                .frame(width: size.width, height: size.height + 6, alignment: .top)

                WhalePerimeterOverlayView(coordinator: coord, staticTime: time)
                    .frame(width: overlayW, height: overlayH, alignment: .top)
            }
            .frame(width: 560, height: 70, alignment: .top)
        }
    }

    private static func expandedIslandPreview(mood: IslandMood, isNotch: Bool) -> some View {
        let coord = MonitorCoordinator()
        coord.theme = .xiaozhi
        coord.hasNotchScreen = isNotch
        coord.dockMode = isNotch ? .notch : .topIsland
        coord.notchPhysicalWidth = 176
        coord.notchHeight = 32
        coord.previewMoodOverride = mood
        coord.isDrawerOpen = true

        let size = IslandMetrics.expandedIslandSize(for: coord)
        return ZStack(alignment: .top) {
            LinearGradient(
                colors: [
                    Color(red: 0.16, green: 0.24, blue: 0.44),
                    Color(red: 0.34, green: 0.20, blue: 0.38),
                    Color(red: 0.14, green: 0.28, blue: 0.40)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            DynamicIslandView(
                coordinator: coord,
                onTapExpand: { _ in },
                onHoverChanged: { _ in },
                onCycleDockMode: {},
                onResetPosition: {},
                onClose: {},
                staticTime: 1.85
            )
            .frame(width: size.width + 36, height: size.height + 32, alignment: .top)
        }
        .frame(width: size.width + 76, height: size.height + 64, alignment: .top)
        .preferredColorScheme(.dark)
    }

    private static func savePNG<V: View>(view: V, to url: URL) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2.0
        guard let cgImage = renderer.cgImage else {
            throw NSError(domain: "SnapshotPreviewRenderer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to render CGImage"])
        }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "SnapshotPreviewRenderer", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
        }
        try data.write(to: url, options: .atomic)
    }
}
