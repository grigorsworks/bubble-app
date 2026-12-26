import AppKit
import SwiftUI
import Carbon.HIToolbox

final class OverlayPanel: NSPanel {
    /// Only the open window takes the keyboard; clicking the bubble must not take it from the app in use.
    var wantsKeyboard = false
    override var canBecomeKey: Bool { wantsKeyboard }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Lets the first click work even when another app is in front.
final class OverlayHost: NSHostingView<OverlayView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = BubbleModel()
    let store = ChatStore()
    let hands = MacHands()
    lazy var reflex = Reflex(hands: hands)
    lazy var assistant = Assistant(model: model, store: store, hands: hands, makeBrain: { Engine.makeBrain() },
                                   reflex: { [weak self] text, screen in self?.reflex.match(text, screen: screen) })
    lazy var talk = TalkMode(model: model, store: store, assistant: assistant, reflex: reflex)
    var choice = Engine.choice
    var panel: OverlayPanel!
    var statusItem: NSStatusItem!
    var grab: CGPoint?
    /// The bubble when its corner was grabbed: its size, its top centre, and the mouse seen from there.
    private var sizeGrab: (scale: CGFloat, top: CGPoint, mouse: CGPoint)?
    var displayID: CGDirectDisplayID?
    var monitors: [Any] = []
    var hotKey: EventHotKeyRef?
    /// The app the user was in before Bubble. It gets the front back whenever macOS puts Bubble there.
    private var previous: NSRunningApplication?
    private var started = Date.distantFuture
    /// A click on the Dock icon first counts as a click away and folds the window. It must not open again then.
    private var foldedAt = Date.distantPast
    /// When Command Tab or the Dock last opened the window.
    private var shownAt = Date.distantPast

    func applicationDidFinishLaunching(_ note: Notification) {
        _ = ScreenSight.shared   // from the start, or a screen locked before the window is first drawn would count as seen
        let screen = NSScreen.main ?? NSScreen.screens.first
        panel = OverlayPanel(contentRect: screen?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.acceptsMouseMovedEvents = true
        panel.ignoresMouseEvents = true

        let host = OverlayHost(rootView: OverlayView(model: model, store: store, assistant: assistant, talk: talk,
                                                     onDrag: { [weak self] in self?.dragged(ended: $0) },
                                                     onResize: { [weak self] in self?.resized(ended: $0) }))
        host.sizingOptions = []
        panel.contentView = host

        restorePosition(default: screen)
        panel.orderFrontRegardless()
        followFrontApp()
        started = Date()
        installMenus()
        installMonitors()
        installHotKey()
        observeOpen()
        // The connection is made now and stays on, so the first answer doesn't wait for it.
        // Until the user picks something in Settings, use Claude Code when it is on this Mac: it needs no key.
        if UserDefaults.standard.object(forKey: "connection") == nil,
           !KeyVault.hasKey(.claude), !KeyVault.hasKey(.openAI),
           CloudAgent.claude.path != nil {
            UserDefaults.standard.set("cli", forKey: "connection")
            choice = Engine.choice
        }
        // With nothing else set up, Apple's model on this Mac can at least do the quick things.
        if UserDefaults.standard.object(forKey: "connection") == nil, !Provider.allCases.contains(where: \.isConnected), AppleBrain.available {
            UserDefaults.standard.set("apple", forKey: "connection")
            choice = Engine.choice
        }
        assistant.start()
        Timers.shared.start()
        // After an update macOS may no longer accept the old permission. Say so once, not in the middle of a task.
        if Permissions.shared.stale(.control), UserDefaults.standard.string(forKey: "saidStale") != Updater.shared.current {
            UserDefaults.standard.set(Updater.shared.current, forKey: "saidStale")
            model.open(settings: true)
            SettingsPage.current = .permissions
        }
        _ = talk  // Also gets speech recognition ready.
        GameSight.warmReading()
        observeBusy()
        observeCall()
        Sounds.shared.onRule = { [weak self] rule in
            guard let self, !assistant.busy, assistant.confirm == nil else { return nil }
            if case .words(let words) = rule.action { assistant.send(words); return nil }
            return await hands.sounded(rule)
        }
        // Places in MacHands count from the top of the main screen, like everything there.
        hands.covers = { [weak self] p in
            guard let self, let top = NSScreen.screens.first?.frame.maxY else { return false }
            return model.isInteractive(local(CGPoint(x: p.x, y: top - p.y)))
        }
        hands.lookAtPointer = { [weak self] in self?.trackMouse() }
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingsChanged() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
    }

    /// The screen is only followed while a task is running.
    private func observeBusy() {
        withObservationTracking { hands.setActive(assistant.busy) } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.observeBusy() } }
        }
    }

    /// Bubble's pointer stays out for the whole call.
    private func observeCall() {
        withObservationTracking { hands.inCall(model.listening) } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.observeCall() } }
        }
    }

    private func settingsChanged() {
        guard Engine.choice != choice else { return }
        choice = Engine.choice
        assistant.reconnect()
    }

    /// Quits at once. Claude's process ends by itself when Bubble's end of the connection closes.
    func applicationWillTerminate(_ note: Notification) {
        assistant.stop()
        store.flush()
        AgentCursor.shared.hide(now: true)
    }

    // MARK: Dock

    /// Bubble has a Dock icon like any app, but it works beside the app in use and never takes its place:
    /// what it reads and clicks is always the app in front.
    private func followFrontApp() {
        previous = hands.front().flatMap { NSRunningApplication(processIdentifier: $0.pid) }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                          object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != getpid() else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                let same = self.previous?.processIdentifier == app.processIdentifier
                self.previous = app
                // Switching to another app folds the window away. Not while Bubble works (it opens apps itself),
                // not in Settings (signing in goes through the browser), and not for the app Bubble just handed the front back to.
                if self.model.isOpen, !self.model.showSettings, !same, self.idle,
                   self.shownAt.timeIntervalSinceNow < -1 { self.model.close() }
            }
        }
    }

    /// The Dock icon, or Bubble picked with Command Tab.
    func applicationDidBecomeActive(_ note: Notification) {
        if let app = previous, !app.isTerminated {
            NSApp.yieldActivation(to: app)
            app.activate(from: .current)
        }
        // Starting, also after an update, only shows the bubble.
        if started.timeIntervalSinceNow < -2 { showFromDock() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showFromDock()
        return false
    }

    private func showFromDock() {
        guard foldedAt.timeIntervalSinceNow < -0.7 else { return }
        // Bubble gives the front back to the app the user came from, so macOS offers Bubble again as the next app to
        // switch to. Switching away with Command Tab therefore arrives here: with the window open and idle, it closes.
        if model.isOpen, !model.showSettings, idle, shownAt.timeIntervalSinceNow < -0.7 {
            foldedAt = Date()
            model.close()
            return
        }
        shownAt = Date()
        if model.isOpen { takeKeyboard() } else { model.open() }
    }

    /// Nothing is being worked on or asked, so the window may fold away by itself. Listening for the wake word counts as idle.
    private var idle: Bool { [.ready, .paused, .listening].contains(model.status) }

    /// Saturn for the menu bar: one colour, which macOS turns light or dark to suit the bar.
    private static func saturnMark() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            let tilt = CGFloat(25 * Double.pi / 180), rx: CGFloat = 8, ry: CGFloat = 2.9
            func onRing(_ a: CGFloat) -> CGPoint {
                let x = rx * cos(a), y = ry * sin(a)
                return CGPoint(x: 9 + x * cos(tilt) - y * sin(tilt), y: 9 + x * sin(tilt) + y * cos(tilt))
            }
            func half(_ from: CGFloat) -> CGPath {
                let path = CGMutablePath()
                for i in 0...32 {
                    let at = onRing(from + CGFloat(i) / 32 * .pi)
                    if i == 0 { path.move(to: at) } else { path.addLine(to: at) }
                }
                return path
            }
            func circle(_ at: CGPoint, _ r: CGFloat) -> CGRect { CGRect(x: at.x - r, y: at.y - r, width: r * 2, height: r * 2) }
            c.setLineCap(.round)
            c.setStrokeColor(.black)
            c.setFillColor(.black)
            // The far half of the ring, then the ball over it with a little air between them.
            c.addPath(half(0)); c.setLineWidth(1.3); c.strokePath()
            c.setBlendMode(.clear)
            c.fillEllipse(in: circle(CGPoint(x: 9, y: 9), 5.6))
            c.setBlendMode(.normal)
            c.fillEllipse(in: circle(CGPoint(x: 9, y: 9), 4.6))
            // The near half crosses the ball.
            c.setBlendMode(.clear)
            c.addPath(half(.pi)); c.setLineWidth(3.1); c.setLineCap(.butt); c.strokePath()
            c.setBlendMode(.normal)
            c.addPath(half(.pi)); c.setLineWidth(1.3); c.setLineCap(.round); c.strokePath()
            // The being on the ring's upper right, with its two eyes.
            let dot = onRing(0.5)
            c.setBlendMode(.clear)
            c.fillEllipse(in: circle(dot, 3.4))
            c.setBlendMode(.normal)
            c.fillEllipse(in: circle(dot, 2.6))
            c.setBlendMode(.clear)
            for x in [-1.0, 1.0] { c.fill(CGRect(x: dot.x + x * 0.9 - 0.4, y: dot.y - 0.8, width: 0.8, height: 1.9)) }
            c.setBlendMode(.normal)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Bubble"
        return image
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        add("New Chat", #selector(newChat), to: menu)
        add("Settings…", #selector(openSettings), to: menu)
        return menu
    }

    @objc func newChat() {
        store.newChat()
        model.showSettings = false
        if !model.isOpen { model.open() }
    }

    // MARK: Position

    private func use(_ screen: NSScreen) {
        displayID = Self.id(of: screen)
        panel.setFrame(screen.frame, display: true)
        model.screenSize = screen.frame.size
        model.topInset = max(screen.safeAreaInsets.top, screen.frame.maxY - screen.visibleFrame.maxY)
        model.dock = NSEdgeInsets(top: 0, left: max(0, screen.visibleFrame.minX - screen.frame.minX),
                                  bottom: max(0, screen.visibleFrame.minY - screen.frame.minY),
                                  right: max(0, screen.frame.maxX - screen.visibleFrame.maxX))
    }

    private static func id(of screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    private func local(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x - panel.frame.minX, y: panel.frame.maxY - p.y)
    }

    /// Bubble's own pointer comes off Saturn's ring, wherever the logo is right now: above the pill, or small in the
    /// window's corner. Global, measured from the top left.
    private func updatePointerHome() {
        AgentCursor.shared.home = { [weak self] in
            guard let self, let top = NSScreen.screens.first?.frame.maxY else { return nil }
            let at = model.isOpen ? CGPoint(x: model.openOrigin.x + 32, y: model.openOrigin.y + 32) : model.anchor
            return AgentCursor.Home(middle: CGPoint(x: panel.frame.minX + at.x, y: top - panel.frame.maxY + at.y),
                                    unit: model.isOpen ? 0.5 : model.scale)
        }
    }

    private func restorePosition(default screen: NSScreen?) {
        if let saved = UserDefaults.standard.string(forKey: "position") {
            let p = NSPointFromString(saved)
            if let s = NSScreen.screens.first(where: { $0.frame.contains(p) }) {
                use(s)
                model.anchor = model.clampAnchor(local(p))
                return
            }
        }
        guard let screen else { return }  // No display yet; screensChanged() places it later.
        use(screen)
        model.anchor = model.clampAnchor(CGPoint(x: screen.frame.width / 2, y: 0))
    }

    private func screensChanged() {
        // Every display can vanish for a moment, for example when the lid closes.
        guard let screen = NSScreen.screens.first(where: { Self.id(of: $0) == displayID })
                ?? NSScreen.main ?? NSScreen.screens.first else { return }
        guard displayID != nil else { restorePosition(default: screen); return }
        use(screen)
        model.anchor = model.clampAnchor(model.anchor)
        model.openOrigin = model.clampOpen(model.openOrigin)
        trackMouse()
    }

    private func dragged(ended: Bool) {
        let mouse = NSEvent.mouseLocation
        if grab == nil {
            // Ignore what a gesture sends after the drag was already finished by trackMouse().
            guard !ended, !model.isOpen, NSEvent.pressedMouseButtons & 1 != 0 else { return }
            let m = local(mouse)
            grab = CGPoint(x: model.anchor.x - m.x, y: model.anchor.y - m.y)
            withAnimation(.pop) { model.dragging = true }
        }
        if let s = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }), s.frame != panel.frame { use(s) }
        let m = local(mouse)
        let target = CGPoint(x: m.x + grab!.x, y: m.y + grab!.y)
        guard ended else { model.anchor = target; return }
        grab = nil
        withAnimation(.pop) {
            model.dragging = false
            model.anchor = model.clampAnchor(target)
        }
        savePosition()
        trackMouse()
    }

    /// The pill's corner follows the mouse. The top of the character stays where it is, so everything grows down
    /// and to both sides.
    private func resized(ended: Bool) {
        let mouse = local(NSEvent.mouseLocation)
        if sizeGrab == nil {
            guard !ended, !model.isOpen, !model.dragging, NSEvent.pressedMouseButtons & 1 != 0 else { return }
            let top = CGPoint(x: model.anchor.x, y: model.anchor.y - model.logoSize / 2)
            sizeGrab = (model.scale, top, CGPoint(x: mouse.x - top.x, y: mouse.y - top.y))
            model.sizing = true
        }
        guard let from = sizeGrab else { return }
        if !model.isOpen {
            model.setScale(SizeRules.scale(from.scale, from: from.mouse,
                                           to: CGPoint(x: mouse.x - from.top.x, y: mouse.y - from.top.y)))
            model.anchor = model.clampAnchor(CGPoint(x: from.top.x, y: from.top.y + model.logoSize / 2))
        }
        guard ended else { return }
        sizeGrab = nil
        model.sizing = false
        model.saveScale()
        // A bubble that was never moved keeps its place at the top of the main screen.
        if UserDefaults.standard.string(forKey: "position") != nil { savePosition() }
        trackMouse()
    }

    private func savePosition() {
        let global = CGPoint(x: panel.frame.minX + model.anchor.x, y: panel.frame.maxY - model.anchor.y)
        UserDefaults.standard.set(NSStringFromPoint(global), forKey: "position")
    }

    // MARK: Mouse and keys

    private func installMonitors() {
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseUp, .rightMouseUp]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: moves, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.trackMouse() }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: moves, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.trackMouse() }
            return e
        }) { monitors.append(m) }
        // A click anywhere else, such as on another app, folds the window back into the bubble.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] e in
            let own = e.cgEvent?.getIntegerValueField(.eventSourceUserData) == MacHands.magic
            MainActor.assumeIsolated { self?.clickedElsewhere(NSEvent.mouseLocation, byBubble: own) }
        }) { monitors.append(m) }
        // So that nothing Bubble does takes the keyboard away in the middle of a word.
        Typing.shared.here = { [weak self] in self?.panel.isKeyWindow ?? false }
        Typing.shared.held = { NSEvent.pressedMouseButtons != 0 }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            // Shift and Option with Enter make a new line.
            let enter = [UInt16(kVK_Return), UInt16(kVK_ANSI_KeypadEnter)].contains(e.keyCode) && e.modifierFlags.isDisjoint(with: [.shift, .option])
            let sent = enter || e.keyCode == UInt16(kVK_Escape), window = e.windowNumber
            MainActor.assumeIsolated {
                guard let self, window == self.panel.windowNumber else { return }
                // In Japanese or Chinese, Enter and Escape first belong to the half-typed word.
                Typing.shared.key(sent: sent && (self.panel.firstResponder as? NSTextView)?.hasMarkedText() != true)
            }
            return e
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            guard e.keyCode == UInt16(kVK_Escape) else { return e }
            let window = e.windowNumber
            let handled = MainActor.assumeIsolated { self?.escape(inWindow: window) ?? false }
            return handled ? nil : e
        }) { monitors.append(m) }
    }

    /// Returns false when Escape should carry on to whatever has the keyboard.
    private func escape(inWindow number: Int) -> Bool {
        guard model.isOpen, number == panel.windowNumber else { return false }
        // Escape first cancels half-typed input, such as Japanese or Chinese.
        if (panel.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        if let hook = model.escapeHook { hook() }
        else if model.showSettings { withAnimation(.morph) { model.showSettings = false } }
        else { model.close() }
        return true
    }

    /// Only the bubble or window catches the mouse; the rest of the screen stays clickable.
    func clickedElsewhere(_ point: NSPoint, byBubble: Bool) {
        guard model.isOpen, !byBubble, !model.isOnWindow(local(point)), !isTypingHelp(point) else { return }
        foldedAt = Date()
        model.close()
    }

    /// The emoji picker and the word list for Japanese or Chinese belong to other processes, but a click there
    /// is part of typing in Bubble.
    private func isTypingHelp(_ point: NSPoint) -> Bool {
        if (panel.firstResponder as? NSTextView)?.hasMarkedText() == true { return true }
        let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
        guard number > 0, let window = (CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(number))
                                        as? [[String: Any]])?.first else { return false }
        let app = (window[kCGWindowOwnerPID as String] as? pid_t).flatMap(NSRunningApplication.init(processIdentifier:))
        let owner = "\(app?.bundleIdentifier ?? "") \(window[kCGWindowOwnerName as String] as? String ?? "")".lowercased()
        return ["inputmethod", "textinput", "characterp", "emoji"].contains { owner.contains($0) }
    }

    private func trackMouse() {
        if !model.dragging { updatePointerHome() }
        let mouse = local(NSEvent.mouseLocation)
        model.pointer = !model.isOpen && !model.dragging && model.isOnBubble(mouse) ? mouse : nil
        // A cancelled gesture never reports its end; without this the whole screen would stay blocked.
        if model.dragging && NSEvent.pressedMouseButtons & 1 == 0 { dragged(ended: true); return }
        if model.sizing && NSEvent.pressedMouseButtons & 1 == 0 { resized(ended: true); return }
        // Change nothing in the middle of a press, ours or another app's.
        guard NSEvent.pressedMouseButtons == 0 else { return }
        let inside = model.isInteractive(mouse)
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
        let hover = (!model.isOpen && model.isOnBubble(mouse)) || model.dragging || model.sizing
        if hover != model.hovering { withAnimation(.pop) { model.hovering = hover } }
    }

    private func installHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            MainActor.assumeIsolated { (NSApp.delegate as? AppDelegate)?.toggle() }
            return noErr
        }, 1, &spec, nil, nil)
        let status = RegisterEventHotKey(UInt32(kVK_Space), UInt32(controlKey | optionKey),
                                         EventHotKeyID(signature: 0x42554242, id: 1),
                                         GetApplicationEventTarget(), 0, &hotKey)
        if status != noErr { NSLog("Bubble: shortcut unavailable (\(status))") }
    }

    /// Give the window the keyboard when it opens, and hand it back when it closes.
    private func observeOpen() {
        withObservationTracking { _ = model.isOpen } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.model.isOpen { self.takeKeyboard() } else { self.returnKeyboard() }
                    self.trackMouse()
                    self.observeOpen()
                }
            }
        }
    }

    private func takeKeyboard() {
        panel.wantsKeyboard = true
        panel.makeKeyAndOrderFront(nil)
    }

    /// Ordering out the key panel is what returns the keyboard to the app in front. An invisible
    /// stand-in does that, so the bubble itself never leaves the screen and can't flicker.
    private func returnKeyboard() {
        panel.wantsKeyboard = false
        guard panel.isKeyWindow else { return }
        let standIn = OverlayPanel(contentRect: CGRect(x: panel.frame.minX, y: panel.frame.minY, width: 1, height: 1),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        standIn.isReleasedWhenClosed = false
        standIn.alphaValue = 0
        standIn.ignoresMouseEvents = true
        standIn.collectionBehavior = panel.collectionBehavior
        standIn.wantsKeyboard = true
        standIn.makeKeyAndOrderFront(nil)
        standIn.orderOut(nil)
    }

    // MARK: Menus

    private func installMenus() {
        // Needed so copy, paste and undo work in the text boxes.
        let main = NSMenu(), editItem = NSMenuItem(), edit = NSMenu(title: "Edit")
        for (title, action, key) in [("Undo", "undo:", "z"), ("Redo", "redo:", "Z"), ("Cut", "cut:", "x"),
                                     ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(NSMenuItem(title: title, action: Selector(action), keyEquivalent: key))
        }
        editItem.submenu = edit
        let appItem = NSMenuItem(), appMenu = NSMenu()
        add("New Chat", #selector(newChat), to: appMenu)
        add("Settings…", #selector(openSettings), to: appMenu)
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Quit Bubble", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu
        main.addItem(appItem)
        main.addItem(editItem)
        NSApp.mainMenu = main

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = Self.saturnMark()
        let menu = NSMenu()
        add("Show or Hide Window", #selector(toggle), to: menu)
        add("Settings…", #selector(openSettings), to: menu)
        let looks = NSMenu()
        for s in Status.allCases { add(s.rawValue, #selector(preview(_:)), to: looks) }
        let looksItem = NSMenuItem(title: "Preview a Look", action: nil, keyEquivalent: "")
        looksItem.submenu = looks
        menu.addItem(looksItem)
        add("Move to Top Centre", #selector(recentre), to: menu)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Bubble", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    private func add(_ title: String, _ action: Selector, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }

    @objc func toggle() {
        if model.isOpen { model.close() } else { model.open(); talk.openedByHand() }
    }
    @objc func openSettings() {
        let wasOpen = model.isOpen
        model.open(settings: true)
        if wasOpen { takeKeyboard() }
    }
    @objc func preview(_ sender: NSMenuItem) { model.setStatus(Status(rawValue: sender.title) ?? .ready) }
    @objc func recentre() {
        withAnimation(.morph) { model.anchor = model.clampAnchor(CGPoint(x: model.screenSize.width / 2, y: 0)) }
        UserDefaults.standard.removeObject(forKey: "position")
        trackMouse()
    }
}

/// A second copy would draw a second bubble and overwrite the first one's chats.
/// The lock goes away by itself when the app quits or crashes.
func anotherCopyIsRunning() -> Bool {
    let dir = URL.applicationSupportDirectory.appending(path: "Bubble")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let lock = open(dir.appending(path: "lock").path(percentEncoded: false), O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    return lock >= 0 && flock(lock, LOCK_EX | LOCK_NB) != 0 && errno == EWOULDBLOCK
}

// The helper that Cloud AIs start: it must never open a window.
ToolBridge.runIfAsked()
if anotherCopyIsRunning() { exit(0) }

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
}
