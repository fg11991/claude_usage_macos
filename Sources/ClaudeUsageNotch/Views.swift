import SwiftUI
import AppKit

// MARK: - Notch shape (square top, rounded bottom — visually extends the notch)

struct NotchShape: Shape {
    var bottomRadius: CGFloat = 14
    func path(in r: CGRect) -> Path {
        let radius = min(bottomRadius, r.height / 2, r.width / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - radius))
        p.addQuadCurve(to: CGPoint(x: r.maxX - radius, y: r.maxY),
                       control: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + radius, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY - radius),
                       control: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Root

struct NotchRootView: View {
    @ObservedObject var vm: NotchViewModel
    let topInset: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            if vm.expanded {
                ExpandedCard(store: vm.store, topInset: topInset)
                    .transition(.opacity)
            } else {
                CompactPill(store: vm.store, topInset: topInset)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
    }
}

// MARK: - Compact (always-on: 5-hour usage, sits in the menu-bar band)

struct CompactPill: View {
    @ObservedObject var store: UsageStore
    let topInset: CGFloat

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "gauge.with.dots.needle.33percent")
                .font(.system(size: 10, weight: .semibold))
            Text(label)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .monospacedDigit()
        }
        .foregroundStyle(store.hasData ? usageTint(for: store.snapshot.fiveHourPercent) : .white.opacity(0.8))
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Capsule().fill(.black.opacity(0.45)))
        .frame(height: topInset, alignment: .center)   // vertically center in the band
        .padding(.leading, 2)
    }

    private var label: String {
        store.hasData ? "\(Int(store.snapshot.fiveHourPercent.rounded()))%" : "··"
    }
}

// MARK: - Expanded (on hover: 5-hour + weekly, drops down from the top)

struct ExpandedCard: View {
    @ObservedObject var store: UsageStore
    let topInset: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("Claude 用量")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                HStack(spacing: 14) {
                    RefreshButton(store: store)
                    QuitButton()
                }
            }

            UsageRow(title: "5 小时会话",
                     percent: store.snapshot.fiveHourPercent,
                     resetAt: store.snapshot.fiveHourResetAt,
                     hasData: store.hasData)
            UsageRow(title: "本周（全部模型）",
                     percent: store.snapshot.weeklyPercent,
                     resetAt: store.snapshot.weeklyResetAt,
                     hasData: store.hasData)

            footer
        }
        .padding(.horizontal, 16)
        .padding(.top, max(0, topInset - 2))
        .padding(.bottom, 14)
        .frame(width: 290, alignment: .leading)
        .background(NotchShape().fill(Color.black))
    }

    @ViewBuilder private var footer: some View {
        if let err = store.lastError {
            Text(errorHint(err))
                .font(.system(size: 10))
                .foregroundStyle(.red.opacity(0.85))
                .lineLimit(2)
        } else if !store.hasData {
            Text("加载中…")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.45))
        } else {
            Text("更新于 \(relativeUpdated(store.snapshot.updatedAt))")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.45))
        }
    }
}

private func errorHint(_ raw: String) -> String {
    if raw.contains("Keychain") { return "更新失败：钥匙串授权被拒，请允许访问 Claude Safe Storage" }
    if raw.contains("sessionKey") { return "更新失败：未找到登录会话（请确认已登录 Claude 桌面端）" }
    if raw.contains("HTTP 401") || raw.contains("HTTP 403") { return "更新失败：登录已过期或被拒绝" }
    return "更新失败（点刷新重试）"
}

private struct RefreshButton: View {
    @ObservedObject var store: UsageStore
    var body: some View {
        Button(action: { store.refresh() }) {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .rotationEffect(.degrees(store.isRefreshing ? 360 : 0))
                .animation(store.isRefreshing
                           ? .linear(duration: 0.8).repeatForever(autoreverses: false)
                           : .default,
                           value: store.isRefreshing)
        }
        .buttonStyle(.plain)
        .help("刷新")
    }
}

private struct QuitButton: View {
    var body: some View {
        Button(action: { NSApplication.shared.terminate(nil) }) {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
        }
        .buttonStyle(.plain)
        .help("退出")
    }
}

private struct UsageRow: View {
    let title: String
    let percent: Double
    let resetAt: Date?
    let hasData: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                Text(hasData ? "\(Int(percent.rounded()))%" : "··")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(hasData ? usageTint(for: percent) : .white.opacity(0.5))
            }
            ProgressBar(fraction: hasData ? percent / 100 : 0, tint: usageTint(for: percent))
            if let resetAt {
                Text("重置于 \(resetString(resetAt))")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
    }
}

private struct ProgressBar: View {
    let fraction: Double
    let tint: Color
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.15))
                Capsule().fill(tint)
                    .frame(width: max(4, geo.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 6)
    }
}

// MARK: - Helpers

func usageTint(for percent: Double) -> Color {
    switch percent {
    case ..<60: return .green
    case ..<85: return .yellow
    default: return .red
    }
}

private func resetString(_ date: Date) -> String {
    let f = DateFormatter()
    f.dateFormat = "EEE HH:mm"
    f.locale = Locale(identifier: "zh_CN")
    return f.string(from: date)
}

private func relativeUpdated(_ date: Date) -> String {
    let f = RelativeDateTimeFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.unitsStyle = .short
    return f.localizedString(for: date, relativeTo: Date())
}
