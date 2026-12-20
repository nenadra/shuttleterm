//
//  ShuttleTerminalSession.swift
//  ShuttleTerm
//

import AppKit
import QuartzCore

final class ShuttleTerminalSession: NSObject, NSWindowDelegate, LocalProcessTerminalViewDelegate, NSSearchFieldDelegate {
    let window: NSWindow
    let command: String
    let afterCommand: String
    let hostTitle: String
    let reuseKey: String
    let reconnect: Bool
    let attentionId = UUID().uuidString
    var layoutFrame: NSRect?
    /// Parked overflow stays out of hit-testing. AppKit can still return an
    /// `orderOut` window from `windowNumber(at:)` and steal hover-focus from
    /// the two visible columns.
    var workspaceParked = false {
        didSet {
            window.ignoresMouseEvents = workspaceParked && !isClosing
        }
    }
    var isClosing = false

    private let terminal: ShuttleTermView
    private var theme: ShuttleTerminalTheme
    private let findBar = NSView()
    private let findField = NSSearchField()
    private let findCountLabel = NSTextField(labelWithString: "")
    private var findBarHeight: NSLayoutConstraint!
    private var postedTitle = ""
    private var directory: String?
    private var running = true
    private var fontSize: CGFloat
    private var fontFamily: String
    private var commandSent = false
    private var afterSent = false
    private var findVisible = false
    private var titlebarShown = false
    private var pointerInside = false
    private weak var hoverView: HoverContentView?
    private var mouseMonitor: Any?
    private let titlebarOverlay = TitlebarOverlayView()
    private let dimOverlay = FocusDimView()
    private let focusBorder = FocusBorderView()
    private let lockOverlay = ShuttleLockOverlayView()
    private var modeToast: ModeToastView?
    private var modeToastWork: DispatchWorkItem?
    private var lastMouseToggleAt: TimeInterval = 0
    private var appLocked = false
    private let titleLabel = NSTextField(labelWithString: "")
    private let gutter: CGFloat = 12
    private var terminalPadTop: NSLayoutConstraint!
    private var terminalPadLeading: NSLayoutConstraint!
    private var terminalPadTrailing: NSLayoutConstraint!
    private var terminalPadBottom: NSLayoutConstraint!
    private var holderLeading: NSLayoutConstraint!
    private var holderTrailing: NSLayoutConstraint!
    private var panClipActive = false
    private var edgePad: CGFloat = 12
    private var rewritingInput = false
    private var grokPending = false
    private var grokLaunchSent = false
    private var grokDidRun = false
    private var grokPendingAt: Date?
    private var didWipeShellForGrok = false
    private var lastAltScreen = false
    private var paddingCheckWork: DispatchWorkItem?
    private var backgroundOpaqueWork: DispatchWorkItem?
    private var resignKeyOpaqueWork: DispatchWorkItem?
    private var chromeDragActive = false
    private var chromeDragStartFrame: NSRect?
    private var droppedToLoginShell = false
    private var cancelReconnect = false
    private var awaitingReconnect = false
    private var reconnectWork: DispatchWorkItem?
    private var afterPoll: DispatchWorkItem?
    private var afterWatchStart: Date?
    private var lastHostOutput: Date?
    private var recentOutput = ""
    private var sawUnexpectedDrop = false
    private var typedQueue: [String] = []
    private var restoring = false
    private var pendingRestoreText: String?
    private var deferredStartShell = false
    private var restoreReady = false
    private var resumeAgentOnStart = false
    private var restoredWithoutLiveAgent = false
    private var restoredGrokSessionId: String?
    private var restoredGrokCwd: String?
    private var restoredAgentKind: ShuttleAgentKind?
    private var isSnappingPad = false
    private var rebootHoldActive = false
    private var typedInputLine = ""
    private var launchingSuccessor = false
    private var chromeHovered = false
    private var commandPeeking = false
    private var chromeShowWork: DispatchWorkItem?
    private static let chromeShowDelay: TimeInterval = 0.05
    private var agentSeenBusyTitle = false
    private var agentTitleBusy = false
    private var attentionDismissed = false
    private var agentProceedPromptVisible = false
    private var proceedPromptFromOsc = false
    private var proceedPromptBody: String?
    private var proceedScanWork: DispatchWorkItem?
    private var didInstallProgramStatusOsc = false
    private static let proceedAttentionBody = "Waiting for you to proceed"

    var isRunning: Bool { running }
    var themeName: String { theme.name }
    var currentFontFamily: String { fontFamily }
    var attentionTitle: String {
        let name = hostTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        let windowName = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !windowName.isEmpty, windowName != "Locked" { return windowName }
        return "Terminal"
    }
    var attentionBody: String {
        if let proceedPromptBody, !proceedPromptBody.isEmpty {
            return proceedPromptBody
        }
        if agentProceedPromptVisible {
            return Self.proceedAttentionBody
        }
        return "Action required"
    }
    var isRestoring: Bool { restoring }
    var suppressesAttention: Bool { pointerInside || attentionDismissed }
    var reportsBellAsAttention: Bool {
        if terminal.getTerminal().isCurrentBufferAlternate {
            return true
        }
        if restoredAgentKind != nil {
            return true
        }
        if ShuttleGrokResume.isAgentInvocation(command) {
            return true
        }
        if ShuttleGrokResume.isAgentInvocation(afterCommand) {
            return true
        }
        return false
    }

    func markAttentionDismissed() {
        attentionDismissed = true
    }

    func acknowledgeAttention() {
        attentionDismissed = true
        ShuttleAttention.shared.clear(self)
    }

    func applyHalfDisplayWindowLock(_ locked: Bool) {
        var mask = window.styleMask
        if locked {
            mask.remove([.resizable, .miniaturizable])
            window.styleMask = mask
            window.collectionBehavior = [.managed, .fullScreenNone]
            let size = layoutFrame?.size
                ?? ShuttleTerminalController.shared.gridCellSize(on: window.screen)
            let lockedSize = NSSize(width: max(size.width, 1), height: max(size.height, 1))
            window.minSize = lockedSize
            window.maxSize = lockedSize
            if window.isVisible, !window.isMiniaturized {
                let current = window.frame.size
                if abs(current.width - lockedSize.width) > 0.5
                    || abs(current.height - lockedSize.height) > 0.5 {
                    var frame = window.frame
                    frame.size = lockedSize
                    window.setFrame(frame, display: true, animate: false)
                }
            }
        } else {
            mask.insert([.resizable, .miniaturizable])
            window.styleMask = mask
            window.collectionBehavior = [.managed, .fullScreenPrimary]
            window.minSize = NSSize(width: 360, height: 180)
            window.maxSize = NSSize(width: 20_000, height: 20_000)
        }
        applyTrafficLightVisibility()
        applyWindowChrome(force: true)
    }

    private func applyTrafficLightVisibility() {
        let hideExtras = ShuttleWindowChrome.usesHalfDisplay
        window.standardWindowButton(.miniaturizeButton)?.isHidden = hideExtras
        window.standardWindowButton(.zoomButton)?.isHidden = hideExtras
        window.standardWindowButton(.closeButton)?.isHidden = false
    }

    init(
        command: String,
        title: String,
        themeName: String,
        fontName: String?,
        after: String?,
        reconnect: Bool,
        reuseKey: String,
        restoreFrame: NSRect? = nil,
        restoreBuffer: String? = nil,
        restoredFontSize: CGFloat? = nil,
        grokSessionId: String? = nil,
        grokCwd: String? = nil,
        agentKind: String? = nil
    ) {
        self.command = command
        self.afterCommand = after?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.hostTitle = title
        self.reuseKey = reuseKey
        self.reconnect = reconnect
        self.fontSize = restoredFontSize ?? 12
        self.restoredGrokSessionId = grokSessionId
        self.restoredGrokCwd = grokCwd
        self.restoredAgentKind = agentKind.flatMap(ShuttleAgentKind.init(rawValue:))
        self.theme = ShuttleTerminalTheme.named(themeName, fontName: fontName, fontSize: self.fontSize)
        self.fontFamily = theme.fontFamily

        let contentRect = NSRect(x: 0, y: 0, width: 720, height: 440)
        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window = ShuttleTermWindow(
            contentRect: contentRect,
            styleMask: style,
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.minSize = NSSize(width: 360, height: 180)
        window.maxSize = NSSize(width: 20_000, height: 20_000)
        window.tabbingMode = .disallowed
        window.tabbingIdentifier = ""
        window.collectionBehavior = [.managed, .fullScreenPrimary]
        window.backgroundColor = theme.background
        window.isOpaque = true
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.animationBehavior = .none
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = false
        if restoreFrame == nil {
            window.setFrameAutosaveName("ShuttleTerm.\(reuseKey)")
        }

        var options = TerminalOptions.default
        options.scrollback = 10_000
        options.termName = "xterm-256color"
        options.cursorStyle = .blinkUnderline
        terminal = ShuttleTermView(
            frame: NSRect(origin: .zero, size: contentRect.size),
            font: theme.font,
            options: options
        )
        terminal.titlebarChromeCapturesMouse = true

        super.init()

        window.delegate = self
        terminal.processDelegate = self
        terminal.interceptCtrlC = { [weak self] in
            self?.handleCtrlC() ?? false
        }
        terminal.onHostOutput = { [weak self] slice in
            self?.noteHostOutput(slice)
        }
        terminal.onUserInput = { [weak self] slice in
            self?.noteUserInput(slice)
        }
        if restoredAgentKind == .grok
            || (restoreBuffer == nil && (
                ShuttleGrokResume.isGrokCommand(command)
                || ShuttleGrokResume.isGrokCommand(afterCommand)
            )) {
            markGrokLaunch(sent: false)
        }
        configureTerminal()
        buildChrome()
        lockTitle()
        applyWindowChrome(force: true)
        applyFocusAppearance()
        reportTerminalFocus()
        installMouseMonitor()
        if let restoreFrame {
            window.setFrame(Self.clampedFrame(restoreFrame), display: false)
        }
        if let restoreBuffer {
            restoring = true
            let trimmedCmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
            let isRemote = ShuttleTermReconnect.isRemote(trimmedCmd)
            let willResumeAgent = grokSessionId != nil
                || self.restoredAgentKind != nil
            restoredWithoutLiveAgent = !willResumeAgent
            let skipAgentRetype = restoredWithoutLiveAgent && (
                ShuttleGrokResume.isAgentInvocation(command)
                || ShuttleGrokResume.isAgentInvocation(self.afterCommand)
            )
            let willRetypeLocal = !trimmedCmd.isEmpty && !isRemote && !skipAgentRetype
            if !willRetypeLocal && !(willResumeAgent && !isRemote), !restoreBuffer.isEmpty {
                pendingRestoreText = restoreBuffer
                deferredStartShell = true
            }
            resumeAgentOnStart = willResumeAgent
        }
        if !deferredStartShell {
            startShell()
        }
    }

    func makeKeyAndOrderFront() {
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        let restoring = ShuttleTerminalController.shared.isRestoringSavedWindows
        let deferOrder = restoring && ShuttleWindowChrome.usesHalfDisplay
        if !deferOrder {
            if !restoring {
                ShuttleTerminalController.shared.revealInWorkspace(self)
            }
            window.makeKeyAndOrderFront(nil)
        }
        window.layoutIfNeeded()
        terminal.layoutSubtreeIfNeeded()
        alignTerminalPaddingToCells(layoutNow: true)
        reportTerminalFocus()
        restoreReady = true
        flushRestoredBufferIfNeeded()
        if deferOrder { return }
        if ShuttleAppLock.shared.isLocked {
            window.makeFirstResponder(lockOverlay)
        } else if !findVisible {
            window.makeFirstResponder(terminal)
        }
    }

    func tile(in frame: NSRect, reveal: Bool = true) {
        window.tabbingMode = .disallowed
        let previousMin = window.minSize
        let previousMax = window.maxSize
        let allowedMin = NSSize(
            width: min(previousMin.width, max(1, frame.width)),
            height: min(previousMin.height, max(1, frame.height))
        )
        let allowedMax = NSSize(
            width: max(previousMax.width, frame.width),
            height: max(previousMax.height, frame.height)
        )
        if allowedMin.width < previousMin.width || allowedMin.height < previousMin.height {
            window.minSize = allowedMin
        }
        if allowedMax.width > previousMax.width || allowedMax.height > previousMax.height {
            window.maxSize = allowedMax
        }
        window.setFrame(frame, display: true, animate: false)
        if ShuttleWindowChrome.usesHalfDisplay {
            let lockedSize = NSSize(width: max(frame.width, 1), height: max(frame.height, 1))
            window.minSize = lockedSize
            window.maxSize = lockedSize
        } else {
            if window.minSize != previousMin {
                window.minSize = previousMin
            }
            if window.maxSize != previousMax {
                window.maxSize = previousMax
            }
        }
        window.contentView?.layoutSubtreeIfNeeded()
        terminal.needsLayout = true
        terminal.layoutSubtreeIfNeeded()
        alignTerminalPaddingToCells(layoutNow: true)
        applyWindowChrome(force: true)
        applyFocusAppearance()
        if reveal {
            makeKeyAndOrderFront()
        }
    }

    func sendCommandToShell(_ text: String, reveal: Bool = true) {
        guard running else { return }
        let line = text.hasSuffix("\n") ? text : text + "\n"
        let bytes = Array(line.utf8)
        terminal.send(source: terminal, data: bytes[...])
        if reveal {
            makeKeyAndOrderFront()
        }
    }

    func biggerFont() {
        applyFont(size: fontSize + 1)
    }

    func smallerFont() {
        applyFont(size: fontSize - 1)
    }

    func applyThemeNamed(_ name: String) {
        theme = ShuttleTerminalTheme.named(name, fontName: fontFamily, fontSize: fontSize)
        fontFamily = theme.fontFamily
        configureTerminal()
        window.backgroundColor = theme.background
        window.isOpaque = true
        if let layer = window.contentView?.layer {
            layer.isOpaque = true
            layer.backgroundColor = theme.background.cgColor
        }
        if let layer = hoverView?.layer {
            layer.isOpaque = true
            layer.backgroundColor = theme.background.cgColor
        }
        terminal.font = theme.font
        terminal.caretColor = theme.foreground
        applyCaretStyle()
        applyFocusAppearance()
    }

    func applyFontNamed(_ name: String) {
        fontFamily = name
        applyFont(size: fontSize)
        theme = ShuttleTerminalTheme.named(theme.name, fontName: fontFamily, fontSize: fontSize)
    }

    func applyWindowChrome(force: Bool = false) {
        if appLocked {
            titlebarOverlay.alphaValue = 0
            return
        }
        let tabs = (window.tabbedWindows?.count ?? 1) > 1
        let always = !ShuttleTerminalController.shared.titlebarOnHover || tabs
        let show = (always || titlebarShown) && !commandHidesChrome()
        setTitlebarVisible(show)
    }

    func mouseEnteredWindow() {
        if appLocked { return }
        if workspaceParked || window.ignoresMouseEvents { return }
        guard containsPointer(NSEvent.mouseLocation) else { return }
        pointerInside = true
        if ShuttleTerminalController.shared.mayStealFocusOnHover {
            if !window.isKeyWindow {
                window.makeKey()
            }
            if !findVisible {
                window.makeFirstResponder(terminal)
            }
        }
    }

    func mouseMovedInWindow(at point: NSPoint) {
        if appLocked { return }
        if shouldKeepChromePinned() {
            NSCursor.arrow.set()
            return
        }
        if commandHidesChrome() {
            NSCursor.arrow.set()
            hideChromeForCommandPeek()
            return
        }
        let top = window.contentView?.bounds.maxY ?? window.frame.height
        let inChrome = point.y > top - 30
        if inChrome {
            NSCursor.arrow.set()
        }
        guard ShuttleTerminalController.shared.titlebarOnHover else {
            if inChrome != chromeHovered {
                applyTrafficLightsColored(inChrome)
            }
            return
        }
        let tabs = (window.tabbedWindows?.count ?? 1) > 1
        if tabs {
            if inChrome != chromeHovered {
                applyTrafficLightsColored(inChrome)
            }
            return
        }
        updateHoverChrome(inChrome: inChrome)
    }

    private func updateHoverChrome(inChrome: Bool) {
        if inChrome {
            if titlebarShown {
                cancelChromeShow()
                return
            }
            scheduleChromeShow()
            return
        }
        cancelChromeShow()
        if titlebarShown {
            titlebarShown = false
            setTitlebarVisible(false)
        }
    }

    private func scheduleChromeShow() {
        if chromeShowWork != nil { return }
        let work = DispatchWorkItem { [weak self] in
            self?.revealChromeIfPointerStillInStrip()
        }
        chromeShowWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.chromeShowDelay, execute: work)
    }

    private func cancelChromeShow() {
        chromeShowWork?.cancel()
        chromeShowWork = nil
    }

    private func revealChromeIfPointerStillInStrip() {
        chromeShowWork = nil
        guard ShuttleTerminalController.shared.titlebarOnHover else { return }
        guard !commandHidesChrome() else { return }
        guard pointerIsInChromeStrip() else { return }
        titlebarShown = true
        setTitlebarVisible(true)
    }

    private func pointerIsInChromeStrip() -> Bool {
        guard let content = window.contentView else { return false }
        let screenPoint = NSEvent.mouseLocation
        guard pointerIsOverWindow(screenPoint) else { return false }
        let windowPoint = window.convertPoint(fromScreen: screenPoint)
        let point = content.convert(windowPoint, from: nil)
        return point.y > content.bounds.maxY - 30
    }

    func mouseExitedWindow() {
        if shouldKeepChromePinned() { return }
        // Content-view mouseExited also fires when the pointer moves onto the
        // native traffic lights (they live in the theme frame, above content).
        if pointerIsOverWindow(NSEvent.mouseLocation) {
            handleMonitoredMouse()
            return
        }
        cancelChromeShow()
        pointerInside = false
        titlebarShown = false
        chromeHovered = false
        applyTrafficLightsColored(false)
        applyWindowChrome()
    }

    func focusFind() {
        findVisible = true
        findBar.isHidden = false
        findBarHeight.constant = 28
        window.makeFirstResponder(findField)
    }

    func hideFind() {
        findVisible = false
        findBar.isHidden = true
        findBarHeight.constant = 0
        findField.stringValue = ""
        findCountLabel.stringValue = ""
        window.makeFirstResponder(terminal)
    }

    func findNext() {
        performFind(direction: .forward)
    }

    func findPrevious() {
        performFind(direction: .backward)
    }

    func clearScrollback() {
        terminal.feed(text: "\u{1b}[2J\u{1b}[H")
    }

    var allowMouseReporting: Bool {
        terminal.allowMouseReporting
    }

    /// True when this window's process is a full-screen TUI that should receive
    /// vertical trackpad scrolling instead of the half-screen pager.
    var usesApplicationScroll: Bool {
        terminal.getTerminal().isCurrentBufferAlternate
            || grokPending || grokDidRun || grokLaunchSent
    }

    /// Grok/Claude/Codex-style agent in this window. Wheel should be SGR, not
    /// shell scrollback.
    var isAgentTUI: Bool {
        if grokPending || grokDidRun || grokLaunchSent { return true }
        guard terminal.getTerminal().isCurrentBufferAlternate else { return false }
        return ShuttleGrokResume.isAgentInvocation(command)
            || ShuttleGrokResume.isAgentInvocation(afterCommand)
    }

    var isFindFieldEditing: Bool {
        findVisible && (
            window.firstResponder === findField
                || window.firstResponder === findField.currentEditor()
        )
    }

    /// ⌘R on any layout: hardware ANSI R, or the key that types "r".
    static func isMouseReportingShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command) else { return false }
        if !flags.intersection([.shift, .option, .control]).isEmpty { return false }
        if event.keyCode == 15 { return true }
        return event.charactersIgnoringModifiers?.lowercased() == "r"
    }

    func containsPointer(_ screenPoint: NSPoint) -> Bool {
        acceptsPointer(at: screenPoint) && Self.isFrontmost(window, at: screenPoint)
    }

    /// Visible windows that should take hover, scroll, and ⌘R. Parked overflow
    /// columns keep a stale frame and must not steal those. Hit-test the
    /// intended layout frame: AppKit may clamp a hanging third column onto
    /// the two visible ones, and `window.frame` then covers the wrong column.
    func acceptsPointer(at screenPoint: NSPoint) -> Bool {
        guard !isClosing, !workspaceParked, !window.ignoresMouseEvents, window.isVisible else {
            return false
        }
        return pointerHitFrame().insetBy(dx: -2, dy: -2).contains(screenPoint)
    }

    /// Layout position in half mode (`layoutFrame` plus pan). During a chrome
    /// drag the live window frame is the source of truth.
    func pointerHitFrame() -> NSRect {
        if chromeDragActive { return window.frame }
        if ShuttleWindowChrome.usesHalfDisplay, let layout = layoutFrame {
            return layout.offsetBy(dx: ShuttleTerminalController.shared.currentWorkspacePan, dy: 0)
        }
        return window.frame
    }

    func toggleAllowMouseReporting() {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastMouseToggleAt >= 0.15 {
            lastMouseToggleAt = now
            terminal.allowMouseReporting.toggle()
        }
        if terminal.allowMouseReporting {
            terminal.getTerminal().restoreSgrMouseTrackingIfNeeded()
        }
        if !window.isKeyWindow {
            window.makeKey()
        }
        window.makeFirstResponder(terminal)
        showMouseReportingToast()
    }

    private func showMouseReportingToast() {
        let on = terminal.allowMouseReporting
        let toast: ModeToastView
        if let modeToast {
            toast = modeToast
        } else {
            let view = ModeToastView()
            view.translatesAutoresizingMaskIntoConstraints = false
            window.contentView?.addSubview(view)
            if let content = window.contentView {
                NSLayoutConstraint.activate([
                    view.centerXAnchor.constraint(equalTo: content.centerXAnchor),
                    view.centerYAnchor.constraint(equalTo: content.centerYAnchor)
                ])
            }
            modeToast = view
            toast = view
        }
        toast.setOn(on)
        toast.alphaValue = 1
        toast.isHidden = false
        toast.layer?.removeAllAnimations()
        modeToastWork?.cancel()
        let work = DispatchWorkItem { [weak self, weak toast] in
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                toast?.animator().alphaValue = 0
            } completionHandler: {
                guard toast?.alphaValue == 0 else { return }
                toast?.isHidden = true
            }
            self?.modeToastWork = nil
        }
        modeToastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
    }

    // MARK: - Window

    func windowWillClose(_ notification: Notification) {
        isClosing = true
        workspaceParked = false
        layoutFrame = nil
        running = false
        cancelReconnect = true
        awaitingReconnect = false
        rebootHoldActive = false
        reconnectWork?.cancel()
        afterPoll?.cancel()
        proceedScanWork?.cancel()
        backgroundOpaqueWork?.cancel()
        resignKeyOpaqueWork?.cancel()
        removeMouseMonitor()
        modeToastWork?.cancel()
        modeToast?.removeFromSuperview()
        ShuttleAttention.shared.clear(self)
        terminal.processDelegate = nil
        terminal.terminate()
        window.delegate = nil
        ShuttleTerminalController.shared.sessionDidClose(self)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        backgroundOpaqueWork?.cancel()
        resignKeyOpaqueWork?.cancel()
        ShuttleTerminalController.shared.sessionDidBecomeKey(self)
        acknowledgeAttention()
        applyFocusAppearance()
        applyCaretStyle()
        reportTerminalFocus()
        if isAgentTUI {
            terminal.getTerminal().restoreSgrMouseTrackingIfNeeded()
        }
        if ShuttleAppLock.shared.isLocked {
            window.makeFirstResponder(lockOverlay)
            return
        }
        if findVisible, let editor = findField.currentEditor(), window.firstResponder === editor {
            return
        }
        if !findVisible {
            window.makeFirstResponder(terminal)
        }
        applyCaretStyle()
    }

    func windowDidResignKey(_ notification: Notification) {
        if !shouldKeepChromePinned() {
            cancelChromeShow()
            titlebarShown = false
            applyWindowChrome()
        }
        applyCaretStyle()
        applyFocusAppearance()
        reportTerminalFocus()
        raiseAttentionIfWaitingInBackground()
        // Focus-out makes Grok redraw a few cells. Paint the full opaque
        // view now and once more after that redraw, or leftover shell
        // glyphs sit in empty TUI cells until the window is key again.
        refreshOpaqueCompositing()
        resignKeyOpaqueWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.refreshOpaqueCompositing()
        }
        resignKeyOpaqueWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    func windowDidMove(_ notification: Notification) {
        if workspaceParked { return }
        if !chromeDragActive, !ShuttleTerminalController.shared.isApplyingWorkspaceLayout {
            ShuttleWindowChrome.constrain(window, magnetic: false)
            ShuttleTerminalController.shared.syncLayoutFrame(self)
        }
        ShuttleTerminalController.shared.schedulePersist()
    }

    func windowDidResize(_ notification: Notification) {
        if restoreReady {
            flushRestoredBufferIfNeeded()
        }
        if !chromeDragActive {
            if !ShuttleWindowChrome.usesHalfDisplay {
                ShuttleTerminalController.shared.rememberWindowSize(window.frame.size)
            }
            applyFocusAppearance()
        }
        ShuttleTerminalController.shared.schedulePersist()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        if ShuttleWindowChrome.usesHalfDisplay { return }
        ShuttleWindowChrome.constrain(window, magnetic: false)
        alignTerminalPaddingToCells(layoutNow: true)
        snapWindowHeightToCells()
        alignTerminalPaddingToCells(layoutNow: true)
    }

    func windowShouldMiniaturize(_ sender: NSWindow) -> Bool {
        !ShuttleWindowChrome.usesHalfDisplay
    }

    func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool {
        !ShuttleWindowChrome.usesHalfDisplay
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        if ShuttleWindowChrome.usesHalfDisplay {
            if ShuttleTerminalController.shared.isApplyingWorkspaceLayout {
                return frameSize
            }
            return sender.frame.size
        }
        return frameSize
    }

    /// Fade and scale a column that is leaving the half so it recedes behind
    /// the remaining windows instead of clipping at the inner edge.
    func applyPanExit(fade: CGFloat, scale: CGFloat) {
        panClipActive = fade < 0.995 || scale < 0.995
        ShuttleWindowChrome.applyPanVisuals(window, fade: fade, scale: scale)
    }

    func clearPanExit() {
        panClipActive = false
        if abs(holderLeading.constant) > 0.1 {
            holderLeading.constant = 0
        }
        if abs(holderTrailing.constant) > 0.1 {
            holderTrailing.constant = 0
        }
        ShuttleWindowChrome.resetPanVisuals(window)
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        applyFocusAppearance()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        applyFocusAppearance()
    }

    // MARK: - LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        postedTitle = title
        lockTitle()
        considerTitleAttention(title)
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        self.directory = directory
        lockTitle()
        ShuttleTerminalController.shared.schedulePersist()
    }

    func bell(source: LocalProcessTerminalView) {
        ShuttleAttention.shared.noteBell(from: self)
    }

    func notify(source: LocalProcessTerminalView, title: String, body: String) {
        ShuttleAttention.shared.noteNotify(from: self, title: title, body: body)
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        let finish = { [weak self] in
            guard let self else { return }
            self.resetEmulatorAfterDisconnect()
            if self.launchingSuccessor {
                return
            }
            if self.droppedToLoginShell {
                self.running = false
                return
            }
            if self.rebootHoldActive {
                self.awaitingReconnect = true
                if self.reconnectWork == nil {
                    self.scheduleReconnect(after: 15)
                }
                return
            }
            if self.looksLikeRebootOutput() {
                self.beginRebootReconnect()
                return
            }
            // "broken pipe" often arrives in the same PTY burst as EOF. Wait
            // a beat so recentOutput / sawUnexpectedDrop can catch it before
            // we decide this was a clean logout.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self else { return }
                if self.droppedToLoginShell || self.cancelReconnect { return }
                if self.awaitingReconnect { return }
                if self.shouldReconnectAfterExit(exitCode) {
                    self.scheduleReconnect()
                    return
                }
                self.dropToLoginShell()
            }
        }
        if Thread.isMainThread {
            finish()
        } else {
            DispatchQueue.main.async(execute: finish)
        }
    }

    // MARK: - Find field

    @objc private func findNextAction(_ sender: Any?) {
        performFind(direction: .forward)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if control === findField && commandSelector == #selector(NSResponder.insertNewline(_:)) {
            let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
            performFind(direction: shift ? .backward : .forward)
            return true
        }
        if control === findField && commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            hideFind()
            return true
        }
        return false
    }

    func controlTextDidChange(_ obj: Notification) {
        guard obj.object as? NSTextField === findField else { return }
        performFind(direction: .forward)
    }

    // MARK: - Private

    private func configureTerminal() {
        terminal.disableFullRedrawOnAnyChanges = false
        terminal.nativeForegroundColor = theme.foreground
        terminal.nativeBackgroundColor = theme.background.withAlphaComponent(1)
        terminal.backgroundOpacity = 1
        terminal.caretColor = theme.foreground
        terminal.optionAsMetaKey = true
        terminal.allowMouseReporting = true
        terminal.linkHighlightMode = .always
        terminal.linkReporting = .implicit
        terminal.scrollerStyle = .overlay
        installProgramStatusOscIfNeeded()
        applyCaretStyle()
        window.isOpaque = true
        window.alphaValue = 1
        window.backgroundColor = theme.background.withAlphaComponent(1)
        if let layer = terminal.layer {
            layer.isOpaque = true
            layer.opacity = 1
            layer.backgroundColor = theme.background.withAlphaComponent(1).cgColor
        }
    }

    private func buildChrome() {
        let content = HoverContentView(frame: window.contentView?.bounds ?? .zero)
        content.session = self
        content.wantsLayer = true
        content.layer?.isOpaque = true
        content.layer?.masksToBounds = true
        content.layer?.backgroundColor = theme.background.cgColor
        content.autoresizingMask = [.width, .height]
        if #available(macOS 14.0, *) {
            content.clipsToBounds = true
        }
        hoverView = content

        makeFindBar()
        makeTitlebarOverlay()

        let terminalHolder = TerminalHolderView()
        terminalHolder.wantsLayer = true
        terminalHolder.layer?.isOpaque = true
        terminalHolder.layer?.backgroundColor = theme.background.cgColor
        terminalHolder.translatesAutoresizingMaskIntoConstraints = false
        terminalHolder.onLayout = { [weak self] in
            self?.alignTerminalPaddingToCells()
        }
        terminal.translatesAutoresizingMaskIntoConstraints = false
        terminalHolder.addSubview(terminal)

        findBar.translatesAutoresizingMaskIntoConstraints = false
        titlebarOverlay.translatesAutoresizingMaskIntoConstraints = false
        dimOverlay.translatesAutoresizingMaskIntoConstraints = false
        dimOverlay.wantsLayer = true
        dimOverlay.layer?.backgroundColor = NSColor.black.cgColor
        dimOverlay.alphaValue = 0
        focusBorder.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(findBar)
        content.addSubview(terminalHolder)
        content.addSubview(titlebarOverlay)
        content.addSubview(dimOverlay)
        content.addSubview(focusBorder)
        lockOverlay.translatesAutoresizingMaskIntoConstraints = false
        lockOverlay.isHidden = true
        content.addSubview(lockOverlay)

        findBarHeight = findBar.heightAnchor.constraint(equalToConstant: 0)
        findBar.isHidden = true
        holderLeading = terminalHolder.leadingAnchor.constraint(equalTo: content.leadingAnchor)
        holderTrailing = terminalHolder.trailingAnchor.constraint(equalTo: content.trailingAnchor)

        let pad = grokPending ? 0 : gutter
        edgePad = pad
        terminalPadTop = terminal.topAnchor.constraint(equalTo: terminalHolder.topAnchor, constant: pad)
        terminalPadLeading = terminal.leadingAnchor.constraint(equalTo: terminalHolder.leadingAnchor, constant: pad)
        terminalPadTrailing = terminal.trailingAnchor.constraint(equalTo: terminalHolder.trailingAnchor, constant: -pad)
        terminalPadBottom = terminal.bottomAnchor.constraint(equalTo: terminalHolder.bottomAnchor, constant: -pad)

        NSLayoutConstraint.activate([
            findBar.topAnchor.constraint(equalTo: content.topAnchor),
            findBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            findBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            findBarHeight,

            terminalHolder.topAnchor.constraint(equalTo: findBar.bottomAnchor),
            holderLeading,
            holderTrailing,
            terminalHolder.bottomAnchor.constraint(equalTo: content.bottomAnchor),

            terminalPadTop,
            terminalPadLeading,
            terminalPadTrailing,
            terminalPadBottom,

            titlebarOverlay.topAnchor.constraint(equalTo: content.topAnchor),
            titlebarOverlay.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            titlebarOverlay.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            titlebarOverlay.heightAnchor.constraint(equalToConstant: 30),

            dimOverlay.topAnchor.constraint(equalTo: content.topAnchor),
            dimOverlay.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            dimOverlay.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            dimOverlay.bottomAnchor.constraint(equalTo: content.bottomAnchor),

            focusBorder.topAnchor.constraint(equalTo: content.topAnchor),
            focusBorder.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            focusBorder.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            focusBorder.bottomAnchor.constraint(equalTo: content.bottomAnchor),

            lockOverlay.topAnchor.constraint(equalTo: content.topAnchor),
            lockOverlay.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            lockOverlay.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            lockOverlay.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])

        window.contentView = content
        window.makeFirstResponder(terminal)
        applyAppLock(ShuttleAppLock.shared.isLocked)
    }

    func applyAppLock(_ locked: Bool) {
        appLocked = locked
        lockOverlay.isHidden = !locked
        terminal.isHidden = locked
        if locked {
            titlebarOverlay.alphaValue = 0
            window.title = "Locked"
            window.subtitle = ""
            window.sharingType = .none
            window.makeFirstResponder(lockOverlay)
        } else {
            window.sharingType = .readWrite
            lockTitle()
            applyWindowChrome(force: true)
            if window.isKeyWindow, !findVisible {
                window.makeFirstResponder(terminal)
            }
            refreshOpaqueCompositing()
        }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard window.occlusionState.contains(.visible) else { return }
        refreshOpaqueCompositing()
    }

    /// Grok keeps updating while another app is focused. Those paints are
    /// clipped to the thinking-timer dirty rect, so empty cells keep leftover
    /// shell glyphs until ShuttleTerm is key again.
    private func scheduleBackgroundOpaqueRefresh() {
        backgroundOpaqueWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !NSApp.isActive else { return }
            self.refreshOpaqueCompositing()
        }
        backgroundOpaqueWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
    }

    /// After lock screen, sleep, or a GPU reset the window layer can come
    /// back empty. Empty Grok cells then show the terminal behind. Re-apply
    /// opaque flags and paint the full view.
    func refreshOpaqueCompositing() {
        guard !isClosing else { return }
        configureTerminal()
        let bg = theme.background.withAlphaComponent(1).cgColor
        if let content = hoverView ?? window.contentView {
            content.wantsLayer = true
            content.layer?.isOpaque = true
            content.layer?.opacity = 1
            content.layer?.backgroundColor = bg
        }
        if let holder = window.contentView?.subviews.first(where: { $0 is TerminalHolderView }) {
            holder.wantsLayer = true
            holder.layer?.isOpaque = true
            holder.layer?.backgroundColor = bg
            if !panClipActive {
                holder.layer?.opacity = 1
            }
        }
        if !panClipActive, !ShuttleTerminalController.shared.isApplyingWorkspaceLayout {
            window.alphaValue = 1
            window.isOpaque = true
        }
        if workspaceParked || terminal.isHidden { return }
        let sync = !ShuttleTerminalController.shared.isApplyingWorkspaceLayout
        terminal.refreshOpaqueBacking(synchronously: sync)
    }

    private func makeTitlebarOverlay() {
        titlebarOverlay.session = self
        titlebarOverlay.alphaValue = 0

        titleLabel.stringValue = hostTitle
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.alignment = .left
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.drawsBackground = false
        titleLabel.isBezeled = false
        titleLabel.isEditable = false
        titleLabel.isSelectable = false
        titleLabel.refusesFirstResponder = true
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.animations = ["alphaValue": NSNull()]
        titlebarOverlay.addSubview(titleLabel)
        disableNativeTitlebarAnimations()

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: titlebarOverlay.leadingAnchor, constant: 78),
            titleLabel.trailingAnchor.constraint(equalTo: titlebarOverlay.trailingAnchor, constant: -16),
            titleLabel.centerYAnchor.constraint(equalTo: titlebarOverlay.centerYAnchor)
        ])
    }

    private func makeFindBar() {
        findBar.wantsLayer = true
        findBar.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 3, left: 8, bottom: 3, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false

        findField.placeholderString = "Find"
        findField.font = NSFont.systemFont(ofSize: 12)
        findField.focusRingType = .none
        findField.sendsSearchStringImmediately = true
        findField.sendsWholeSearchString = false
        findField.delegate = self
        findField.target = self
        findField.action = #selector(findNextAction(_:))
        findField.translatesAutoresizingMaskIntoConstraints = false
        findField.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true

        findCountLabel.font = NSFont.systemFont(ofSize: 11)
        findCountLabel.textColor = .secondaryLabelColor

        stack.addArrangedSubview(findField)
        stack.addArrangedSubview(findCountLabel)
        findBar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: findBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: findBar.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: findBar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: findBar.trailingAnchor)
        ])
    }

    private func startShell() {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        if restoring {
            restoring = false
            if ShuttleTermReconnect.isRemote(trimmed) {
                commandSent = true
                startRemoteCommand()
                queueStartupCommands()
                scheduleTypedCommand()
                return
            }
            // Local restore uses the same login-shell + typed cmd/after path as a fresh window.
        }
        if !resumeAgentOnStart {
            if trimmed.isEmpty {
                dropToLoginShell()
                return
            }
            if restoredWithoutLiveAgent, ShuttleGrokResume.isAgentInvocation(trimmed) {
                dropToLoginShell()
                return
            }
        }
        commandSent = true
        if ShuttleTermReconnect.isRemote(trimmed) {
            startRemoteCommand()
        } else {
            startLoginShell()
        }
        queueStartupCommands()
        scheduleTypedCommand()
    }

    private func startRemoteCommand() {
        running = true
        awaitingReconnect = false
        rebootHoldActive = false
        launchingSuccessor = false
        typedInputLine = ""
        recentOutput = ""
        sawUnexpectedDrop = false
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let remote = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let script = remote.hasPrefix("exec ") ? remote : "exec \(remote)"
        terminal.startProcess(
            executable: "/bin/bash",
            args: ["--norc", "--noprofile", "-c", script],
            environment: processEnvironment(allowHistory: false),
            execName: "bash",
            currentDirectory: home
        )
    }

    private func queueStartupCommands() {
        let cmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let after = afterCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        if resumeAgentOnStart {
            resumeAgentOnStart = false
            let queue = ShuttleGrokResume.restoreQueue(
                command: command,
                after: afterCommand,
                remote: ShuttleTermReconnect.isRemote(cmd),
                sessionId: restoredGrokSessionId,
                cwd: restoredGrokCwd ?? ShuttleGrokResume.path(fromOSC: directory),
                kind: restoredAgentKind
            )
            if !queue.isEmpty {
                typedQueue = queue
                markGrokLaunchIfQueued()
                return
            }
        }
        if ShuttleTermReconnect.isRemote(cmd) {
            typedQueue = after.isEmpty ? [] : [after]
        } else {
            typedQueue = cmd.isEmpty ? [] : [cmd]
            if !after.isEmpty {
                typedQueue.append(after)
            }
        }
        if restoredWithoutLiveAgent {
            typedQueue.removeAll { ShuttleGrokResume.isAgentInvocation($0) }
        }
        markGrokLaunchIfQueued()
    }

    private func markGrokLaunchIfQueued() {
        if typedQueue.contains(where: { ShuttleGrokResume.isGrokCommand($0) }) {
            markGrokLaunch(sent: false)
            return
        }
        if grokPending, !grokLaunchSent,
           !ShuttleGrokResume.isGrokCommand(command),
           !ShuttleGrokResume.isGrokCommand(afterCommand) {
            clearGrokFullWindow()
            applyTerminalPadding(gutter)
        }
    }

    private func startLoginShell() {
        running = true
        launchingSuccessor = false
        typedInputLine = ""
        recentOutput = ""
        sawUnexpectedDrop = false
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let execName = "-" + (shell as NSString).lastPathComponent
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var args: [String] = []
        if (shell as NSString).lastPathComponent == "zsh" {
            args = ["-o", "HIST_IGNORE_SPACE"]
        }
        terminal.startProcess(
            executable: shell,
            args: args,
            environment: processEnvironment(allowHistory: true),
            execName: execName,
            currentDirectory: home
        )
    }

    @discardableResult
    private func handleCtrlC() -> Bool {
        guard awaitingReconnect, !droppedToLoginShell else {
            return false
        }
        cancelReconnect = true
        awaitingReconnect = false
        rebootHoldActive = false
        reconnectWork?.cancel()
        reconnectWork = nil
        afterPoll?.cancel()
        dropToLoginShell()
        terminal.terminate()
        return true
    }

    private func dropToLoginShell() {
        awaitingReconnect = false
        rebootHoldActive = false
        reconnectWork?.cancel()
        reconnectWork = nil
        afterPoll?.cancel()
        guard !droppedToLoginShell else { return }
        droppedToLoginShell = true
        clearGrokFullWindow()
        applyTerminalPadding(gutter)
        resetEmulatorAfterDisconnect()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.appendHostCommandToHistory(afterAgent: false)
            self.startLoginShell()
        }
    }

    private func shouldReconnectAfterExit(_ rawStatus: Int32?) -> Bool {
        guard reconnect, !cancelReconnect else { return false }
        if sawUnexpectedDrop || looksLikeUnexpectedDrop() { return true }
        if looksLikeCleanLogout() { return false }
        // waitpid failed or raced: do not treat that as a clean exit 0.
        if rawStatus == nil { return true }
        let code = decodeWaitStatus(rawStatus)
        // ssh uses 255 for its own errors (drop, reset, refused). SIGPIPE is
        // 141. A coding-agent SSH that dies without a logout line is a drop.
        if code == 255 { return true }
        if code == 141 { return true }
        if grokDidRun || grokLaunchSent || grokPending, code != 0 {
            return true
        }
        if code == 0 || (1...254).contains(code) { return false }
        if code == 129 { return false } // SIGHUP from a closed session
        return true
    }

    private func decodeWaitStatus(_ status: Int32?) -> Int32 {
        guard let status else { return 1 }
        let stopped: Int32 = 0o177
        if status & stopped == 0 {
            return (status >> 8) & 0xff
        }
        if status & stopped != stopped {
            return 128 + (status & stopped)
        }
        return status
    }

    private func looksLikeCleanLogout() -> Bool {
        let text = stripControlSequences(recentOutput)
        let patterns = [
            #"(?i)connection to \S+ closed\.?"#,
            #"(?i)shared connection to \S+ closed"#,
            #"(?i)(?m)^logout$"#
        ]
        return matchesAny(text, patterns)
    }

    private func looksLikeRebootOutput() -> Bool {
        let text = stripControlSequences(recentOutput)
        let patterns = [
            #"(?i)the system is going down"#,
            #"(?i)the system will reboot"#,
            #"(?i)restarting system"#,
            #"(?i)system is restarting"#,
            #"(?i)(?m)^rebooting\b"#,
            #"(?i)reached target reboot"#
        ]
        return matchesAny(text, patterns)
    }

    private func looksLikeUnexpectedDrop() -> Bool {
        let text = stripControlSequences(recentOutput)
        let patterns = [
            #"(?i)broken pipe"#,
            #"(?i)packet_write"#,
            #"(?i)client_loop"#,
            #"(?i)connection reset"#,
            #"(?i)connection timed out"#,
            #"(?i)connection lost"#,
            #"(?i)closed unexpectedly"#,
            #"(?i)network is unreachable"#,
            #"(?i)no route to host"#,
            #"(?i)connection refused"#
        ]
        return matchesAny(text, patterns)
    }

    private func matchesAny(_ text: String, _ patterns: [String]) -> Bool {
        for pattern in patterns {
            if text.range(of: pattern, options: .regularExpression) != nil {
                return true
            }
        }
        return false
    }

    private func scheduleReconnect(after delay: TimeInterval = 5) {
        let announce = !awaitingReconnect
        awaitingReconnect = true
        afterSent = false
        afterPoll?.cancel()
        reconnectWork?.cancel()
        if announce {
            let seconds = max(1, Int(delay.rounded()))
            terminal.feed(text: "\r\nDisconnected. Reconnecting in \(seconds)s… (press Ctrl-C to cancel)\r\n")
        }
        let work = DispatchWorkItem { [weak self] in
            self?.launchSuccessorProcess()
        }
        reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func launchSuccessorProcess() {
        guard !cancelReconnect, !droppedToLoginShell else { return }
        rebootHoldActive = false
        reconnectWork = nil
        launchingSuccessor = true
        if terminal.process.running {
            terminal.terminate()
            DispatchQueue.main.async { [weak self] in
                self?.startSuccessorProcess()
            }
        } else {
            startSuccessorProcess()
        }
    }

    private func startSuccessorProcess() {
        launchingSuccessor = false
        guard !cancelReconnect, !droppedToLoginShell else { return }
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        if ShuttleTermReconnect.isRemote(trimmed) {
            startRemoteCommand()
        } else {
            startLoginShell()
        }
        queueStartupCommands()
        scheduleTypedCommand()
    }

    private func beginRebootReconnect() {
        guard !droppedToLoginShell, !cancelReconnect else { return }
        guard ShuttleTermReconnect.isRemote(command) else { return }
        guard !rebootHoldActive else { return }
        rebootHoldActive = true
        awaitingReconnect = true
        terminal.feed(text: "\r\nWill try to reconnect...(press Ctrl-C to cancel)\r\n")
        scheduleReconnect(after: 15)
    }

    private func noteUserInput(_ slice: ArraySlice<UInt8>) {
        if rewritingInput { return }
        if terminal.getTerminal().isCurrentBufferAlternate { return }
        for byte in slice {
            switch byte {
            case 0x0d, 0x0a:
                let typed = typedInputLine
                typedInputLine = ""
                if ShuttleGrokResume.isGrokCommand(typed) {
                    markGrokLaunch(sent: true)
                    rewriteTypedGrokIfNeeded(typed)
                }
                if ShuttleTermReconnect.isRemote(command), !droppedToLoginShell, !rebootHoldActive,
                   ShuttleTermReconnect.isRebootCommand(typed) || ShuttleTermReconnect.isRebootCommand(currentBufferCommandLine()) {
                    beginRebootReconnect()
                }
            case 0x08, 0x7f:
                if !typedInputLine.isEmpty {
                    typedInputLine.removeLast()
                }
            case 0x03, 0x15:
                typedInputLine = ""
            case 0x17:
                while let last = typedInputLine.last, last.isWhitespace {
                    typedInputLine.removeLast()
                }
                while let last = typedInputLine.last, !last.isWhitespace {
                    typedInputLine.removeLast()
                }
            case 0x1b:
                typedInputLine = ""
            default:
                if byte >= 32, byte < 127 {
                    typedInputLine.append(Character(UnicodeScalar(byte)))
                }
            }
        }
    }

    private func currentBufferCommandLine() -> String {
        let term = terminal.getTerminal()
        let row = term.buffer.yBase + term.buffer.y
        var chars: [Character] = []
        chars.reserveCapacity(term.cols)
        for col in 0..<term.cols {
            chars.append(term.getCharacter(col: col, row: row) ?? " ")
        }
        return String(chars)
    }

    private func processEnvironment(allowHistory: Bool) -> [String] {
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["TERM_PROGRAM"] = "ShuttleTerm"
        environment["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path
        // Vite, CRA, and similar tools auto-open the browser. That Apple Event is
        // attributed to ShuttleTerm and shows a “control Google Chrome” prompt.
        if environment["BROWSER"] == nil {
            environment["BROWSER"] = "none"
        }
        if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
            environment["TERM_PROGRAM_VERSION"] = version
        }
        if !allowHistory {
            environment["HISTFILE"] = "/dev/null"
            environment["HISTSIZE"] = "0"
            environment["HISTFILESIZE"] = "0"
        } else if let control = environment["HISTCONTROL"] {
            if !control.contains("ignorespace"), !control.contains("ignoreboth") {
                environment["HISTCONTROL"] = control.isEmpty ? "ignorespace" : control + ":ignorespace"
            }
        } else {
            environment["HISTCONTROL"] = "ignorespace"
        }
        return environment.map { "\($0.key)=\($0.value)" }
    }

    private func scheduleTypedCommand() {
        guard !typedQueue.isEmpty else { return }
        afterSent = false
        afterWatchStart = Date()
        lastHostOutput = nil
        recentOutput = ""
        afterPoll?.cancel()
        pollAfterCommand()
    }

    private func pollAfterCommand() {
        let work = DispatchWorkItem { [weak self] in
            self?.considerSendingAfterCommand()
        }
        afterPoll = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func considerSendingAfterCommand() {
        guard running, !afterSent, !droppedToLoginShell, !awaitingReconnect else { return }
        if terminal.getTerminal().isCurrentBufferAlternate {
            afterSent = true
            typedQueue.removeAll()
            return
        }
        let elapsed = Date().timeIntervalSince(afterWatchStart ?? Date())
        let idle = lastHostOutput.map { Date().timeIntervalSince($0) } ?? 0
        let ready = outputLooksLikePrompt() && idle >= 0.35 && elapsed >= 0.6
        if ready || elapsed >= 8 {
            afterSent = true
            sendNextTypedCommand()
            return
        }
        pollAfterCommand()
    }

    private func sendNextTypedCommand() {
        guard running, !droppedToLoginShell, !typedQueue.isEmpty else { return }
        if terminal.getTerminal().isCurrentBufferAlternate {
            typedQueue.removeAll()
            return
        }
        var next = typedQueue.removeFirst()
        if ShuttleGrokResume.isGrokCommand(next) {
            next = ShuttleGrokResume.bindGrokToExactCwd(next, cwd: grokWorkingDirectory(for: next))
            markGrokLaunch(sent: true)
        }
        rewritingInput = true
        terminal.send(txt: next)
        terminal.send([0x0d])
        rewritingInput = false
        if ShuttleGrokResume.isAgentInvocation(next) {
            scheduleGrokCompositingRefresh()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                ShuttleTerminalController.shared.schedulePersist()
            }
        }
        if !typedQueue.isEmpty {
            scheduleTypedCommand()
        }
    }

    /// Grok and other TUIs enable mouse tracking and the alternate screen.
    /// After a drop they rarely send the matching DECRST, so mouse moves keep
    /// injecting CSI reports that show up as garbage. Apply the resets locally.
    private func resetEmulatorAfterDisconnect() {
        let term = terminal.getTerminal()
        let mouseOn = term.mouseMode != .off
        let alt = term.isCurrentBufferAlternate
        guard mouseOn || alt else { return }
        var seq = ""
        if mouseOn {
            seq += "\u{1b}[?1003l\u{1b}[?1002l\u{1b}[?1000l\u{1b}[?1006l\u{1b}[?1015l\u{1b}[?1016l\u{1b}[?1004l\u{1b}[?2004l"
        }
        if alt {
            seq += "\u{1b}[?1049l"
        }
        terminal.feed(text: seq)
    }

    /// Append the Settings host command to the history file so Up-arrow can
    /// recall it. Does not type into the terminal.
    private func appendHostCommandToHistory(afterAgent: Bool) {
        let cmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let after = afterCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        let recall = afterAgent && ShuttleTermReconnect.isRemote(cmd) ? after : cmd
        guard !recall.isEmpty, !recall.contains("\n") else { return }
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let shell = ((env["SHELL"] ?? "/bin/zsh") as NSString).lastPathComponent
        let path = env["HISTFILE"] ?? (shell == "bash"
            ? (home as NSString).appendingPathComponent(".bash_history")
            : (home as NSString).appendingPathComponent(".zsh_history"))
        let line = shell == "bash"
            ? recall + "\n"
            : ": \(Int(Date().timeIntervalSince1970)):0;\(recall)\n"
        guard let data = line.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: path) {
            if let handle = FileHandle(forWritingAtPath: path) {
                handle.seekToEndOfFile()
                handle.write(data)
                handle.closeFile()
            }
        } else {
            FileManager.default.createFile(atPath: path, contents: data)
        }
    }

    private func noteHostOutput(_ slice: ArraySlice<UInt8>) {
        lastHostOutput = Date()
        if let chunk = String(bytes: slice, encoding: .utf8) {
            recentOutput.append(chunk)
            if recentOutput.count > 12000 {
                recentOutput.removeFirst(recentOutput.count - 12000)
            }
        }
        if looksLikeRebootOutput() {
            beginRebootReconnect()
        }
        if looksLikeUnexpectedDrop() {
            sawUnexpectedDrop = true
            resetEmulatorAfterDisconnect()
            if reconnect, !cancelReconnect, !droppedToLoginShell, !awaitingReconnect,
               ShuttleTermReconnect.isRemote(command) {
                scheduleReconnect()
            }
        }
        scheduleProceedPromptScan()
        let alt = terminal.getTerminal().isCurrentBufferAlternate
        if !NSApp.isActive, alt || grokPending || grokDidRun || grokLaunchSent {
            scheduleBackgroundOpaqueRefresh()
        }
        if alt != lastAltScreen {
            let leavingAlt = lastAltScreen && !alt
            let hadAgent = grokDidRun || grokLaunchSent || grokPending
            refreshTerminalPadding()
            if alt {
                terminal.refreshOpaqueBacking(synchronously: true)
            }
            if leavingAlt, hadAgent {
                noteProceedPrompt(visible: false, fromOsc: true)
                appendHostCommandToHistory(afterAgent: true)
                resetEmulatorAfterDisconnect()
            }
            return
        }
        if grokPending || grokDidRun || grokLaunchSent || edgePad == 0 {
            schedulePaddingRefresh()
        }
    }

    private func markGrokLaunch(sent: Bool) {
        grokPending = true
        grokPendingAt = grokPendingAt ?? Date()
        if sent {
            grokLaunchSent = true
        }
        applyTerminalPadding(0)
    }

    /// Local grok is typed into a login shell in this PTY, so the prompt and
    /// command stay in the primary buffer. Empty TUI cells then show those
    /// glyphs. Remote grok has no local shell in the PTY. Wipe the layer on
    /// a short delay so 1049 and the first TUI frame both get a full paint;
    /// if grok is still on the primary buffer, erase that screen once.
    private func scheduleGrokCompositingRefresh() {
        for delay in [0.08, 0.25, 0.6] as [TimeInterval] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.refreshGrokCompositing(wipePrimaryIfNeeded: delay >= 0.25)
            }
        }
    }

    private func refreshGrokCompositing(wipePrimaryIfNeeded: Bool) {
        guard grokLaunchSent || grokPending || grokDidRun else { return }
        let alt = terminal.getTerminal().isCurrentBufferAlternate
        if wipePrimaryIfNeeded, !alt, !didWipeShellForGrok {
            didWipeShellForGrok = true
            terminal.feed(text: "\u{1b}[H\u{1b}[2J")
        }
        terminal.refreshOpaqueBacking(synchronously: true)
    }

    private func clearGrokFullWindow() {
        grokPending = false
        grokLaunchSent = false
        grokDidRun = false
        grokPendingAt = nil
        didWipeShellForGrok = false
        paddingCheckWork?.cancel()
        paddingCheckWork = nil
        restoredGrokSessionId = nil
        restoredGrokCwd = nil
        restoredAgentKind = nil
        noteProceedPrompt(visible: false, fromOsc: true)
    }

    private func schedulePaddingRefresh() {
        paddingCheckWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.refreshTerminalPadding()
        }
        paddingCheckWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    private func refreshTerminalPadding() {
        let alt = terminal.getTerminal().isCurrentBufferAlternate
        lastAltScreen = alt
        let running = ShuttleGrokResume.grokProcessRunning(shellPid: terminal.process.shellPid)
        if running {
            let firstLocalGrok = !grokDidRun
            grokDidRun = true
            grokLaunchSent = true
            if firstLocalGrok {
                refreshGrokCompositing(wipePrimaryIfNeeded: true)
            }
        }
        if alt, grokPending || grokLaunchSent || grokDidRun {
            grokDidRun = true
        }
        if grokDidRun, !running, !terminal.getTerminal().isCurrentBufferAlternate {
            clearGrokFullWindow()
            applyTerminalPadding(gutter)
            ShuttleTerminalController.shared.schedulePersist()
            return
        }
        if grokLaunchSent, !grokDidRun, !running, !alt,
           let start = grokPendingAt, Date().timeIntervalSince(start) > 8 {
            clearGrokFullWindow()
            applyTerminalPadding(gutter)
            ShuttleTerminalController.shared.schedulePersist()
            return
        }
        let wantFull = grokPending || running || grokDidRun
        applyTerminalPadding(wantFull ? 0 : gutter)
        if grokDidRun || grokPending || grokLaunchSent {
            schedulePaddingRefresh()
        }
    }

    private func applyTerminalPadding(_ pad: CGFloat) {
        edgePad = pad
        alignTerminalPaddingToCells(layoutNow: true)
    }

    private func alignTerminalPaddingToCells(layoutNow: Bool = false) {
        guard !isSnappingPad, !panClipActive else { return }
        guard terminalPadTop != nil else { return }
        var top = edgePad
        var bottom = edgePad
        let side = edgePad
        if edgePad > 0, let holder = terminal.superview, let cellH = terminal.cellDimension?.height, cellH > 1 {
            let holderH = holder.bounds.height
            if holderH > 1 {
                let pads = verticalCellPadding(holderHeight: holderH, cellHeight: cellH)
                top = pads.top
                bottom = pads.bottom
            }
        }
        let padsChanged = terminalPadTop.constant != top
            || terminalPadLeading.constant != side
            || terminalPadTrailing.constant != -side
            || terminalPadBottom.constant != -bottom
        if padsChanged {
            terminalPadTop.constant = top
            terminalPadLeading.constant = side
            terminalPadTrailing.constant = -side
            terminalPadBottom.constant = -bottom
            if layoutNow {
                window.contentView?.layoutSubtreeIfNeeded()
                terminal.needsLayout = true
                terminal.layoutSubtreeIfNeeded()
            }
            if terminal.getTerminal().isCurrentBufferAlternate
                || grokPending || grokDidRun || grokLaunchSent {
                terminal.refreshOpaqueBacking(synchronously: true)
            } else {
                terminal.setNeedsDisplay(terminal.bounds)
            }
        }
    }

    /// Fit as many rows as possible. Keep a 12pt gap when that does not cost a
    /// line; shrink toward 4pt when 12pt would leave a blank row of space.
    private func verticalCellPadding(holderHeight: CGFloat, cellHeight: CGFloat) -> (top: CGFloat, bottom: CGFloat) {
        let minPad = min(4, edgePad)
        let rows = max(0, floor((holderHeight - 2 * minPad) / cellHeight))
        let remainder = max(0, holderHeight - rows * cellHeight)
        let top = floor(remainder / 2)
        return (top, remainder - top)
    }

    private func snapWindowHeightToCells() {
        guard !isSnappingPad else { return }
        guard edgePad > 0 else { return }
        guard !window.inLiveResize else { return }
        guard !window.styleMask.contains(.fullScreen) else { return }
        guard window.isVisible, !window.isMiniaturized else { return }
        guard let holder = terminal.superview, terminal.cellDimension != nil else { return }
        let cellH = terminal.cellDimension.height
        let holderH = holder.bounds.height
        guard cellH > 1, holderH > 1 else { return }
        let pads = verticalCellPadding(holderHeight: holderH, cellHeight: cellH)
        let extra = (pads.top + pads.bottom) - 2 * edgePad
        guard extra >= 1 else { return }
        guard !ShuttleWindowChrome.usesHalfDisplay else { return }
        let newHeight = window.frame.size.height - extra
        guard newHeight >= window.minSize.height else { return }
        isSnappingPad = true
        defer { isSnappingPad = false }
        var frame = window.frame
        frame.size.height = newHeight
        frame.origin.y += extra
        window.setFrame(frame, display: true, animate: false)
    }

    private func grokWorkingDirectory(for command: String) -> String? {
        ShuttleGrokResume.path(fromOSC: directory)
            ?? ShuttleGrokResume.cwdFromCommand(command)
            ?? ShuttleGrokResume.cwdFromCommand(self.command)
            ?? ShuttleGrokResume.cwdFromCommand(afterCommand)
    }

    private func rewriteTypedGrokIfNeeded(_ typed: String) {
        let bound = ShuttleGrokResume.bindGrokToExactCwd(typed, cwd: grokWorkingDirectory(for: typed))
        guard bound != typed else { return }
        rewritingInput = true
        terminal.send([0x15])
        terminal.send(txt: bound)
        rewritingInput = false
    }

    private func outputLooksLikePrompt() -> Bool {
        let stripped = stripControlSequences(recentOutput)
        guard let lastLine = stripped.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" }).last else {
            return false
        }
        let line = lastLine.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return false }
        return line.range(of: #"[#$%❯➜][#]?$"#, options: .regularExpression) != nil
    }

    private func stripControlSequences(_ text: String) -> String {
        var out = ""
        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            if ch == "\u{1b}" {
                let next = text.index(after: i)
                guard next < text.endIndex else { break }
                switch text[next] {
                case "[":
                    i = text.index(after: next)
                    while i < text.endIndex {
                        let c = text[i]
                        i = text.index(after: i)
                        if ("A"..."Z").contains(c) || ("a"..."z").contains(c) { break }
                    }
                case "]":
                    i = text.index(after: next)
                    while i < text.endIndex {
                        let c = text[i]
                        i = text.index(after: i)
                        if c == "\u{7}" { break }
                        if c == "\\", i > text.startIndex, text[text.index(before: i)] == "\u{1b}" { break }
                    }
                default:
                    i = text.index(after: next)
                }
                continue
            }
            if ch == "\r" {
                i = text.index(after: i)
                continue
            }
            out.append(ch)
            i = text.index(after: i)
        }
        return out
    }

    private func lockTitle() {
        if appLocked {
            window.title = "Locked"
            window.subtitle = ""
            return
        }
        window.title = hostTitle
        titleLabel.stringValue = hostTitle
        var parts: [String] = []
        if !postedTitle.isEmpty && postedTitle != hostTitle {
            parts.append(postedTitle)
        }
        if let pretty = prettyDirectory() {
            parts.append(pretty)
        }
        window.subtitle = parts.joined(separator: " — ")
    }

    private func reportTerminalFocus() {
        terminal.getTerminal().setTerminalFocus(window.isKeyWindow && NSApp.isActive)
    }

    private func considerTitleAttention(_ title: String) {
        guard reportsBellAsAttention, !isRestoring else { return }
        let busy = Self.titleLooksBusy(title)
        let action = Self.titleNeedsAttention(title)
        if busy {
            agentSeenBusyTitle = true
        }
        let becameIdle = agentTitleBusy && !busy
        agentTitleBusy = busy
        if !busy && !action {
            attentionDismissed = false
        }
        if action || becameIdle {
            ShuttleAttention.shared.noteNotify(from: self)
        }
    }

    private func raiseAttentionIfWaitingInBackground() {
        guard reportsBellAsAttention, !isRestoring, !suppressesAttention else { return }
        if agentProceedPromptVisible
            || Self.titleNeedsAttention(postedTitle)
            || (agentSeenBusyTitle && !agentTitleBusy) {
            ShuttleAttention.shared.noteBackgroundWait(from: self)
        }
    }

    private static func titleNeedsAttention(_ title: String) -> Bool {
        title.range(of: "Action Required", options: .caseInsensitive) != nil
    }

    private func installProgramStatusOscIfNeeded() {
        guard !didInstallProgramStatusOsc else { return }
        didInstallProgramStatusOsc = true
        terminal.getTerminal().registerOscHandler(code: 7501) { [weak self] data in
            let copy = Array(data)
            let apply = {
                self?.handleProgramStatusOsc(copy[...])
            }
            if Thread.isMainThread {
                apply()
            } else {
                DispatchQueue.main.async {
                    apply()
                }
            }
        }
    }

    /// OSC 7501 program status (Grok reports `blocked` for a permission
    /// prompt, question card, or sign-in). Reply to the probe so Grok sends
    /// reports; raise one macOS notification while the window is unfocused.
    private func handleProgramStatusOsc(_ data: ArraySlice<UInt8>) {
        guard let text = String(bytes: data, encoding: .utf8) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "?" || trimmed.hasPrefix("?") {
            let reply = "\u{1b}]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth\u{1b}\\"
            terminal.getTerminal().sendResponse(text: reply)
            return
        }
        var pairs: [String: String] = [:]
        for pair in trimmed.split(separator: ":") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            let key = kv[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = kv[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty {
                pairs[key] = value
            }
        }
        guard let state = pairs["state"]?.lowercased() else { return }
        switch state {
        case "blocked":
            let kind = pairs["kind"]?.lowercased()
            let waiting = kind == nil
                || kind == "permission"
                || kind == "question"
                || kind == "auth"
            if waiting {
                noteProceedPrompt(
                    visible: true,
                    fromOsc: true,
                    body: Self.decodeProgramStatusMessage(pairs["msg"])
                )
            }
        case "working", "idle", "done", "error", "clear":
            noteProceedPrompt(visible: false, fromOsc: true)
        default:
            break
        }
    }

    private static func decodeProgramStatusMessage(_ encoded: String?) -> String? {
        guard var encoded, !encoded.isEmpty else { return nil }
        let pad = (4 - encoded.count % 4) % 4
        if pad > 0 {
            encoded.append(String(repeating: "=", count: pad))
        }
        guard let data = Data(base64Encoded: encoded),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        if text.unicodeScalars.contains(where: {
            $0.value < 0x20 || (0x7F...0x9F).contains($0.value)
        }) {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func scheduleProceedPromptScan() {
        guard reportsBellAsAttention, !isRestoring else { return }
        proceedScanWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.considerScreenProceedPrompt()
        }
        proceedScanWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func considerScreenProceedPrompt() {
        guard reportsBellAsAttention, !isRestoring else { return }
        let looks = Self.screenLooksLikeProceedPrompt(visibleScreenText())
        if looks {
            noteProceedPrompt(visible: true, fromOsc: false)
        } else if agentProceedPromptVisible, !proceedPromptFromOsc {
            noteProceedPrompt(visible: false, fromOsc: false)
        }
    }

    private func visibleScreenText() -> String {
        let term = terminal.getTerminal()
        let start = max(0, term.buffer.yDisp)
        var text = ""
        text.reserveCapacity(term.rows * (term.cols + 1))
        for offset in 0..<term.rows {
            let row = start + offset
            for col in 0..<term.cols {
                text.append(term.getCharacter(col: col, row: row) ?? " ")
            }
            text.append("\n")
        }
        return text
    }

    private static func screenLooksLikeProceedPrompt(_ text: String) -> Bool {
        let hay = text.lowercased()
        if hay.contains("allow once") { return true }
        if hay.contains("reject once") { return true }
        if hay.contains("always allow on all sessions") { return true }
        if hay.contains("always allow this command") { return true }
        if hay.contains("do you trust the contents of this directory") { return true }
        if hay.contains("waiting for approval") { return true }
        if hay.contains("yes, proceed"), hay.contains("directory") { return true }
        return false
    }

    private func noteProceedPrompt(visible: Bool, fromOsc: Bool, body: String? = nil) {
        if visible {
            if fromOsc {
                proceedPromptFromOsc = true
            }
            if let body, !body.isEmpty {
                proceedPromptBody = body
            }
            let isNew = !agentProceedPromptVisible
            agentProceedPromptVisible = true
            if isNew {
                attentionDismissed = false
            }
            ShuttleAttention.shared.noteNotify(from: self)
            return
        }
        if fromOsc {
            proceedPromptFromOsc = false
        } else if proceedPromptFromOsc {
            return
        }
        guard agentProceedPromptVisible else { return }
        agentProceedPromptVisible = false
        proceedPromptBody = nil
        attentionDismissed = false
        ShuttleAttention.shared.clear(self)
    }

    private static func titleLooksBusy(_ title: String) -> Bool {
        if titleNeedsAttention(title) {
            return true
        }
        if title.unicodeScalars.contains(where: { (0x2800...0x28FF).contains($0.value) }) {
            return true
        }
        let markers = ["Thinking", "Responding", "Waiting", "Running", "Compacting", "Retrying"]
        return markers.contains { title.contains($0) }
    }

    private func prettyDirectory() -> String? {
        guard let directory, let url = URL(string: directory) else { return nil }
        return url.path.replacingOccurrences(
            of: FileManager.default.homeDirectoryForCurrentUser.path,
            with: "~"
        )
    }

    private func applyFont(size: CGFloat) {
        fontSize = min(max(size, 9), 72)
        let resolved = ShuttleTerminalTheme.resolveFont(named: fontFamily, size: fontSize)
        terminal.font = resolved.font
        fontFamily = resolved.family
        alignTerminalPaddingToCells(layoutNow: true)
    }

    private func installMouseMonitor() {
        removeMouseMonitor()
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [
            .mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp, .flagsChanged
        ]) { [weak self] event in
            guard let self else { return event }
            if event.type == .flagsChanged {
                self.handleCommandFlags(event.modifierFlags)
                return event
            }
            if event.type == .leftMouseDown, event.window == self.window {
                self.dismissAttentionFromUserClick()
            }
            self.handleMonitoredMouse()
            if event.window == self.window {
                return self.interceptChromeMouse(event)
            }
            return event
        }
    }

    private func removeMouseMonitor() {
        cancelChromeShow()
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        }
    }

    private func handleMonitoredMouse() {
        let screenPoint = NSEvent.mouseLocation
        if shouldKeepChromePinned() {
            pointerInside = true
            NSCursor.arrow.set()
            return
        }
        guard pointerIsOverWindow(screenPoint) else {
            if pointerInside || titlebarShown {
                mouseExitedWindow()
            }
            return
        }
        // A pan disables hover-focus, so `pointerInside` can stick true without
        // `makeKey`. Retry on every move, not only the enter edge.
        let wasInside = pointerInside
        pointerInside = true
        if !wasInside || !window.isKeyWindow {
            mouseEnteredWindow()
        }
        let windowPoint = window.convertPoint(fromScreen: screenPoint)
        if let content = window.contentView {
            mouseMovedInWindow(at: content.convert(windowPoint, from: nil))
        }
    }

    private func handleCommandFlags(_ flags: NSEvent.ModifierFlags) {
        if shouldKeepChromePinned() { return }
        guard window.isKeyWindow || pointerInside else { return }
        if flags.contains(.command) {
            hideChromeForCommandPeek()
        } else if commandPeeking {
            commandPeeking = false
            handleMonitoredMouse()
            applyWindowChrome()
        }
    }

    private func hideChromeForCommandPeek() {
        terminal.titlebarChromeCapturesMouse = false
        guard !commandPeeking else { return }
        commandPeeking = true
        chromeHovered = false
        cancelChromeShow()
        setTitlebarVisible(false)
    }

    private func commandHidesChrome(_ flags: NSEvent.ModifierFlags = NSEvent.modifierFlags) -> Bool {
        !shouldKeepChromePinned() && flags.contains(.command)
    }

    private func shouldKeepChromePinned() -> Bool {
        if commandPeeking { return false }
        return chromeDragActive || (NSEvent.pressedMouseButtons & 1 != 0 && titlebarShown)
    }

    func overlayShouldReceiveMouse() -> Bool {
        if chromeDragActive { return true }
        if NSEvent.modifierFlags.contains(.command) { return false }
        if !ShuttleTerminalController.shared.titlebarOnHover { return true }
        return titlebarShown
    }

    private func pointerIsOverWindow(_ screenPoint: NSPoint) -> Bool {
        Self.isFrontmost(window, at: screenPoint)
    }

    /// True when this window is the frontmost ShuttleTerm window at `screenPoint`.
    /// Sibling terminals are ranked by layout, not `windowNumber(at:)`: a
    /// hanging third column can still sit in the window list over columns 1–2
    /// and would otherwise block hover until you page to columns 2–3.
    /// Settings, About, Help, and other non-session windows still win.
    private static func isFrontmost(_ window: NSWindow, at screenPoint: NSPoint) -> Bool {
        guard let session = ShuttleTerminalController.shared.session(for: window),
              session.acceptsPointer(at: screenPoint) else { return false }
        let hitNumber = NSWindow.windowNumber(
            at: screenPoint,
            belowWindowWithWindowNumber: 0
        )
        if hitNumber != 0,
           hitNumber != window.windowNumber,
           let hitWindow = NSApp.window(withWindowNumber: hitNumber),
           ShuttleTerminalController.shared.windowBlocksHoverFocus(hitWindow) {
            return false
        }
        return ShuttleTerminalController.shared.isFrontmostSessionWindow(window, at: screenPoint)
    }

    private func dismissAttentionFromUserClick() {
        attentionDismissed = true
        ShuttleAttention.shared.clear(self)
    }

    private func interceptChromeMouse(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .leftMouseDown:
            if chromeDragActive { return event }
            if event.modifierFlags.contains(.command) { return event }
            guard isEventInChrome(event) else { return event }
            if isEventOverTrafficLight(event) {
                return event
            }
            terminal.selection.active = false
            terminal.setNeedsDisplay(terminal.bounds)
            if event.clickCount >= 2 {
                window.performZoom(nil)
            } else {
                beginChromeDrag(with: event)
            }
            return nil
        case .leftMouseDragged:
            if chromeDragActive {
                terminal.selection.active = false
            }
            return event
        case .leftMouseUp:
            if chromeDragActive {
                finishChromeDrag()
            }
            return event
        default:
            return event
        }
    }

    private func isEventInChrome(_ event: NSEvent) -> Bool {
        guard let content = window.contentView else { return false }
        let point = content.convert(event.locationInWindow, from: nil)
        return point.y > content.bounds.maxY - 30
    }

    private func isEventOverTrafficLight(_ event: NSEvent) -> Bool {
        for type: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window.standardWindowButton(type), !button.isHidden else { continue }
            let rect = button.convert(button.bounds.insetBy(dx: -2, dy: -2), to: nil)
            if rect.contains(event.locationInWindow) {
                return true
            }
        }
        return false
    }

    private func setTitlebarVisible(_ visible: Bool) {
        if shouldKeepChromePinned(), !visible { return }
        window.titleVisibility = .hidden
        titlebarOverlay.isHidden = false
        terminal.titlebarChromeCapturesMouse = visible && !commandHidesChrome()
        applyChromeAppearance(visible: visible)
        invalidateChromeCursorRects()
    }

    private func applyChromeAppearance(visible: Bool) {
        let alpha: CGFloat = visible ? 1 : 0
        withoutViewAnimation {
            self.titlebarOverlay.layer?.removeAllAnimations()
            // Keep the overlay view itself opaque to hit-testing. Fading
            // alphaValue to 0 lets AppKit deliver hover/clicks to the terminal
            // under the traffic-light strip, which fights chrome show/hide.
            self.titlebarOverlay.alphaValue = 1
            self.titlebarOverlay.setChromeVisible(visible)
            self.titleLabel.alphaValue = alpha
            self.applyTrafficLightAlpha(alpha)
            self.applyTrafficLightsColored(visible)
        }
    }

    private func withoutViewAnimation(_ work: () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setAnimationDuration(0)
            work()
            CATransaction.commit()
        }
    }

    private func disableNativeTitlebarAnimations() {
        let noAnim: [NSAnimatablePropertyKey: Any] = [
            "alphaValue": NSNull(),
            "hidden": NSNull()
        ]
        let noLayer: [String: CAAction] = [
            "opacity": NSNull(),
            "hidden": NSNull(),
            "onOrderIn": NSNull(),
            "onOrderOut": NSNull()
        ]
        titlebarOverlay.animations = noAnim
        for type: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window.standardWindowButton(type) else { continue }
            button.animations = noAnim
            button.wantsLayer = true
            button.layer?.actions = noLayer
            if let group = button.superview {
                group.animations = noAnim
                group.wantsLayer = true
                group.layer?.actions = noLayer
                if let container = group.superview {
                    container.animations = noAnim
                    container.wantsLayer = true
                    container.layer?.actions = noLayer
                }
            }
        }
    }

    private func applyTrafficLightAlpha(_ alpha: CGFloat) {
        invokeDoubleSetter(window, "setStandardWindowTitleButtonsAlphaValue:", alpha)
        for type: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window.standardWindowButton(type) else { continue }
            button.animations = ["alphaValue": NSNull()]
            button.layer?.removeAllAnimations()
            let hide = ShuttleWindowChrome.usesHalfDisplay && type != .closeButton
            button.isHidden = hide
            button.alphaValue = hide ? 0 : alpha
            if let group = button.superview {
                group.animations = ["alphaValue": NSNull(), "hidden": NSNull()]
                group.layer?.removeAllAnimations()
            }
        }
    }

    private func invalidateChromeCursorRects() {
        window.invalidateCursorRects(for: terminal)
        window.invalidateCursorRects(for: titlebarOverlay)
        if let content = window.contentView {
            window.invalidateCursorRects(for: content)
        }
    }

    func beginChromeDrag(with event: NSEvent) {
        if chromeDragActive { return }
        chromeDragActive = true
        chromeDragStartFrame = window.frame
        terminal.setChromeDragActive(true)
        terminal.selection.active = false
        terminal.setNeedsDisplay(terminal.bounds)
        pinChromeAppearance()
        if ShuttleWindowChrome.usesHalfDisplay {
            ShuttleWindowChrome.trackDrag(window)
        } else {
            ShuttleWindowChrome.animateSnapForDrag(window)
            if chromeDragActive, NSEvent.pressedMouseButtons & 1 != 0 {
                window.performDrag(with: Self.mouseDownEvent(for: window, from: event))
            }
        }
        finishChromeDrag()
    }

    private func finishChromeDrag() {
        guard chromeDragActive else { return }
        let startFrame = chromeDragStartFrame
        chromeDragStartFrame = nil
        chromeDragActive = false
        terminal.setChromeDragActive(false)
        if ShuttleWindowChrome.usesHalfDisplay {
            // A click on the titlebar / traffic-light strip still runs trackDrag.
            // Settling that as a drop pans the carousel back to columns 1–2.
            let moved = startFrame.map {
                abs($0.minX - window.frame.minX) >= 6
                    || abs($0.minY - window.frame.minY) >= 6
                    || abs($0.width - window.frame.width) >= 6
                    || abs($0.height - window.frame.height) >= 6
            } ?? true
            if moved {
                ShuttleTerminalController.shared.settleDraggedWindow(self)
            }
        } else {
            ShuttleWindowChrome.constrain(window, magnetic: false)
            ShuttleTerminalController.shared.rememberWindowSize(window.frame.size)
        }
        applyFocusAppearance()
        handleMonitoredMouse()
    }

    private func pinChromeAppearance() {
        cancelChromeShow()
        titlebarShown = true
        pointerInside = true
        chromeHovered = true
        withoutViewAnimation {
            self.titlebarOverlay.layer?.removeAllAnimations()
            self.titlebarOverlay.alphaValue = 1
            self.titlebarOverlay.setChromeVisible(true)
            self.titleLabel.alphaValue = 1
            self.applyTrafficLightAlpha(1)
            self.forceTrafficLightsHovered()
        }
    }

    private static func mouseDownEvent(for window: NSWindow, from original: NSEvent) -> NSEvent {
        NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: window.mouseLocationOutsideOfEventStream,
            modifierFlags: original.modifierFlags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: original.eventNumber,
            clickCount: 1,
            pressure: 1
        ) ?? original
    }

    func snapshot() -> ShuttleWindowSnapshot {
        let live = ShuttleGrokResume.liveSession(shellPid: terminal.process.shellPid)
        let cwd = live.flatMap { $0.cwd ?? ShuttleGrokResume.path(fromOSC: directory) }
        let frame = layoutFrame ?? window.frame
        return ShuttleWindowSnapshot(
            cmd: command,
            after: afterCommand,
            title: hostTitle,
            theme: theme.name,
            font: fontFamily,
            fontSize: Double(fontSize),
            reconnect: reconnect,
            x: Double(frame.origin.x),
            y: Double(frame.origin.y),
            width: Double(frame.size.width),
            height: Double(frame.size.height),
            buffer: captureBuffer(),
            grokSessionId: live?.id,
            grokCwd: cwd,
            agentKind: live?.kind.rawValue
        )
    }

    private func applyCaretStyle() {
        terminal.syncCaretToKeyWindow()
    }

    private func applyFocusAppearance() {
        let focused = window.isKeyWindow && NSApp.isActive
        let dark = isDarkThemeBackground()
        let dim: CGFloat = focused ? 0 : (dark ? 0.14 : 0.08)
        // Animating the dim overlay while the app is resigning snapshots a
        // layer AppKit is about to dump; leftover Grok cells show through.
        if NSApp.isActive {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                dimOverlay.animator().alphaValue = dim
            }
        } else {
            dimOverlay.alphaValue = dim
        }
        if let layer = hoverView?.layer ?? window.contentView?.layer {
            layer.borderWidth = 0
        }
        let color: NSColor
        if focused {
            color = dark
                ? NSColor.white.withAlphaComponent(0.38)
                : NSColor.black.withAlphaComponent(0.22)
        } else {
            color = dark
                ? NSColor.white.withAlphaComponent(0.08)
                : NSColor.black.withAlphaComponent(0.08)
        }
        focusBorder.apply(
            color: color,
            radius: windowCornerRadius(),
            scale: window.backingScaleFactor
        )
    }

    private func windowCornerRadius() -> CGFloat {
        if window.styleMask.contains(.fullScreen) { return 0 }
        let objects: [AnyObject] = [window.contentView?.superview, window].compactMap { $0 }
        for object in objects {
            for name in ["_cornerRadius", "roundedCornerRadius", "cornerRadius"] {
                let sel = NSSelectorFromString(name)
                guard object.responds(to: sel), let imp = object.method(for: sel) else { continue }
                typealias Getter = @convention(c) (AnyObject, Selector) -> CGFloat
                let radius = unsafeBitCast(imp, to: Getter.self)(object, sel)
                if radius.isFinite, radius > 0.5, radius < 80 {
                    return radius
                }
            }
        }
        if #available(macOS 26.0, *) { return 16 }
        return 10
    }

    private func isDarkThemeBackground() -> Bool {
        guard let color = theme.background.usingColorSpace(.deviceRGB) else { return true }
        let luminance = 0.299 * color.redComponent + 0.587 * color.greenComponent + 0.114 * color.blueComponent
        return luminance < 0.5
    }

    private func captureBuffer() -> String {
        let term = terminal.getTerminal()
        let buf = term.buffer
        var rows: [String] = []
        rows.reserveCapacity(buf.lines.count)
        for i in 0..<buf.lines.count {
            var line = buf.lines[i].translateToString(
                trimRight: true,
                skipNullCellsFollowingWide: true,
                characterProvider: { term.getCharacter(for: $0) }
            )
            if line.contains("\0") {
                line = line.replacingOccurrences(of: "\0", with: " ")
            }
            rows.append(line)
        }
        while rows.first?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            rows.removeFirst()
        }
        while rows.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            rows.removeLast()
        }
        if rows.count > 2000 {
            rows = Array(rows.suffix(2000))
        }
        var text = rows.joined(separator: "\n")
        if text.count > 250_000 {
            text = String(text.suffix(250_000))
            if let idx = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: idx)...])
            }
        }
        return text
    }

    private func flushRestoredBufferIfNeeded() {
        guard let text = pendingRestoreText else {
            startDeferredShellIfNeeded()
            return
        }
        let width = terminal.bounds.width
        if width <= 1 {
            return
        }
        if let cellW = terminal.cellDimension?.width, cellW > 1 {
            let expectedCols = max(1, Int(width / cellW))
            if abs(expectedCols - terminal.getTerminal().cols) > 2 {
                return
            }
        }
        pendingRestoreText = nil
        let payload = Self.restorePayload(from: text)
        if !payload.isEmpty {
            terminal.feed(text: payload)
        }
        startDeferredShellIfNeeded()
    }

    private func startDeferredShellIfNeeded() {
        guard deferredStartShell else { return }
        deferredStartShell = false
        startShell()
    }

    /// Replay saved rows as a grid: wrap off, CR+LF per row, so columns stay
    /// aligned. A lone LF would leave the cursor in the same column and shove
    /// the next row to the right.
    private static func restorePayload(from text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var out = "\u{1b}[?7l\u{1b}[2J\u{1b}[H"
        for (index, line) in lines.enumerated() {
            out += String(line)
            if index < lines.count - 1 || !line.isEmpty {
                out += "\r\n"
            }
        }
        out += "\u{1b}[?7h"
        return out
    }

    private static func clampedFrame(_ frame: NSRect) -> NSRect {
        let screen = NSScreen.screens.first(where: {
            $0.visibleFrame.intersects(frame)
                || ShuttleWindowChrome.layoutBounds(on: $0).intersects(frame)
        }) ?? NSScreen.main
        let vis = screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let bounds = ShuttleWindowChrome.usesHalfDisplay
            ? ShuttleWindowChrome.layoutBounds(in: vis)
            : vis
        let maxW = ShuttleWindowChrome.workspace(in: vis).width
        var f = frame
        f.size.width = min(max(f.width, min(360, maxW)), maxW)
        f.size.height = min(max(f.height, min(180, vis.height)), vis.height)
        if f.maxX > bounds.maxX { f.origin.x = bounds.maxX - f.width }
        if f.minX < bounds.minX { f.origin.x = bounds.minX }
        if f.maxY > vis.maxY { f.origin.y = vis.maxY - f.height }
        if f.minY < vis.minY { f.origin.y = vis.minY }
        return f
    }

    private func applyTrafficLightsColored(_ on: Bool) {
        chromeHovered = on
        withoutViewAnimation {
            if on {
                self.forceTrafficLightsHovered()
            } else {
                self.forceTrafficLightsIdle()
            }
            for type: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
                self.window.standardWindowButton(type)?.needsDisplay = true
            }
        }
    }

    private func forceTrafficLightsHovered() {
        if let theme = window.contentView?.superview {
            theme.layer?.removeAllAnimations()
            invokeBoolSetter(theme, "_setTemporaryMouseOutsideLeftGroup:", false)
            invokeTwoBools(theme, "_setMouseEnteredGroup:entered:", true, true)
            invokeDoubleSetter(theme, "setButtonRevealAmount:", 1)
        }
        if let group = window.standardWindowButton(.closeButton)?.superview {
            group.layer?.removeAllAnimations()
            invokeDoubleSetter(group, "setButtonRevealAmount:", 1)
            if let container = group.superview {
                container.layer?.removeAllAnimations()
                invokeDoubleSetter(container, "setButtonRevealAmount:", 1)
            }
        }
        invokeDoubleSetter(window, "setStandardWindowTitleButtonsAlphaValue:", 1)
        for type: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window.standardWindowButton(type) else { continue }
            button.layer?.removeAllAnimations()
            let hide = ShuttleWindowChrome.usesHalfDisplay && type != .closeButton
            button.isHidden = hide
            button.alphaValue = hide ? 0 : 1
        }
    }

    private func forceTrafficLightsIdle() {
        if let theme = window.contentView?.superview {
            theme.layer?.removeAllAnimations()
            invokeTwoBools(theme, "_setMouseEnteredGroup:entered:", true, false)
            invokeDoubleSetter(theme, "setButtonRevealAmount:", 0)
        }
        if let group = window.standardWindowButton(.closeButton)?.superview {
            group.layer?.removeAllAnimations()
            invokeDoubleSetter(group, "setButtonRevealAmount:", 0)
            if let container = group.superview {
                container.layer?.removeAllAnimations()
                invokeDoubleSetter(container, "setButtonRevealAmount:", 0)
            }
        }
    }

    private func invokeBoolSetter(_ object: AnyObject, _ selectorName: String, _ value: Bool) {
        let sel = NSSelectorFromString(selectorName)
        guard object.responds(to: sel), let imp = object.method(for: sel) else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(imp, to: Fn.self)(object, sel, value)
    }

    private func invokeTwoBools(_ object: AnyObject, _ selectorName: String, _ a: Bool, _ b: Bool) {
        let sel = NSSelectorFromString(selectorName)
        guard object.responds(to: sel), let imp = object.method(for: sel) else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, Bool, Bool) -> Void
        unsafeBitCast(imp, to: Fn.self)(object, sel, a, b)
    }

    private func invokeDoubleSetter(_ object: AnyObject, _ selectorName: String, _ value: CGFloat) {
        let sel = NSSelectorFromString(selectorName)
        guard object.responds(to: sel), let imp = object.method(for: sel) else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, CGFloat) -> Void
        unsafeBitCast(imp, to: Fn.self)(object, sel, value)
    }

    private enum FindDirection {
        case forward, backward
    }

    private func performFind(direction: FindDirection) {
        let query = findField.stringValue
        guard !query.isEmpty else {
            findCountLabel.stringValue = ""
            return
        }
        if direction == .forward {
            _ = terminal.findNext(query)
        } else {
            _ = terminal.findPrevious(query)
        }
        let summary = terminal.searchMatchSummary(query)
        findCountLabel.stringValue = summary.total > 0 ? "\(summary.index)/\(summary.total)" : "0"
    }
}

enum ShuttleTermReconnect {
    static func isRemote(_ command: String) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let head = trimmed.split(whereSeparator: \.isWhitespace).first.map(String.init)?.lowercased() ?? ""
        return ["ssh", "mosh", "autossh", "telnet", "sftp"].contains(head)
    }

    static func isRebootCommand(_ line: String) -> Bool {
        var text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hash = text.firstIndex(of: "#") {
            text = String(text[..<hash]).trimmingCharacters(in: .whitespaces)
        }
        let prompt = [
            #"^[A-Za-z0-9._-]+@[A-Za-z0-9._-]+[^\n]{0,80}?!#[ \t]*"#,
            #"^[A-Za-z0-9._-]+@[A-Za-z0-9._-]+[^\n]{0,80}?[#$%>❯➜][#%!]?[ \t]+"#,
            #"^[%$#❯➜][ \t]+"#
        ]
        for pattern in prompt {
            if let range = text.range(of: pattern, options: .regularExpression) {
                text = String(text[range.upperBound...])
                break
            }
        }
        var tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return false }
        let wrappers: Set<String> = ["sudo", "doas", "command", "time", "nice", "nohup"]
        while let first = tokens.first?.lowercased(), wrappers.contains(first) {
            tokens.removeFirst()
            while let flag = tokens.first, flag.hasPrefix("-") {
                tokens.removeFirst()
            }
        }
        guard let command = tokens.first else { return false }
        let base = URL(fileURLWithPath: command).lastPathComponent.lowercased()
        return base == "reboot"
    }
}

/// Lets overflow columns sit past the screen edge in half mode. AppKit's
/// default constrain pulls those windows onto the two visible columns, so
/// hover only ever hit the first two.
private final class ShuttleTermWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        guard ShuttleWindowChrome.usesHalfDisplay else {
            return super.constrainFrameRect(frameRect, to: screen)
        }
        let vis = (screen ?? self.screen)?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? frameRect
        let bounds = ShuttleWindowChrome.layoutBounds(in: vis)
        var frame = frameRect
        if frame.maxY > vis.maxY { frame.origin.y = vis.maxY - frame.height }
        if frame.minY < vis.minY { frame.origin.y = vis.minY }
        if frame.maxX > bounds.maxX { frame.origin.x = bounds.maxX - frame.width }
        if frame.minX < bounds.minX { frame.origin.x = bounds.minX }
        return frame
    }
}

enum ShuttleWindowChrome {
    static let snapWidthFraction: CGFloat = 0.33
    static let snapHeightFraction: CGFloat = 0.285
    static let snapDuration: TimeInterval = 0.22
    private static let edgeSnap: CGFloat = 28
    /// Overflow stays parked until this much of it is in the half. A 1–8 pt
    /// peek is enough for AppKit to pull the whole column onto the display.
    static let outerRevealOverlap: CGFloat = 48
    /// Points past the inner edge before the leaving column fades and scales.
    private static let panRecedeSlop: CGFloat = 8

    static func normalizedDisplaySize(_ value: String?) -> String {
        switch value?.lowercased() {
        case "left", "left half", "left_half", "lefthalf":
            return "left"
        case "right", "right half", "right_half", "righthalf":
            return "right"
        default:
            return "full"
        }
    }

    static var usesHalfDisplay: Bool {
        let size = normalizedDisplaySize(ShuttleTerminalController.shared.displaySize)
        return size == "left" || size == "right"
    }

    static func workspace(on screen: NSScreen?) -> NSRect {
        let vis = screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        return workspace(in: vis)
    }

    static func workspace(for window: NSWindow) -> NSRect {
        workspace(on: window.screen ?? screen(for: NSEvent.mouseLocation, window: window))
    }

    static func workspace(in vis: NSRect) -> NSRect {
        let half = vis.width / 2
        switch normalizedDisplaySize(ShuttleTerminalController.shared.displaySize) {
        case "left":
            return NSRect(x: vis.minX, y: vis.minY, width: half, height: vis.height)
        case "right":
            return NSRect(x: vis.minX + half, y: vis.minY, width: vis.width - half, height: vis.height)
        default:
            return vis
        }
    }

    /// Strip used to size and place windows in half mode. Wider than the visible
    /// half so extra columns sit off the outer edge and can be scrolled in.
    static func layoutBounds(on screen: NSScreen?) -> NSRect {
        let vis = screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        return layoutBounds(in: vis)
    }

    static func layoutBounds(for window: NSWindow) -> NSRect {
        layoutBounds(on: window.screen ?? screen(for: NSEvent.mouseLocation, window: window))
    }

    static func layoutBounds(in vis: NSRect) -> NSRect {
        let view = workspace(in: vis)
        guard usesHalfDisplay else { return view }
        if normalizedDisplaySize(ShuttleTerminalController.shared.displaySize) == "left" {
            return NSRect(x: view.maxX - vis.width, y: view.minY, width: vis.width, height: view.height)
        }
        return NSRect(x: view.minX, y: view.minY, width: vis.width, height: view.height)
    }

    static func frameCrossesInnerEdge(_ frame: NSRect, viewport: NSRect) -> Bool {
        switch normalizedDisplaySize(ShuttleTerminalController.shared.displaySize) {
        case "left":
            return frame.maxX > viewport.maxX + 1
        case "right":
            return frame.minX < viewport.minX - 1
        default:
            return false
        }
    }

    /// True when a live-pan window hangs off the outer screen edge (right on
    /// the right half, left on the left half) and should slide in in front.
    static func hangsOffOuterEdge(_ frame: NSRect, in viewport: NSRect) -> Bool {
        switch normalizedDisplaySize(ShuttleTerminalController.shared.displaySize) {
        case "left":
            return frame.minX < viewport.minX - 1
        case "right":
            return frame.maxX > viewport.maxX + 1
        default:
            return false
        }
    }

    /// True when a window should be on-screen in half mode: it overlaps the
    /// visible half and does not spill into the other half. Overflow that
    /// hangs off the outer edge stays hidden until a swipe brings it in;
    /// showing it lets AppKit clamp the frame onto columns 1–2 and steal hover.
    static func carouselShows(_ frame: NSRect, in viewport: NSRect) -> Bool {
        let overlaps = frame.maxX > viewport.minX + 1 && frame.minX < viewport.maxX - 1
        guard overlaps, !frameCrossesInnerEdge(frame, viewport: viewport) else { return false }
        return !hangsOffOuterEdge(frame, in: viewport)
    }

    /// Parked overflow must enter this far before it is ordered in. Tiny
    /// diagonal pans otherwise flash the outer column on the half.
    static func shouldRevealFromOuterEdge(_ frame: NSRect, in viewport: NSRect) -> Bool {
        guard hangsOffOuterEdge(frame, in: viewport) else { return true }
        return overlapWidth(frame, in: viewport) >= outerRevealOverlap
    }

    /// How far a window has slid past the inner edge, 0...1. Used to fade
    /// and scale the leaving column.
    static func innerExitProgress(_ frame: NSRect, in viewport: NSRect) -> CGFloat {
        let span = max(frame.width, 1)
        switch normalizedDisplaySize(ShuttleTerminalController.shared.displaySize) {
        case "left":
            return min(max((frame.maxX - viewport.maxX) / span, 0), 1)
        case "right":
            return min(max((viewport.minX - frame.minX) / span, 0), 1)
        default:
            return 0
        }
    }

    /// Live-pan placement. Windows that still fit in the half keep their
    /// panned frame (incoming columns may hang off the outer screen edge).
    /// A column that would cross the inner edge stays pinned in the half,
    /// fades, and scales down so it recedes behind the rest.
    static func panExitPlacement(_ frame: NSRect, in viewport: NSRect) -> (frame: NSRect, fade: CGFloat, scale: CGFloat)? {
        let overlaps = frame.maxX > viewport.minX + 1 && frame.minX < viewport.maxX - 1
        let progress = innerExitProgress(frame, in: viewport)
        if progress >= 0.96 { return nil }
        let recedePoints = progress * max(frame.width, 1)
        if recedePoints <= panRecedeSlop {
            guard overlaps else { return nil }
            return (frame, 1, 1)
        }
        var pinned = frame
        switch normalizedDisplaySize(ShuttleTerminalController.shared.displaySize) {
        case "left":
            pinned.origin.x = viewport.maxX - frame.width
        case "right":
            pinned.origin.x = viewport.minX
        default:
            break
        }
        let fade = max(0, 1 - progress)
        let scale = max(0.72, 1 - 0.28 * progress)
        return (pinned, fade, scale)
    }

    static func overlapWidth(_ frame: NSRect, in viewport: NSRect) -> CGFloat {
        let overlap = frame.intersection(viewport)
        if overlap.isNull || overlap.width <= 0 { return 0 }
        return overlap.width
    }

    static func setPanFrame(_ window: NSWindow, _ frame: NSRect, fade _: CGFloat) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            // Keep alpha at 1. A faded window composites above opaque siblings,
            // so column 1 would paint on top of column 2 during a swipe.
            window.alphaValue = 1
        }
        setFrameWithoutImplicitAnimation(window, frame)
    }

    static func applyPanVisuals(_ window: NSWindow, fade: CGFloat, scale: CGFloat) {
        let fading = fade < 0.995
        let shrinking = scale < 0.995
        if !fading && !shrinking {
            resetPanVisuals(window)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            window.alphaValue = 1
            // Keep the window opaque. `isOpaque = false` plus empty TUI cells
            // lets windowNumber(at:) and hover-focus punch through to the
            // terminal behind, so leftover text shows and ⌘R/scroll miss.
            // Fade the holder layer; window alpha would lift this column over
            // the one sliding in front of it.
            window.isOpaque = true
            window.hasShadow = !shrinking && fade > 0.4
        }
        guard let holder = panHolder(in: window) else { return }
        holder.wantsLayer = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        holder.layer?.opacity = Float(max(0, min(1, fade)))
        if shrinking {
            let frame = holder.frame
            holder.layer?.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            holder.layer?.position = CGPoint(x: frame.midX, y: frame.midY)
            holder.layer?.transform = CATransform3DMakeScale(scale, scale, 1)
        } else {
            holder.layer?.transform = CATransform3DIdentity
            holder.layer?.anchorPoint = CGPoint(x: 0, y: 0)
            holder.layer?.position = CGPoint(x: holder.frame.minX, y: holder.frame.minY)
        }
        CATransaction.commit()
    }

    static func resetPanVisuals(_ window: NSWindow) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            window.alphaValue = 1
            window.isOpaque = true
            window.hasShadow = true
        }
        resetPanHolder(in: window)
        if let view = window.contentView {
            resetLayerGeometry(view)
        }
    }

    private static func panHolder(in window: NSWindow) -> NSView? {
        window.contentView?.subviews.first(where: { $0 is TerminalHolderView })
    }

    private static func resetPanHolder(in window: NSWindow) {
        if let holder = panHolder(in: window) {
            resetLayerGeometry(holder)
        }
    }

    private static func resetLayerGeometry(_ view: NSView) {
        guard view.layer != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.layer?.transform = CATransform3DIdentity
        view.layer?.anchorPoint = CGPoint(x: 0, y: 0)
        view.layer?.position = CGPoint(x: view.frame.minX, y: view.frame.minY)
        view.layer?.opacity = 1
        CATransaction.commit()
    }

    static func resetPanFade(_ window: NSWindow) {
        resetPanVisuals(window)
    }

    @discardableResult
    static func constrain(_ window: NSWindow, magnetic: Bool) -> Bool {
        // Half mode: clamp to the full-width layout strip, not the visible
        // half. Clamping to the half pulls overflow columns onto the two
        // on-screen ones, so hover only hits those two.
        let vis = usesHalfDisplay ? layoutBounds(for: window) : workspace(for: window)
        let fitted = fittedFrame(window.frame, into: vis, minSize: window.minSize, magnetic: magnetic)
        guard fitted != window.frame else { return false }
        window.setFrame(fitted, display: true, animate: false)
        return true
    }

    static func snapForDrag(_ window: NSWindow) {
        animateSnapForDrag(window)
    }

    static func trackDrag(_ window: NSWindow) {
        let start = window.frame
        let startMouse = NSEvent.mouseLocation
        let relX = start.width > 1 ? (startMouse.x - start.minX) / start.width : 0.5
        let relY = start.height > 1 ? (startMouse.y - start.minY) / start.height : 0.85
        while NSEvent.pressedMouseButtons & 1 != 0 {
            applyDragFrame(window, width: window.frame.width, height: window.frame.height, relX: relX, relY: relY)
            RunLoop.current.run(mode: .eventTracking, before: Date(timeIntervalSinceNow: 1.0 / 60.0))
        }
    }

    static func animateSnapForDrag(_ window: NSWindow, onTick: (() -> Void)? = nil) {
        interruptFrameAnimations(window)
        guard let target = snapTarget(for: window) else { return }
        let start = window.frame
        let startMouse = NSEvent.mouseLocation
        let relX = start.width > 1 ? (startMouse.x - start.minX) / start.width : 0.5
        let relY = start.height > 1 ? (startMouse.y - start.minY) / start.height : 0.85
        let startTime = ProcessInfo.processInfo.systemUptime
        while true {
            let elapsed = ProcessInfo.processInfo.systemUptime - startTime
            let t = min(1 as CGFloat, CGFloat(elapsed / snapDuration))
            let remain = 1 - t
            let eased = 1 - remain * remain * remain
            let width = start.width + (target.width - start.width) * eased
            let height = start.height + (target.height - start.height) * eased
            applyDragFrame(window, width: width, height: height, relX: relX, relY: relY)
            onTick?()
            if t >= 1 { break }
            if NSEvent.pressedMouseButtons & 1 == 0 { break }
            RunLoop.current.run(mode: .eventTracking, before: Date(timeIntervalSinceNow: 1.0 / 60.0))
        }
        if NSEvent.pressedMouseButtons & 1 != 0 {
            applyDragFrame(window, width: target.width, height: target.height, relX: relX, relY: relY)
            onTick?()
        }
    }

    private static func interruptFrameAnimations(_ window: NSWindow) {
        let sel = NSSelectorFromString("_interruptFrameAnimations")
        guard window.responds(to: sel) else { return }
        window.perform(sel)
    }

    private static func snapTarget(for window: NSWindow) -> NSSize? {
        guard let screen = screen(for: NSEvent.mouseLocation, window: window) else { return nil }
        let vis = workspace(on: screen)
        let width = max(window.minSize.width, vis.width * snapWidthFraction)
        let height = max(window.minSize.height, vis.height * snapHeightFraction)
        let old = window.frame
        if old.width <= width || old.height <= height {
            return nil
        }
        return NSSize(width: min(width, vis.width), height: min(height, vis.height))
    }

    private static func applyDragFrame(
        _ window: NSWindow,
        width: CGFloat,
        height: CGFloat,
        relX: CGFloat,
        relY: CGFloat
    ) {
        let mouse = NSEvent.mouseLocation
        var frame = NSRect(
            x: mouse.x - relX * width,
            y: mouse.y - relY * height,
            width: width,
            height: height
        )
        let vis = workspace(on: screen(for: mouse, window: window))
        frame = fittedFrame(frame, into: vis, minSize: window.minSize, magnetic: usesHalfDisplay)
        setFrameWithoutImplicitAnimation(window, frame)
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private static func fittedFrame(
        _ frame: NSRect,
        into vis: NSRect,
        minSize: NSSize,
        magnetic: Bool
    ) -> NSRect {
        var f = frame
        f.size.width = min(max(f.width, min(minSize.width, vis.width)), vis.width)
        f.size.height = min(max(f.height, min(minSize.height, vis.height)), vis.height)
        if f.maxX > vis.maxX { f.origin.x = vis.maxX - f.width }
        if f.minX < vis.minX { f.origin.x = vis.minX }
        if f.maxY > vis.maxY { f.origin.y = vis.maxY - f.height }
        if f.minY < vis.minY { f.origin.y = vis.minY }
        if magnetic {
            if abs(f.minX - vis.minX) <= edgeSnap { f.origin.x = vis.minX }
            if abs(f.maxX - vis.maxX) <= edgeSnap { f.origin.x = vis.maxX - f.width }
            if abs(f.minY - vis.minY) <= edgeSnap { f.origin.y = vis.minY }
            if abs(f.maxY - vis.maxY) <= edgeSnap { f.origin.y = vis.maxY - f.height }
        }
        return f
    }

    private static func setFrameWithoutImplicitAnimation(_ window: NSWindow, _ frame: NSRect) {
        let sel = NSSelectorFromString("_setFrame:display:allowImplicitAnimation:stashSize:")
        if window.responds(to: sel), let imp = window.method(for: sel) {
            typealias Fn = @convention(c) (AnyObject, Selector, NSRect, Bool, Bool, Bool) -> Void
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                context.allowsImplicitAnimation = false
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                unsafeBitCast(imp, to: Fn.self)(window, sel, frame, true, false, false)
                CATransaction.commit()
            }
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            window.setFrame(frame, display: true, animate: false)
        }
    }

    private static func screen(for point: NSPoint, window: NSWindow) -> NSScreen? {
        NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? window.screen ?? NSScreen.main
    }
}

private final class TerminalHolderView: NSView {
    var onLayout: (() -> Void)?
    override var isOpaque: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func layout() {
        super.layout()
        onLayout?()
    }
}

final class HoverContentView: NSView {
    weak var session: ShuttleTerminalSession?
    private let titlebarChromeHeight: CGFloat = 30
    override var isOpaque: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        let height = min(titlebarChromeHeight, bounds.height)
        let chrome = NSRect(
            x: bounds.minX,
            y: bounds.maxY - height,
            width: bounds.width,
            height: height
        )
        addCursorRect(chrome, cursor: .arrow)
    }

    override func cursorUpdate(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        if location.y > bounds.maxY - titlebarChromeHeight {
            NSCursor.arrow.set()
        } else {
            super.cursorUpdate(with: event)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        session?.mouseEnteredWindow()
        session?.mouseMovedInWindow(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        session?.mouseExitedWindow()
    }

    override func mouseMoved(with event: NSEvent) {
        session?.mouseMovedInWindow(at: convert(event.locationInWindow, from: nil))
    }
}

private final class FocusDimView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isOpaque: Bool { false }
}

private final class FocusBorderView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isOpaque: Bool { false }

    func apply(color: NSColor, radius: CGFloat, scale: CGFloat) {
        wantsLayer = true
        guard let layer else { return }
        layer.backgroundColor = .clear
        layer.borderWidth = 1
        layer.borderColor = color.cgColor
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
        layer.contentsScale = max(scale, 1)
        layer.masksToBounds = true
    }

    private func configure() {
        wantsLayer = true
        layer?.backgroundColor = .clear
        layer?.masksToBounds = true
    }
}

private final class TitlebarOverlayView: NSView {
    weak var session: ShuttleTerminalSession?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureLayer()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureLayer()
    }

    private func configureLayer() {
        wantsLayer = true
        animations = ["alphaValue": NSNull(), "hidden": NSNull()]
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        layer?.actions = [
            "opacity": NSNull(),
            "hidden": NSNull(),
            "onOrderIn": NSNull(),
            "onOrderOut": NSNull()
        ]
    }

    func setChromeVisible(_ visible: Bool) {
        layer?.backgroundColor = NSColor.black.withAlphaComponent(visible ? 0.55 : 0).cgColor
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard bounds.contains(point) else {
            return nil
        }
        guard session?.overlayShouldReceiveMouse() == true else {
            return nil
        }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let button = trafficLightButton(at: point) {
            button.mouseDown(with: event)
            return
        }
        if event.clickCount >= 2 {
            window?.performZoom(nil)
            return
        }
        if let session {
            session.beginChromeDrag(with: event)
        } else {
            window?.performDrag(with: event)
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.arrow.set()
    }

    private func trafficLightButton(at point: NSPoint) -> NSButton? {
        guard let window else { return nil }
        for type: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window.standardWindowButton(type), !button.isHidden else { continue }
            let rect = convert(button.bounds.insetBy(dx: -2, dy: -2), from: button)
            if rect.contains(point) {
                return button
            }
        }
        return nil
    }
}

private final class ModeToastView: NSView {
    private let stateLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.08, alpha: 0.95).cgColor
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 2
        layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor

        func style(_ field: NSTextField, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
            field.font = NSFont.systemFont(ofSize: size, weight: weight)
            field.textColor = color
            field.alignment = .center
            field.drawsBackground = false
            field.isBezeled = false
            field.isEditable = false
            field.isSelectable = false
            field.translatesAutoresizingMaskIntoConstraints = false
        }
        style(stateLabel, size: 28, weight: .heavy, color: .white)
        style(titleLabel, size: 14, weight: .semibold, color: .white)
        style(detailLabel, size: 12, weight: .regular, color: NSColor.white.withAlphaComponent(0.8))

        addSubview(stateLabel)
        addSubview(titleLabel)
        addSubview(detailLabel)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(greaterThanOrEqualToConstant: 280),
            stateLabel.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            stateLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            stateLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            titleLabel.topAnchor.constraint(equalTo: stateLabel.bottomAnchor, constant: 4),
            titleLabel.leadingAnchor.constraint(equalTo: stateLabel.leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: stateLabel.trailingAnchor),
            detailLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            detailLabel.leadingAnchor.constraint(equalTo: stateLabel.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: stateLabel.trailingAnchor),
            detailLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setOn(_ on: Bool) {
        stateLabel.stringValue = on ? "ON" : "OFF"
        stateLabel.textColor = .white
        titleLabel.stringValue = on ? "Mouse reporting is on" : "Mouse reporting is off"
        detailLabel.stringValue = on
            ? "Clicks and scroll go to Grok Build"
            : "Clicks select text · scroll the terminal"
        layer?.backgroundColor = on
            ? NSColor(calibratedRed: 0.10, green: 0.38, blue: 0.20, alpha: 0.96).cgColor
            : NSColor(calibratedRed: 0.52, green: 0.10, blue: 0.12, alpha: 0.96).cgColor
        layer?.borderColor = on
            ? NSColor(calibratedRed: 0.45, green: 0.92, blue: 0.55, alpha: 0.9).cgColor
            : NSColor(calibratedRed: 1, green: 0.55, blue: 0.50, alpha: 0.9).cgColor
        needsDisplay = true
    }
}
