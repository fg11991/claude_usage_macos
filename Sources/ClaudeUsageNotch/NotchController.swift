import AppKit
import SwiftUI

/// Which statistic the notch is showing. `allCases` order = the cycle order.
enum StatsMode: String, CaseIterable {
    case subscription   // Claude.app plan quota (5h / weekly %) — via the cookie path
    case codeTokens     // Claude Code local token usage — via the transcripts
    case codex          // Codex plan usage (5h / weekly %) — via rollout files
    case deepseek       // DeepSeek API cost & balance
}

/// View-model shared between the controller and the SwiftUI content.
@MainActor
final class NotchViewModel: ObservableObject {
    @Published var expanded = false
    @Published var mode: StatsMode = .subscription
    @Published var showingSettings = false
    @Published var pillWidth: CGFloat = 0  // measured by SwiftUI, used for hover rect
    /// Which modes are available in the cycle (user-configurable, persisted).
    @Published private(set) var enabledSet: Set<StatsMode>

    let store: UsageStore             // subscription quota
    let tokenStore: TokenUsageStore   // Claude Code tokens
    let codexStore: CodexStore        // Codex plan usage
    let deepseekStore: DeepSeekStore  // DeepSeek cost & balance

    private static let enabledKey = "enabledModes"

    init(store: UsageStore = UsageStore(),
         tokenStore: TokenUsageStore = TokenUsageStore(),
         codexStore: CodexStore = CodexStore(),
         deepseekStore: DeepSeekStore = DeepSeekStore()) {
        self.store = store
        self.tokenStore = tokenStore
        self.codexStore = codexStore
        self.deepseekStore = deepseekStore
        self.enabledSet = Self.loadEnabled()
        // Land on the first enabled mode.
        self.mode = StatsMode.allCases.first(where: { enabledSet.contains($0) }) ?? .subscription
    }

    /// Enabled modes in canonical (cycle) order.
    var enabledModes: [StatsMode] { StatsMode.allCases.filter { enabledSet.contains($0) } }

    func isEnabled(_ m: StatsMode) -> Bool { enabledSet.contains(m) }

    /// Toggle whether a mode participates in the cycle. Never lets the set go empty.
    func setEnabled(_ m: StatsMode, _ on: Bool) {
        if !on && enabledSet.count == 1 && enabledSet.contains(m) { return } // keep at least one
        if on { enabledSet.insert(m) } else { enabledSet.remove(m) }
        UserDefaults.standard.set(enabledModes.map(\.rawValue), forKey: Self.enabledKey)
        if !enabledSet.contains(mode) {
            mode = enabledModes.first ?? .subscription
            refreshActive()
        }
    }

    private static func loadEnabled() -> Set<StatsMode> {
        if let arr = UserDefaults.standard.array(forKey: enabledKey) as? [String] {
            let set = Set(arr.compactMap(StatsMode.init(rawValue:)))
            if !set.isEmpty { return set }
        }
        return Set(StatsMode.allCases)
    }

    /// Advance to the next enabled mode (no-op when only one is enabled).
    func toggleMode() {
        let modes = enabledModes
        guard modes.count > 1, let idx = modes.firstIndex(of: mode) else { return }
        mode = modes[(idx + 1) % modes.count]
        refreshActive()
    }

    var activeIsRefreshing: Bool {
        switch mode {
        case .subscription: return store.isRefreshing
        case .codeTokens:   return tokenStore.isRefreshing
        case .codex:        return codexStore.isRefreshing
        case .deepseek:     return deepseekStore.isRefreshing
        }
    }

    func refreshActive() {
        switch mode {
        case .subscription: store.refresh()
        case .codeTokens:   tokenStore.refresh()
        case .codex:        codexStore.refresh()
        case .deepseek:     deepseekStore.refresh()
        }
    }
}

/// Owns the notch panel.
///
/// The window is a single fixed-size, top-anchored panel that never resizes —
/// resizing is what caused the hover flicker. Hover is detected by comparing the
/// live mouse location against the compact / expanded rects, with a short collapse
/// delay for hysteresis. While compact the panel ignores mouse events (so clicks
/// pass through to the menu bar); while expanded it accepts them (so the refresh
/// button works).
@MainActor
final class NotchController {
    private let vm: NotchViewModel
    private var panel: NSPanel?

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var collapseWorkItem: DispatchWorkItem?

    // Layout (logical points). Heights exclude the top inset, added per-screen.
    private let pillBandHeight: CGFloat = 22     // compact interactive band height (below the menu bar line is fine)
    private let cardWidth: CGFloat = 300
    private let cardBodyHeight: CGFloat = 250     // room for the window toggle + per-model picker list
    private let gapLeftOfNotch: CGFloat = 20      // fixed gap between content right edge and notch left edge
    private let hoverMargin: CGFloat = 6

    init() {
        self.vm = NotchViewModel()
    }

    func start() {
        let screen = NSScreen.notchScreen
        let topInset = screen.topInset

        let hosting = NSHostingView(rootView: NotchRootView(vm: vm, topInset: topInset))

        let panel = NSPanel(
            contentRect: windowRect(on: screen),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.ignoresMouseEvents = true     // compact: let clicks through
        panel.contentView = hosting
        panel.orderFrontRegardless()
        self.panel = panel

        installMouseMonitors()
        vm.store.start()
        vm.tokenStore.start()
        vm.codexStore.start()
        vm.deepseekStore.start()
    }

    // MARK: - Hover tracking

    private func installMouseMonitors() {
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            Task { @MainActor in self?.handleMouse() }
        }
        // Local monitor catches moves delivered to our own (expanded) window.
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
            Task { @MainActor in self?.handleMouse() }
            return event
        }
    }

    private func handleMouse() {
        let screen = NSScreen.notchScreen
        let mouse = NSEvent.mouseLocation
        let inActive = activeRect(on: screen).insetBy(dx: -hoverMargin, dy: -hoverMargin).contains(mouse)

        if inActive {
            collapseWorkItem?.cancel()
            if !vm.expanded { setExpanded(true) }
        } else if vm.expanded {
            scheduleCollapse()
        }
    }

    private func scheduleCollapse() {
        collapseWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.notchScreen
            if !self.activeRect(on: screen).insetBy(dx: -self.hoverMargin, dy: -self.hoverMargin).contains(mouse) {
                self.setExpanded(false)
            }
        }
        collapseWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func setExpanded(_ expanded: Bool) {
        guard vm.expanded != expanded else { return }
        panel?.ignoresMouseEvents = !expanded
        if !expanded { vm.showingSettings = false }   // leave settings when it collapses
        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
            vm.expanded = expanded
        }
    }

    /// The rect (screen coords) that should keep the UI alive for the current state.
    private func activeRect(on screen: NSScreen) -> NSRect {
        vm.expanded ? cardRect(on: screen) : pillRect(on: screen)
    }

    // MARK: - Geometry (screen coordinates, bottom-left origin)

    /// Left edge X of the physical notch on this screen.
    private func notchLeftX(on screen: NSScreen) -> CGFloat {
        let leftWing = screen.auxiliaryTopLeftArea?.width
            ?? (screen.frame.width / 2 - (screen.notchWidth ?? 0) / 2)
        return screen.frame.minX + leftWing
    }

    /// Fixed right edge of all content — stays gapLeftOfNotch pts left of the notch.
    private func rightEdge(on screen: NSScreen) -> CGFloat {
        return notchLeftX(on: screen) - gapLeftOfNotch
    }

    /// Window spans from the screen left edge (or cardWidth worth) to rightEdge.
    private func windowRect(on screen: NSScreen) -> NSRect {
        let right = rightEdge(on: screen)
        let height = screen.topInset + cardBodyHeight
        let width = max(cardWidth, right - screen.frame.minX)
        let x = right - width
        let y = screen.frame.maxY - height   // flush with the top
        return NSRect(x: x, y: y, width: width, height: height)
    }

    /// Compact pill rect: right edge fixed, width measured from SwiftUI.
    private func pillRect(on screen: NSScreen) -> NSRect {
        let right = rightEdge(on: screen)
        let w = vm.pillWidth > 0 ? vm.pillWidth : 130
        let height = max(pillBandHeight, screen.topInset)
        let x = right - w
        let y = screen.frame.maxY - height
        return NSRect(x: x, y: y, width: w, height: height)
    }

    /// Expanded card rect: right edge fixed, cardWidth wide.
    private func cardRect(on screen: NSScreen) -> NSRect {
        let right = rightEdge(on: screen)
        let height = screen.topInset + cardBodyHeight
        let x = right - cardWidth
        let y = screen.frame.maxY - height
        return NSRect(x: x, y: y, width: cardWidth, height: height)
    }
}
