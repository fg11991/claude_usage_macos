import SwiftUI
import AppKit

// MARK: - Preference key for pill width measurement

struct PillWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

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
        ZStack(alignment: .topTrailing) {
            if vm.expanded {
                ExpandedCard(vm: vm, topInset: topInset)
                    .transition(.opacity)
            } else {
                CompactPill(vm: vm, topInset: topInset)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .ignoresSafeArea()
        .onPreferenceChange(PillWidthKey.self) { width in
            DispatchQueue.main.async {
                vm.pillWidth = width
            }
        }
    }
}

// MARK: - Compact (always-on, sits in the menu-bar band left of the notch)

struct CompactPill: View {
    @ObservedObject var vm: NotchViewModel
    @ObservedObject var store: UsageStore
    @ObservedObject var tokenStore: TokenUsageStore
    @ObservedObject var codexStore: CodexStore
    @ObservedObject var deepseekStore: DeepSeekStore
    let topInset: CGFloat

    init(vm: NotchViewModel, topInset: CGFloat) {
        self.vm = vm
        self.store = vm.store
        self.tokenStore = vm.tokenStore
        self.codexStore = vm.codexStore
        self.deepseekStore = vm.deepseekStore
        self.topInset = topInset
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Text(label)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .monospacedDigit()
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Capsule().fill(.black.opacity(0.45)))
        .frame(height: topInset, alignment: .center)
        .background(GeometryReader { geo in
            Color.clear.preference(key: PillWidthKey.self, value: geo.size.width)
        })
    }

    private var icon: String {
        switch vm.mode {
        case .subscription: return "gauge.with.dots.needle.33percent"
        case .codeTokens:   return "chevron.left.forwardslash.chevron.right"
        case .codex:        return "curlybraces"
        case .deepseek:     return "yensign.circle"
        }
    }

    private var label: String {
        switch vm.mode {
        case .subscription:
            return store.hasData ? "\(Int(store.snapshot.fiveHourPercent.rounded()))%" : "··"
        case .codeTokens:
            guard tokenStore.hasData, !tokenStore.snapshot.models.isEmpty else { return "··" }
            let sel = tokenStore.selection
            let v = tokenStore.snapshot.tokens(for: sel, window: tokenStore.window)
            return "\(selectionName(sel)) \(formatTokens(v))"
        case .codex:
            return codexStore.hasData ? "\(Int(codexStore.snapshot.fiveHourPercent.rounded()))%" : "··"
        case .deepseek:
            guard deepseekStore.hasData else { return "··" }
            if deepseekStore.pillMode == .balance {
                return "deepseek \(formatCost(deepseekStore.snapshot.totalBalance))"
            } else {
                let snap = deepseekStore.snapshot
                guard !snap.models.isEmpty else { return "··" }
                let sel = deepseekStore.selection
                let v = snap.tokens(for: sel, window: deepseekStore.window)
                return "\(selectionName(sel)) \(formatTokens(v))"
            }
        }
    }

    private var tint: Color {
        switch vm.mode {
        case .subscription:
            return store.hasData ? usageTint(for: store.snapshot.fiveHourPercent) : .white.opacity(0.8)
        case .codeTokens:
            return tokenStore.hasData ? Color(red: 0.45, green: 0.82, blue: 0.95) : .white.opacity(0.8)
        case .codex:
            return codexStore.hasData ? usageTint(for: codexStore.snapshot.fiveHourPercent) : .white.opacity(0.8)
        case .deepseek:
            return deepseekStore.hasData ? Color(red: 0.27, green: 0.73, blue: 0.36) : .white.opacity(0.8)
        }
    }
}

// MARK: - Expanded (on hover: drops down from the top)

struct ExpandedCard: View {
    @ObservedObject var vm: NotchViewModel
    @ObservedObject var store: UsageStore
    @ObservedObject var tokenStore: TokenUsageStore
    @ObservedObject var codexStore: CodexStore
    @ObservedObject var deepseekStore: DeepSeekStore
    let topInset: CGFloat

    init(vm: NotchViewModel, topInset: CGFloat) {
        self.vm = vm
        self.store = vm.store
        self.tokenStore = vm.tokenStore
        self.codexStore = vm.codexStore
        self.deepseekStore = vm.deepseekStore
        self.topInset = topInset
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(titleText)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                HStack(spacing: 13) {
                    SettingsButton(isOn: vm.showingSettings) { vm.showingSettings.toggle() }
                    if !vm.showingSettings {
                        ModeToggleButton(vm: vm)
                        RefreshButton(isRefreshing: vm.activeIsRefreshing) { vm.refreshActive() }
                    }
                    QuitButton()
                }
            }

            if vm.showingSettings {
                settingsBody
            } else {
                switch vm.mode {
                case .subscription: subscriptionBody
                case .codeTokens:   tokenBody
                case .codex:        codexBody
                case .deepseek:     deepseekBody
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, max(0, topInset - 2))
        .padding(.bottom, 14)
        .frame(width: 290, alignment: .leading)
        .background(NotchShape().fill(Color.black))
    }

    private var titleText: String {
        if vm.showingSettings { return "选择监测模式" }
        return modeName(vm.mode)
    }

    private let codeAccent = Color(red: 0.45, green: 0.82, blue: 0.95)

    // MARK: subscription quota

    @ViewBuilder private var subscriptionBody: some View {
        UsageRow(title: "5 小时会话",
                 percent: store.snapshot.fiveHourPercent,
                 resetAt: store.snapshot.fiveHourResetAt,
                 hasData: store.hasData)
        UsageRow(title: "本周（全部模型）",
                 percent: store.snapshot.weeklyPercent,
                 resetAt: store.snapshot.weeklyResetAt,
                 hasData: store.hasData)
        subscriptionFooter
    }

    @ViewBuilder private var subscriptionFooter: some View {
        if let err = store.lastError {
            footerText(errorHint(err), color: .red.opacity(0.85))
        } else if !store.hasData {
            footerText("加载中…", color: .white.opacity(0.45))
        } else {
            footerText("更新于 \(relativeUpdated(store.snapshot.updatedAt))", color: .white.opacity(0.45))
        }
    }

    // MARK: Codex plan usage (used-style, mirrors subscription)

    @ViewBuilder private var codexBody: some View {
        UsageRow(title: "5 小时会话",
                 percent: codexStore.snapshot.fiveHourPercent,
                 resetAt: codexStore.snapshot.fiveHourResetAt,
                 hasData: codexStore.hasData)
        UsageRow(title: "本周",
                 percent: codexStore.snapshot.weeklyPercent,
                 resetAt: codexStore.snapshot.weeklyResetAt,
                 hasData: codexStore.hasData)
        codexFooter
    }

    @ViewBuilder private var codexFooter: some View {
        if let err = codexStore.lastError {
            footerText(codexErrorHint(err), color: .red.opacity(0.85))
        } else if !codexStore.hasData {
            footerText("加载中…", color: .white.opacity(0.45))
        } else if let dataAt = codexStore.snapshot.dataAt {
            // The number only moves when Codex runs — show how old this snapshot is.
            footerText("已用量 · Codex 数据 \(relativeUpdated(dataAt))", color: .white.opacity(0.45))
        } else {
            footerText("已用量（Codex 本地快照）", color: .white.opacity(0.45))
        }
    }

    // MARK: Settings — pick which modes participate in the cycle

    @ViewBuilder private var settingsBody: some View {
        Text("勾选要在刘海循环切换的模式")
            .font(.system(size: 10))
            .foregroundStyle(.white.opacity(0.5))
        VStack(spacing: 4) {
            ForEach(StatsMode.allCases, id: \.self) { m in
                ModeCheckRow(title: modeName(m),
                             isOn: vm.isEnabled(m),
                             isCurrent: vm.mode == m) { vm.setEnabled(m, $0) }
            }
        }
        footerText("至少保留一个模式", color: .white.opacity(0.4))
    }

    // MARK: Claude Code tokens

    @ViewBuilder private var tokenBody: some View {
        let snap = tokenStore.snapshot
        let sel = tokenStore.selection
        let win = tokenStore.window

        // Model name + the 今日 / 5 小时 picker (lives in the drop-down body, clear of the notch).
        HStack {
            Text(selectionName(sel))
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
            Spacer()
            WindowToggle(window: win) { tokenStore.selectWindow($0) }
        }

        // Headline number for the chosen model + window.
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(tokenStore.hasData ? formatTokens(snap.tokens(for: sel, window: win)) : "··")
                .font(.system(size: 21, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
            Text(win == .today ? "今日" : "5 小时块")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.5))
            Spacer()
        }
        if win == .block, let r = snap.blockResetAt {
            Text("重置于 \(resetString(r))")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.45))
        }

        if !snap.models.isEmpty {
            Rectangle().fill(.white.opacity(0.1)).frame(height: 1).padding(.vertical, 1)
            VStack(spacing: 3) {
                ModelPickRow(name: "全部", value: win == .today ? snap.totalToday : snap.totalBlock,
                             isSelected: sel == .all, accent: codeAccent) { tokenStore.select(.all) }
                ForEach(snap.models.prefix(5), id: \.model) { m in
                    ModelPickRow(name: shortModelName(m.model),
                                 value: win == .today ? m.todayTokens : m.blockTokens,
                                 isSelected: sel == .model(m.model), accent: codeAccent) { tokenStore.select(.model(m.model)) }
                }
            }
        }

        tokenFooter
    }

    @ViewBuilder private var tokenFooter: some View {
        if let err = tokenStore.lastError {
            footerText("读取本地记录失败：\(err)", color: .red.opacity(0.85))
        } else if !tokenStore.hasData {
            footerText("读取中…", color: .white.opacity(0.45))
        } else if tokenStore.snapshot.models.isEmpty {
            footerText("暂无 Claude Code token 记录", color: .white.opacity(0.45))
        } else {
            footerText("更新于 \(relativeUpdated(tokenStore.snapshot.updatedAt))", color: .white.opacity(0.45))
        }
    }

    // MARK: DeepSeek

    @ViewBuilder private var deepseekBody: some View {
        let snap = deepseekStore.snapshot
        let sel = deepseekStore.selection
        let win = deepseekStore.window
        let accent = Color(red: 0.27, green: 0.73, blue: 0.36)

        // Pill display toggle: 余额 / 用量
        HStack {
            Text("刘海显示")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.85))
            Spacer()
            PillModeToggle(mode: deepseekStore.pillMode) { deepseekStore.togglePillMode() }
        }

        Rectangle().fill(.white.opacity(0.1)).frame(height: 1).padding(.vertical, 1)

        // Balance section
        BalanceRow(title: "总余额", value: formatCost(snap.totalBalance), accent: accent)
        BalanceRow(title: "赠送余额", value: formatCost(snap.grantedBalance), accent: accent)
        BalanceRow(title: "充值余额", value: formatCost(snap.toppedUpBalance), accent: accent)

        // Token usage section
        if !snap.models.isEmpty {
            Rectangle().fill(.white.opacity(0.1)).frame(height: 1).padding(.vertical, 1)

            HStack {
                Text(selectionName(sel))
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                Spacer()
                WindowToggle(window: win) { deepseekStore.selectWindow($0) }
            }

            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(deepseekStore.hasData ? formatTokens(snap.tokens(for: sel, window: win)) : "··")
                    .font(.system(size: 21, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                Text(win == .today ? "今日" : "5 小时块")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.5))
                Spacer()
            }
            if win == .block, let r = snap.blockResetAt {
                Text("重置于 \(resetString(r))")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
            }

            VStack(spacing: 3) {
                ModelPickRow(name: "全部", value: win == .today ? snap.totalToday : snap.totalBlock,
                             isSelected: sel == .all, accent: accent) { deepseekStore.select(.all) }
                ForEach(snap.models.prefix(5), id: \.model) { m in
                    ModelPickRow(name: shortModelName(m.model),
                                 value: win == .today ? m.todayTokens : m.blockTokens,
                                 isSelected: sel == .model(m.model), accent: accent) { deepseekStore.select(.model(m.model)) }
                }
            }
        }

        deepseekFooter
    }

    @ViewBuilder private var deepseekFooter: some View {
        if let err = deepseekStore.lastError {
            footerText(deepseekErrorHint(err), color: .red.opacity(0.85))
        } else if !deepseekStore.hasData {
            footerText("查询中…", color: .white.opacity(0.45))
        } else {
            footerText("更新于 \(relativeUpdated(deepseekStore.snapshot.updatedAt))", color: .white.opacity(0.45))
        }
    }

    private func footerText(_ s: String, color: Color) -> some View {
        Text(s)
            .font(.system(size: 10))
            .foregroundStyle(color)
            .lineLimit(2)
    }
}

private func deepseekErrorHint(_ raw: String) -> String {
    if raw.contains("DeepSeek API Key") || raw.contains("API Key") { return "未找到 API Key\n请创建 ~/.deepseek/config.json 或设置环境变量" }
    if raw.contains("HTTP 401") || raw.contains("HTTP 403") { return "API Key 无效或已过期" }
    return "更新失败（点刷新重试）"
}

private func errorHint(_ raw: String) -> String {
    if raw.contains("Keychain") { return "更新失败：钥匙串授权被拒，请允许访问 Claude Safe Storage" }
    if raw.contains("sessionKey") { return "更新失败：未找到登录会话（请确认已登录 Claude 桌面端）" }
    if raw.contains("HTTP 401") || raw.contains("HTTP 403") { return "更新失败：登录已过期或被拒绝" }
    return "更新失败（点刷新重试）"
}

// MARK: - Buttons

private struct ModeToggleButton: View {
    @ObservedObject var vm: NotchViewModel
    var body: some View {
        Button(action: { vm.toggleMode() }) {
            Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
        }
        .buttonStyle(.plain)
        .help(modeHelp(vm.mode))
    }
}

private struct RefreshButton: View {
    let isRefreshing: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .rotationEffect(.degrees(isRefreshing ? 360 : 0))
                .animation(isRefreshing
                           ? .linear(duration: 0.8).repeatForever(autoreverses: false)
                           : .default,
                           value: isRefreshing)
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

private struct SettingsButton: View {
    let isOn: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: isOn ? "chevron.backward" : "slider.horizontal.3")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isOn ? Color(red: 0.45, green: 0.82, blue: 0.95) : .white.opacity(0.85))
        }
        .buttonStyle(.plain)
        .help("选择监测模式")
    }
}

/// A checkbox row in the settings view: enable/disable a mode in the cycle.
private struct ModeCheckRow: View {
    let title: String
    let isOn: Bool
    let isCurrent: Bool
    let onToggle: (Bool) -> Void

    private let accent = Color(red: 0.45, green: 0.82, blue: 0.95)

    var body: some View {
        Button(action: { onToggle(!isOn) }) {
            HStack(spacing: 8) {
                Image(systemName: isOn ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13))
                    .foregroundStyle(isOn ? accent : .white.opacity(0.35))
                Text(title)
                    .font(.system(size: 12, weight: isCurrent ? .semibold : .regular))
                    .foregroundStyle(.white.opacity(isOn ? 0.95 : 0.6))
                    .lineLimit(1)
                Spacer()
                if isCurrent {
                    Text("当前")
                        .font(.system(size: 9))
                        .foregroundStyle(accent)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A selectable model row in token mode. Tap to focus that model (or "全部").
private struct ModelPickRow: View {
    let name: String
    let value: Int
    let isSelected: Bool
    let accent: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 9))
                    .foregroundStyle(isSelected ? accent : .white.opacity(0.3))
                Text(name)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .white : .white.opacity(0.7))
                    .lineLimit(1)
                Spacer()
                Text(formatTokens(value))
                    .font(.system(size: 11, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? .white : .white.opacity(0.7))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Small segmented control: 今日 vs 5 小时块.
private struct WindowToggle: View {
    let window: TokenWindow
    let onSelect: (TokenWindow) -> Void

    private let accent = Color(red: 0.45, green: 0.82, blue: 0.95)

    var body: some View {
        HStack(spacing: 2) {
            seg("今日", .today)
            seg("5 小时", .block)
        }
        .padding(2)
        .background(Capsule().fill(.white.opacity(0.08)))
    }

    private func seg(_ title: String, _ w: TokenWindow) -> some View {
        let on = window == w
        return Button(action: { onSelect(w) }) {
            Text(title)
                .font(.system(size: 10, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? .black : .white.opacity(0.7))
                .padding(.horizontal, 9)
                .padding(.vertical, 2)
                .background(Capsule().fill(on ? accent : .clear))
        }
        .buttonStyle(.plain)
    }
}

/// Display label for the current model selection.
func selectionName(_ sel: ModelSelection) -> String {
    switch sel {
    case .all:          return "全部"
    case .model(let m): return shortModelName(m)
    }
}

// MARK: - Rows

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

private struct TokenRow: View {
    let title: String
    let value: String
    var resetAt: Date? = nil
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                Text(value)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
            }
            if let resetAt {
                Text("重置于 \(resetString(resetAt))")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
            } else if let subtitle {
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
    }
}

private struct BalanceRow: View {
    let title: String
    let value: String
    let accent: Color

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.85))
            Spacer()
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(accent)
        }
    }
}

private struct PillModeToggle: View {
    let mode: PillDisplayMode
    let onSelect: () -> Void
    private let accent = Color(red: 0.27, green: 0.73, blue: 0.36)

    var body: some View {
        HStack(spacing: 2) {
            seg("余额", PillDisplayMode.balance)
            seg("用量", PillDisplayMode.tokens)
        }
        .padding(2)
        .background(Capsule().fill(.white.opacity(0.08)))
    }

    private func seg(_ title: String, _ m: PillDisplayMode) -> some View {
        let on = mode == m
        return Button(action: { onSelect() }) {
            Text(title)
                .font(.system(size: 10, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? .black : .white.opacity(0.7))
                .padding(.horizontal, 9)
                .padding(.vertical, 2)
                .background(Capsule().fill(on ? accent : .clear))
        }
        .buttonStyle(.plain)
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

func formatCost(_ cost: Double) -> String {
    String(format: "¥%.2f", cost)
}

private func modeHelp(_ mode: StatsMode) -> String { "切换统计模式" }

/// Display name for a stats mode (titles + settings rows).
func modeName(_ mode: StatsMode) -> String {
    switch mode {
    case .subscription: return "Claude 用量"
    case .codeTokens:   return "Claude Code 用量"
    case .codex:        return "Codex 用量"
    case .deepseek:     return "DeepSeek 消费"
    }
}

func codexErrorHint(_ raw: String) -> String {
    if raw.contains("notFound") { return "未找到 Codex 记录（Codex 未安装或未使用过）" }
    if raw.contains("noRateLimits") { return "Codex 暂无用量数据（先在 Codex 里跑一次）" }
    return "读取 Codex 用量失败（点刷新重试）"
}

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
