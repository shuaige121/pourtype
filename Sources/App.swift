import AppKit
import SwiftUI
#if !APPSTORE
import WebKit
#endif
import Carbon

// Menu-bar app. cmd-shift-V types the clipboard behind a veil that holds the keyboard and
// mouse; cmd-shift-C reads the text in a dragged box; both land in a local history.
// The Mac App Store edition has no typing (Edition.swift): cmd-shift-C and the history only.

@main
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static func main() {
        if CommandLine.arguments.contains("--probe") { Probe.run() }
        if CommandLine.arguments.contains("--hud-check") { HudCheck.run() }   // the typing HUD; reports its absence in the App Store edition
        if let i = CommandLine.arguments.firstIndex(of: "--render-ui"), i + 1 < CommandLine.arguments.count {
            UIRender.run(dir: CommandLine.arguments[i + 1])
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    private var status: NSStatusItem!
    private var historyWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var welcomeWindow: NSWindow?
    private let settings = SettingsModel()
    private var picker: RegionPicker?
    private var grabbing = false             // from the box being drawn until its text is on the clipboard
    #if APPSTORE
    private var busy: Bool { picker != nil }
    private var plainRunning: Bool { false }
    #else
    private var plain: PlainSession?         // the fallback typing (Secure Input), no veil
    private var busy: Bool { TypeSessionTracker.running || plain != nil || picker != nil }
    private var plainRunning: Bool { plain != nil }
    #endif

    func applicationDidFinishLaunching(_ n: Notification) {
        // never shown (accessory app); gives the windows ⌘C, ⌘V, ⌘W, ⌘Q… Also under the unit tests, which check it.
        MainMenu.install(settingsTarget: self, settingsAction: #selector(settingsAction))
        // hosted unit tests: no status item, no hotkeys, no windows
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let icon = NSImage(named: "MenuBarIcon") ?? NSImage(systemSymbolName: "character.cursor.ibeam", accessibilityDescription: nil)
        icon?.isTemplate = true
        status.button?.image = icon
        let menu = NSMenu()
        menu.delegate = self
        status.menu = menu

        registerHotkeys()
        // the retention period applies while the app runs, not only at launch and on add
        HistoryStore.shared.keepPruning()
        // the first grab would otherwise wait for Vision to load its models; nothing to warm without the permission
        if Permissions.screenRecording { Grabber.warmUp() }
        NotificationCenter.default.addObserver(forName: Shortcuts.changed, object: nil, queue: .main) { [weak self] _ in
            self?.registerHotkeys()
        }
        NotificationCenter.default.addObserver(forName: Shortcuts.recording, object: nil, queue: .main) { _ in
            HotKeys.shared.unregisterAll()
        }

        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:_:)),
                                                     forEventClass: AEEventClass(kInternetEventClass),
                                                     andEventID: AEEventID(kAEGetURL))
        // first run (or a run interrupted by "Quit & Reopen" while granting): the guide
        #if APPSTORE
        if !UserDefaults.standard.bool(forKey: "onboarding.done") { openWelcome() }
        #else
        if !UserDefaults.standard.bool(forKey: "onboarding.done") || !Permissions.accessibility { openWelcome() }
        #endif
        if !settings.typeHotkeyOK || !settings.grabHotkeyOK {
            Toast.shared.show(L.t("快捷键被别的 App 占用，可在设置里更换，或从菜单栏使用", "A shortcut is taken by another app: change it in Settings, or use the menu bar"),
                              seconds: 4, warn: true)
        }
    }

    /// The edition's shortcuts (Edition.shortcuts), in its order; one it has not got stays "OK".
    private func registerHotkeys() {
        let hk = HotKeys.shared
        hk.unregisterAll()
        var ok: [Action: Bool] = [:]
        for a in Edition.current.shortcuts {
            let sc = Shortcuts.get(a)
            ok[a] = hk.register(a.hotKeyID, key: sc.keyCode, modifiers: sc.modifiers) { [weak self] in self?.perform(a) }
        }
        settings.typeHotkeyOK = ok[.type] ?? true
        settings.grabHotkeyOK = ok[.grab] ?? true
        settings.slowHotkeyOK = ok[.slow] ?? true
        #if !APPSTORE
        hk.register(4, key: 47, modifiers: controlKey | optionKey | cmdKey) { [weak self] in self?.stopPlain() }
        #endif
    }

    private func perform(_ a: Action) {
        switch a {
        case .grab: grab()
        #if APPSTORE
        case .type, .slow: break                 // not registered in this edition
        #else
        case .type: typeClipboard(mode: "normal")
        case .slow: typeClipboard(mode: "slow")
        #endif
        }
    }

    // MARK: menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func item(_ title: String, _ key: String, _ mods: NSEvent.ModifierFlags, _ action: Selector, _ symbol: String) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = self
            i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(i)
        }
        for entry in Edition.current.statusMenu(plainRunning: plainRunning) {
            switch entry {
            #if APPSTORE
            case .stopTyping, .typeClipboard: break   // never listed in this edition
            #else
            case .stopTyping:
                item(L.t("停止输入", "Stop Typing"), ".", [.control, .option, .command], #selector(stopPlainAction), "stop.circle")
            case .typeClipboard:
                let t = Shortcuts.get(.type)
                item(L.t("打出剪贴板", "Type Clipboard"), t.key.count == 1 ? t.key.lowercased() : "", t.menuModifiers, #selector(typeAction), "keyboard")
            #endif
            case .grab:
                let g = Shortcuts.get(.grab)
                item(L.t("截图识字", "Grab Text"), g.key.count == 1 ? g.key.lowercased() : "", g.menuModifiers, #selector(grabAction), "text.viewfinder")
            case .history: item(L.t("历史记录…", "History…"), "", [], #selector(historyAction), "clock.arrow.circlepath")
            case .settings: item(L.t("设置…", "Settings…"), ",", [.command], #selector(settingsAction), "gearshape")
            case .welcome: item(L.t("使用指南…", "Getting Started…"), "", [], #selector(welcomeAction), "questionmark.circle")
            case .separator: menu.addItem(.separator())
            case .quit:
                let quit = NSMenuItem(title: L.t("退出", "Quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
                menu.addItem(quit)
            }
        }
    }

    #if !APPSTORE
    @objc private func typeAction() { afterMenuCloses { self.typeClipboard(mode: "normal") } }
    @objc private func stopPlainAction() { stopPlain() }
    #endif
    @objc private func grabAction() { afterMenuCloses { self.grab() } }
    @objc private func historyAction() { openHistory() }
    @objc private func settingsAction() { openSettings() }
    @objc private func welcomeAction() { openWelcome() }

    /// The menu was in front; give the previous app its focus back before typing into it.
    private func afterMenuCloses(_ f: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: f)
    }

    // pourtype://type, pourtype://type-slow, pourtype://grab, pourtype://history (automation, tests)
    @objc private func handleURL(_ e: NSAppleEventDescriptor, _ r: NSAppleEventDescriptor) {
        guard let s = e.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let u = URL(string: s) else { return }
        #if APPSTORE
        let command = LinkCommand.parse(u, typingAllowed: false)
        #else
        let command = LinkCommand.parse(u, typingAllowed: Prefs.linkTyping)
        #endif
        switch command {
        #if APPSTORE
        case .type, .typeRefused: break           // parse() returns neither in this edition
        #else
        case .type(let mode): typeClipboard(mode: mode)
        case .typeRefused:
            Toast.shared.show(L.t("已忽略一个要求打字的链接（可在「设置 › 通用」里允许）", "Ignored a link that asked Pourtype to type (Settings › General can allow it)"),
                              seconds: 3, warn: true)
        #endif
        case .grab: grab()
        case .history: openHistory()
        case .settings: openSettings()
        case .welcome: openWelcome()
        case .status: writeStatus()
        case nil: break
        }
    }

    /// pourtype://status -> Application Support/<bundle id>/status.json (for scripts and tests).
    private func writeStatus() {
        #if APPSTORE
        let d: [String: Any] = ["screenRecording": Permissions.screenRecording, "grabHotkey": settings.grabHotkeyOK,
                                "pid": Int(getpid()), "time": ISO8601DateFormatter().string(from: Date())]
        #else
        let d: [String: Any] = ["accessibility": Permissions.accessibility, "screenRecording": Permissions.screenRecording,
                                "typeHotkey": settings.typeHotkeyOK, "grabHotkey": settings.grabHotkeyOK,
                                "slowHotkey": settings.slowHotkeyOK, "pid": Int(getpid()),
                                "time": ISO8601DateFormatter().string(from: Date())]
        #endif
        let dir = HistoryStore.shared.dir.deletingLastPathComponent()
        try? json(d).data(using: .utf8)?.write(to: dir.appendingPathComponent("status.json"), options: .atomic)
    }

    // MARK: typing (not in the Mac App Store edition)

    #if !APPSTORE
    func typeClipboard(mode: String) {
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        type(text, mode: mode)
    }

    func type(_ text: String, mode: String, replace: Bool = false) {
        guard !busy else { Toast.shared.show(L.t("正在输入中", "Already typing"), warn: true); return }
        // "Type at my own pace": the learned profile sets the timing; otherwise the fixed pace of this mode
        let own = OwnPace.forRun(mode: mode, enabled: Prefs.ownPace, store: .shared)
        let pace = own?.start ?? Prefs.pace(mode)
        // the guide's practice box is ours: typing into ourselves is allowed only there
        let practicing = welcomeWindow?.isKeyWindow == true
        let started = TypeSession.start(text: text, pace: pace, replace: replace, lang: L.lang, allowSelf: practicing, own: own) { [weak self] r in
            TypeSessionTracker.running = false
            self?.finished(r, text: text, mode: mode, start: pace, savePace: own == nil)
        }
        switch started {
        case .success:
            TypeSessionTracker.running = true
        case .failure(.noTap):
            typePlain(text, pace: pace, own: own, allowSelf: practicing,
                      notice: L.t("无法锁定键鼠，改为直接输入；Esc 或 ⌃⌥⌘. 停止", "Cannot hold the keyboard; typing without it. Esc or ⌃⌥⌘. stops"))
        case .failure(.secureInput(let holder)):
            typePlain(text, pace: pace, own: own, allowSelf: practicing,
                      notice: L.f("安全输入中（%1$@），不锁键鼠直接输入；Esc 或 ⌃⌥⌘. 停止",
                                  "Secure Input is on (%1$@): typing without holding input. Esc or ⌃⌥⌘. stops", holder))
        case .failure(let e):
            startFailed(e)
        }
    }

    private func startFailed(_ e: TypeStartError) {
        switch e {
        case .empty:
            Toast.shared.show(L.t("剪贴板里没有文字", "The clipboard has no text"), symbol: "doc.on.clipboard")
        case .busy:
            Toast.shared.show(L.t("正在输入中", "Already typing"), warn: true)
        case .untrusted:
            Toast.shared.show(L.t("需要「辅助功能」权限才能打字", "Typing needs the Accessibility permission"), seconds: 3, warn: true)
            openSettings()
        case .noTarget:
            Toast.shared.show(L.t("先点一下要输入的地方", "Click into the field to type into first"), warn: true)
        case .noTap, .secureInput:
            break                                    // the caller types without the hold instead
        }
    }

    private func stopReason(_ r: String) -> String {
        let why: [String: String] = ["esc": "Esc", "focus": L.t("焦点变了", "focus moved"), "display": L.t("显示器有变化", "displays changed"),
                                     "secure_input": L.t("进入了安全输入", "Secure Input turned on"), "tap_disabled": L.t("系统停用了拦截", "the system stopped the hold"),
                                     "timeout": L.t("超时", "time limit"), "untrusted": L.t("权限被收回", "permission revoked"),
                                     "keys_held": L.t("按键没有松开", "keys were held down")]
        return why[r] ?? r
    }

    /// savePace: false for a run at the user's own pace, whose speed and rhythm are not the fixed defaults.
    private func finished(_ r: TypeResult, text: String, mode: String, start: Pace, savePace: Bool) {
        if savePace, r.pace != start { Prefs.setPace(mode, r.pace) }
        if r.finished {
            Toast.shared.show(L.f("已输入 %1$@ 字 · %2$@ 秒", "Typed %1$@ characters in %2$@ s", "\(r.typed)", String(format: "%.1f", r.seconds)),
                              symbol: "checkmark.circle")
        } else {
            Toast.shared.show(L.f("停在 %1$@/%2$@（%3$@）", "Stopped at %1$@/%2$@ (%3$@)", "\(r.typed)", "\(r.total)", stopReason(r.reason)),
                              seconds: 2.6, warn: r.reason != "esc")
        }
        if r.typed > 0 {
            HistoryStore.shared.add(HistoryItem(kind: .typed, text: text, app: r.app,
                                                outcome: r.finished ? nil : "\(r.reason) \(r.typed)/\(r.total)"))
        }
    }

    /// Secure Input (a password field) hides the keyboard from every tap, so it cannot be held: type without
    /// the veil, with the protections that need no tap (PlainSession). Esc, the menu and ctrl-alt-cmd-. stop
    /// it. Not kept in the history (it is mostly passwords).
    private func typePlain(_ text: String, pace: Pace, own: OwnPace?, allowSelf: Bool, notice: String) {
        let started = PlainSession.start(text: text, pace: pace, own: own, allowSelf: allowSelf, env: .system) { [weak self] r in
            self?.plain = nil
            self?.plainFinished(r)
        }
        switch started {
        case .success(let s):
            plain = s
            Toast.shared.show(notice, seconds: 3, warn: true)
        case .failure(let e):
            startFailed(e)
        }
    }

    private func plainFinished(_ r: TypeResult) {
        if r.finished {
            Toast.shared.show(L.f("已输入 %1$@ 字 · %2$@ 秒", "Typed %1$@ characters in %2$@ s", "\(r.typed)", String(format: "%.1f", r.seconds)),
                              symbol: "checkmark.circle")
        } else if r.reason == "stop" {
            Toast.shared.show(L.f("停在 %1$@/%2$@", "Stopped at %1$@/%2$@", "\(r.typed)", "\(r.total)"), symbol: "stop.circle")
        } else {
            Toast.shared.show(L.f("停在 %1$@/%2$@（%3$@）", "Stopped at %1$@/%2$@ (%3$@)", "\(r.typed)", "\(r.total)", stopReason(r.reason)),
                              seconds: 2.6, warn: r.reason != "esc")
        }
    }

    private func stopPlain() {
        plain?.stop("stop")
    }
    #endif

    // MARK: grabbing

    func grab() {
        guard !busy else { return }
        guard Permissions.screenRecording else {
            Permissions.requestScreenRecording()
            Toast.shared.show(L.t("需要「屏幕录制」权限才能截图识字", "Grab Text needs the Screen Recording permission"), seconds: 3, warn: true)
            openSettings()
            return
        }
        // one grab at a time, so two results cannot reach the clipboard out of order
        guard !grabbing else { return recognising() }
        let front = NSWorkspace.shared.frontmostApplication?.localizedName
        let p = RegionPicker()
        picker = p
        p.pick { [weak self] rect in
            self?.picker = nil
            guard let self, let rect else { return }
            self.grabbing = true
            Task { @MainActor in
                do {
                    // let the picker's windows leave the screen before the capture
                    try await Task.sleep(nanoseconds: 120_000_000)
                    let img = try await Grabber.capture(rect)
                    // shown after the capture, so it is never in the picture
                    self.recognising()
                    Grabber.read(img, asciiPunct: Prefs.asciiPunct, thumbnail: Prefs.historyEnabled && Prefs.keepScreenshots) { r in
                        self.grabbing = false
                        switch r {
                        case .success(let reading): self.grabbed(reading, front: front)
                        case .failure(let error): self.grabFailed(error)
                        }
                    }
                } catch {
                    self.grabbing = false
                    self.grabFailed(error)
                }
            }
        }
    }

    private func recognising() {
        Toast.shared.show(L.t("正在识别…", "Recognising…"), symbol: "text.viewfinder", seconds: 60)
    }

    private func grabbed(_ r: Grabber.Reading, front: String?) {
        let text = r.text
        guard !text.isEmpty else {
            Toast.shared.show(L.t("这块区域里没有找到文字", "No text found there"), symbol: "text.viewfinder")
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        HistoryStore.shared.add(HistoryItem(kind: .grab, text: text, app: front), png: r.png)
        let lines = text.components(separatedBy: "\n").count
        Toast.shared.show(L.f("已复制 %1$@ 字 · %2$@ 行", "Copied %1$@ characters, %2$@ lines", "\(text.count)", "\(lines)"),
                          symbol: "text.viewfinder")
    }

    private func grabFailed(_ error: Error) {
        Toast.shared.show(L.f("截图识字失败：%1$@", "Grab failed: %1$@", error.localizedDescription), seconds: 3, warn: true)
    }

    // MARK: windows

    func openHistory() {
        HistoryStore.shared.prune()
        if historyWindow == nil {
            #if APPSTORE
            let view = HistoryView(store: .shared)
            #else
            let view = HistoryView(store: .shared) { [weak self] text in self?.typeFromHistory(text) }
            #endif
            let w = NSWindow(contentViewController: NSHostingController(rootView: view))
            w.title = L.t("历史记录", "History")
            w.setContentSize(NSSize(width: 820, height: 520))
            w.isReleasedWhenClosed = false
            w.center()
            historyWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        historyWindow?.makeKeyAndOrderFront(nil)
    }

    #if !APPSTORE
    /// Hide our window so the app the user was in comes back, then type into it.
    private func typeFromHistory(_ text: String) {
        historyWindow?.orderOut(nil)
        NSApp.hide(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.type(text, mode: "normal") }
    }
    #endif

    func openWelcome() {
        if welcomeWindow == nil {
            let model = OnboardingModel()
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 540),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.contentViewController = NSHostingController(rootView: OnboardingView(model: model))
            model.onFinish = { [weak self, weak w] in
                w?.close()
                self?.welcomeWindow = nil
                Toast.shared.show(L.t("Pourtype 在菜单栏里，随时可用", "Pourtype is in the menu bar, ready"), symbol: "checkmark.circle")
            }
            w.center()
            welcomeWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        welcomeWindow?.makeKeyAndOrderFront(nil)
    }

    func openSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: settings)))
            w.title = L.t("设置", "Settings")
            w.styleMask.remove(.resizable)
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        settings.refresh()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}

#if !APPSTORE
enum TypeSessionTracker { static var running = false }
#endif

/// What a pourtype:// link asks for. Any app or web page can open one, so a link that would type the
/// clipboard into the front app is refused unless the user allowed it (Prefs.linkTyping). The others type
/// nothing: they open a window of ours, start a grab the user still has to drag, or write the status file.
enum LinkCommand: Equatable {
    case type(mode: String), typeRefused, grab, history, settings, welcome, status

    /// An edition without typing does not know the typing links: they do nothing there, not even a toast.
    static func parse(_ url: URL, typingAllowed: Bool, edition: Edition = .current) -> LinkCommand? {
        if !edition.types, url.host == "type" || url.host == "type-slow" { return nil }
        switch url.host {
        case "type": return typingAllowed ? .type(mode: "normal") : .typeRefused
        case "type-slow": return typingAllowed ? .type(mode: "slow") : .typeRefused
        case "grab": return .grab
        case "history": return .history
        case "settings": return .settings
        case "welcome": return .welcome
        case "status": return .status
        default: return nil
        }
    }
}

/// `Pourtype --probe`: what this build may do here (sandbox, permissions, event taps), then exit.
/// Creates taps disabled and destroys them at once; never holds input. The App Store edition has no typing,
/// so it reports only the sandbox and Screen Recording (no Accessibility or event-tap call).
enum Probe {
    #if APPSTORE
    static func run() -> Never {
        let d: [String: Any] = [
            "sandboxed": ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil,
            "screenCapture": CGPreflightScreenCaptureAccess(),
        ]
        print(json(d))
        exit(0)
    }
    #else
    static func run() -> Never {
        func tap(_ loc: CGEventTapLocation, _ opt: CGEventTapOptions) -> Bool {
            guard let t = CGEvent.tapCreate(tap: loc, place: .headInsertEventTap, options: opt,
                                            eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue),
                                            callback: { _, _, e, _ in Unmanaged.passUnretained(e) }, userInfo: nil) else { return false }
            CGEvent.tapEnable(tap: t, enable: false)
            CFMachPortInvalidate(t)
            return true
        }
        var focusedWindow = "n/a"
        if let front = NSWorkspace.shared.frontmostApplication {
            var v: CFTypeRef?
            let st = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(front.processIdentifier),
                                                   kAXFocusedWindowAttribute as CFString, &v)
            focusedWindow = "\(front.localizedName ?? "?"): \(st.rawValue)"
        }
        let fw = NSWorkspace.shared.frontmostApplication.flatMap { frontWindow($0.processIdentifier) }
        let d: [String: Any] = [
            "sandboxed": ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil,
            "accessibility": AXIsProcessTrusted(),
            "postEvent": CGPreflightPostEventAccess(), "listenEvent": CGPreflightListenEventAccess(),
            "screenCapture": CGPreflightScreenCaptureAccess(),
            "tapHidActive": tap(.cghidEventTap, .defaultTap), "tapSessionActive": tap(.cgSessionEventTap, .defaultTap),
            "tapSessionListen": tap(.cgSessionEventTap, .listenOnly), "axFocusedWindow": focusedWindow,
            "frontWindowFromWindowServer": fw.map { "#\($0.number) \(Int($0.frame.width))x\(Int($0.frame.height)) title:\($0.title != nil)" } ?? "none",
        ]
        print(json(d))
        exit(0)
    }
    #endif
}

#if APPSTORE
/// The App Store edition has no typing HUD (hud.html is not in its bundle).
enum HudCheck {
    static func run() -> Never {
        print(json(["hud": "absent", "sandboxed": ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil]))
        exit(1)
    }
}
#else
/// `Pourtype --hud-check`: load the HUD in an offscreen web view and report whether its script
/// ran (it posts "loaded"). Settles whether the sandboxed build can show the HUD.
final class HudCheck: NSObject, WKScriptMessageHandler {
    static func run() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let c = HudCheck()
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(c, name: "hud")
        let w = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 400, height: 300), styleMask: .borderless,
                         backing: .buffered, defer: false)
        let wv = WKWebView(frame: w.contentLayoutRect, configuration: cfg)
        w.contentView = wv
        w.orderFrontRegardless()
        wv.loadFileURL(hudURL(), allowingReadAccessTo: hudURL().deletingLastPathComponent())
        Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { _ in
            print(json(["hud": "timeout", "sandboxed": ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil]))
            exit(1)
        }
        app.run()
        exit(1)
    }
    func userContentController(_ u: WKUserContentController, didReceive m: WKScriptMessage) {
        print(json(["hud": "loaded", "message": "\(m.body)",
                    "sandboxed": ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil]))
        exit(0)
    }
}
#endif

/// `Pourtype --render-ui DIR`: draw the windows offscreen into PNGs (light and dark) for design
/// review, without showing anything. POURTYPE_LANG=en|zh picks the language.
@MainActor enum UIRender {
    static func run(dir: String) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("pourtype-render-\(getpid())")
        let store = HistoryStore(dir: tmp)
        let receipt = L.t("收据编号 R-7731 · 2026年10月6日\n桌面台灯 ×1    S$ 39.90\n退货期限：14 天内",
                          "Receipt R-7731 · 6 Oct 2026\nDesk lamp x1    S$ 39.90\nReturns accepted within 14 days")
        var samples: [(HistoryItem.Kind, String, String, Double)] = [
            (.grab, L.t("访客 Wi-Fi：Studio-Guest · 密码见前台卡片", "Wi-Fi: Studio-Guest · password on the card at the front desk"), L.t("照片", "Photos"), 26 * 3600),
            (.typed, L.t("订单 A-20481：已申请补发，照片已附上。", "Order A-20481: replacement requested, photos attached."), L.t("邮件", "Mail"), 5 * 3600),
            (.grab, L.t("会议改到周四下午 3 点，4B 会议室，请带上第三季度的数据。", "Meeting moved to Thursday 3 pm, room 4B. Please bring the Q3 numbers."), L.t("预览", "Preview"), 3 * 3600),
            (.typed, L.t("你好，订单 A-20481 的台灯收到时底座有裂痕。\n照片已附上，麻烦补发一个，或者给我退货标签。\n谢谢！林晓",
                         "Hi, the desk lamp from order A-20481 arrived with a cracked base.\nPhotos are attached. Could you send a replacement, or a return label?\nThanks, Alex"), "Safari", 25 * 60),
        ]
        if !Edition.current.types { samples.removeAll { $0.0 == .typed } }      // grabs only where nothing types
        for (kind, text, app, ago) in samples {
            store.add(HistoryItem(kind: kind, text: text, date: Date().addingTimeInterval(-ago), app: app))
        }
        store.add(HistoryItem(kind: .grab, text: receipt, date: Date().addingTimeInterval(-6 * 60), app: "Safari"), png: receiptPNG(receipt))
        var shots: [(String, AnyView, NSSize)] = []
        let last = Edition.current.onboarding.count - 1
        for step in 0...last {
            let m = OnboardingModel()
            m.freeze(accessibility: false, screenRecording: false)
            m.step = step
            shots.append(("welcome-\(step)", AnyView(OnboardingView(model: m)), NSSize(width: 680, height: 540)))
            if step == last {
                // the last step once everything is allowed (and, with typing, the practice done)
                let done = OnboardingModel()
                done.freeze(accessibility: true, screenRecording: true)
                done.step = last
                #if !APPSTORE
                done.practice = done.sample
                #endif
                shots.append(("welcome-\(last)-done", AnyView(OnboardingView(model: done)), NSSize(width: 680, height: 540)))
            }
        }
        // the App Store edition's settings are drawn whole (its typing note makes them longer than 760)
        shots.append(("settings", AnyView(SettingsView(model: SettingsModel())), NSSize(width: 520, height: Edition.current.types ? 760 : 960)))
        shots.append(("history", AnyView(HistoryView(store: store, onType: { _ in }, initialSelection: store.items.first?.id)),
                      NSSize(width: 860, height: 540)))
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for (name, view, size) in shots {
                // far off screen; the window server still keeps its contents, so `screencapture -l`
                // gets the real rendering (sidebars and lists do not draw through cacheDisplay)
                let w = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: size.width, height: size.height),
                                 styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
                w.title = name.hasPrefix("history") ? L.t("历史记录", "History") : ""
                w.appearance = NSAppearance(named: appearance)
                let host = NSHostingView(rootView: view)
                host.frame = NSRect(origin: .zero, size: size)
                w.contentView = host
                w.orderFrontRegardless()
                RunLoop.main.run(until: Date().addingTimeInterval(name.hasPrefix("history") ? 1.2 : 0.6))
                let file = "\(dir)/\(name)-\(appearance == .aqua ? "light" : "dark").png"
                let shot = Process()
                shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                shot.arguments = ["-x", "-o", "-l", "\(w.windowNumber)", file]
                try? shot.run(); shot.waitUntilExit()
                if shot.terminationStatus != 0 || !FileManager.default.fileExists(atPath: file),
                   let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
                }
                w.orderOut(nil)
            }
        }
        UserDefaults.standard.set(0, forKey: "onboarding.step")
        print("rendered into \(dir)")
        exit(0)
    }
}

/// A small picture of the receipt text, as a grab's screenshot would look (for renders).
func receiptPNG(_ text: String) -> Data? {
    let size = NSSize(width: 700, height: 150)
    let img = NSImage(size: size, flipped: true) { r in
        NSColor(red: 1, green: 0.973, blue: 0.925, alpha: 1).setFill()
        NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12).fill()
        var y: CGFloat = 18
        for (k, line) in text.components(separatedBy: "\n").enumerated() {
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: k == 0 ? 24 : 20, weight: k == 0 ? .semibold : .regular),
                                                    .foregroundColor: NSColor(red: 0.23, green: 0.18, blue: 0.12, alpha: 1)]
            (line as NSString).draw(at: NSPoint(x: 22, y: y), withAttributes: a)
            y += k == 0 ? 44 : 36
        }
        return true
    }
    guard let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
    return rep.representation(using: .png, properties: [:])
}
