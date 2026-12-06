import Foundation

/// The two editions built from this source.
/// - direct (Debug, Release): types the clipboard, grabs text, keeps a history.
/// - store (AppStore configuration, APPSTORE flag): grabs text and keeps a history; no typing. The typing code
///   is not compiled into it (`#if !APPSTORE`), so its binary makes no Accessibility or event-posting call.
/// The menu, the pourtype:// links, Settings, the guide and History ask this value what to show, so the
/// unit tests can check both shapes in one build.
enum Edition: Equatable {
    case direct, store

    static let current: Edition = {
        #if APPSTORE
        return .store
        #else
        return .direct
        #endif
    }()

    /// Types the clipboard (and asks for the Accessibility permission it needs).
    var types: Bool { self == .direct }

    /// The global shortcuts, registered and listed in Settings in this order.
    var shortcuts: [Action] { types ? [.type, .grab, .slow] : [.grab] }

    /// The permissions the guide and Settings ask for, in this order.
    var permissions: [PermissionKind] { types ? [.accessibility, .screenRecording] : [.screenRecording] }

    /// The guide's steps.
    var onboarding: [OnboardingStep] { types ? [.welcome, .accessibility, .screenRecording, .practice] : [.welcome, .screenRecording] }

    /// Settings sections, top to bottom. typingNote: why this edition does not type, with a link to the website.
    var settings: [SettingsSection] {
        types ? [.about, .permissions, .shortcuts, .typing, .grab, .history, .general]
              : [.about, .permissions, .shortcuts, .typingNote, .grab, .history, .general]
    }

    /// Settings › General › Let links type the clipboard.
    var linkTypingSetting: Bool { types }

    /// Settings shows a Help button that opens the website.
    var helpLink: Bool { self == .direct }

    /// The status item's menu, top to bottom. `plainRunning`: a run without the veil (Secure Input) is typing,
    /// which the menu can stop.
    func statusMenu(plainRunning: Bool) -> [StatusMenuEntry] {
        var m: [StatusMenuEntry] = []
        if types && plainRunning { m += [.stopTyping, .separator] }
        if types { m.append(.typeClipboard) }
        m += [.grab, .history, .separator, .settings, .welcome, .separator, .quit]
        return m
    }
}

enum PermissionKind: Equatable { case accessibility, screenRecording }

enum OnboardingStep: Equatable { case welcome, accessibility, screenRecording, practice }

enum SettingsSection: Equatable { case about, permissions, shortcuts, typing, typingNote, grab, history, general }

enum StatusMenuEntry: Equatable { case stopTyping, typeClipboard, grab, history, settings, welcome, quit, separator }
