import AppKit
import XCTest
@testable import Pourtype

/// The two editions: direct download (types, grabs, history) and Mac App Store (grabs and history only).
/// Every part of the UI that differs asks Edition; these tests check both shapes, in this (direct) build.
final class EditionTests: XCTestCase {
    func testThisBuildIsTheDirectEdition() {
        XCTAssertEqual(Edition.current, .direct)
        XCTAssertTrue(Edition.direct.types)
        XCTAssertFalse(Edition.store.types)
    }

    /// The direct edition keeps the shape it had before the editions were split.
    func testTheDirectEditionKeepsEverything() {
        let e = Edition.direct
        XCTAssertEqual(e.shortcuts, [.type, .grab, .slow])
        XCTAssertEqual(e.permissions, [.accessibility, .screenRecording])
        XCTAssertEqual(e.onboarding, [.welcome, .accessibility, .screenRecording, .practice])
        XCTAssertEqual(e.settings, [.about, .permissions, .shortcuts, .typing, .grab, .history, .general])
        XCTAssertTrue(e.linkTypingSetting)
        XCTAssertTrue(e.helpLink)
        XCTAssertEqual(e.statusMenu(plainRunning: false),
                       [.typeClipboard, .grab, .history, .separator, .settings, .welcome, .separator, .quit])
        XCTAssertEqual(e.statusMenu(plainRunning: true),
                       [.stopTyping, .separator, .typeClipboard, .grab, .history, .separator, .settings, .welcome, .separator, .quit])
    }

    /// The App Store edition: no typing shortcut, no Accessibility, no typing step, section, setting or menu item.
    func testTheStoreEditionHasNoTyping() {
        let e = Edition.store
        XCTAssertEqual(e.shortcuts, [.grab])
        XCTAssertEqual(e.permissions, [.screenRecording])
        XCTAssertEqual(e.onboarding, [.welcome, .screenRecording])
        XCTAssertEqual(e.settings, [.about, .permissions, .shortcuts, .typingNote, .grab, .history, .general])
        XCTAssertFalse(e.linkTypingSetting)
        XCTAssertFalse(e.helpLink)
        for running in [false, true] {
            XCTAssertEqual(e.statusMenu(plainRunning: running), [.grab, .history, .separator, .settings, .welcome, .separator, .quit])
        }
    }

    /// The one note about the missing typing, right after Shortcuts: only where nothing types.
    func testOnlyTheStoreEditionExplainsTheMissingTyping() {
        let s = Edition.store.settings
        XCTAssertEqual(s.filter { $0 == .typingNote }.count, 1)
        XCTAssertEqual(s.firstIndex(of: .typingNote), s.firstIndex(of: .shortcuts).map { $0 + 1 })
        XCTAssertFalse(Edition.direct.settings.contains(.typingNote))
    }

    // MARK: - pourtype:// links

    private func parse(_ s: String, _ allowed: Bool, _ e: Edition) -> LinkCommand? {
        LinkCommand.parse(URL(string: s)!, typingAllowed: allowed, edition: e)
    }

    /// Where nothing types, pourtype://type and pourtype://type-slow do nothing, even if typing links were allowed.
    func testTypingLinksDoNothingInTheStoreEdition() {
        for allowed in [false, true] {
            XCTAssertNil(parse("pourtype://type", allowed, .store))
            XCTAssertNil(parse("pourtype://type-slow", allowed, .store))
        }
    }

    func testTheOtherLinksWorkInBothEditions() {
        for e in [Edition.direct, .store] {
            for allowed in [false, true] {
                XCTAssertEqual(parse("pourtype://grab", allowed, e), .grab)
                XCTAssertEqual(parse("pourtype://history", allowed, e), .history)
                XCTAssertEqual(parse("pourtype://settings", allowed, e), .settings)
                XCTAssertEqual(parse("pourtype://welcome", allowed, e), .welcome)
                XCTAssertEqual(parse("pourtype://status", allowed, e), .status)
                XCTAssertNil(parse("pourtype://unknown", allowed, e))
            }
        }
        XCTAssertEqual(parse("pourtype://type", true, .direct), .type(mode: "normal"))
        XCTAssertEqual(parse("pourtype://type-slow", false, .direct), .typeRefused)
    }

    // MARK: - guide and history

    func testTheGuideHasTheEditionsSteps() {
        let store = OnboardingModel(edition: .store, defaults: defaults(step: 0))
        XCTAssertEqual(store.steps, [.welcome, .screenRecording])
        XCTAssertEqual(store.current, .welcome)
        XCTAssertFalse(store.isLast)
        let second = OnboardingModel(edition: .store, defaults: defaults(step: 1))
        XCTAssertEqual(second.current, .screenRecording)
        XCTAssertTrue(second.isLast)
        XCTAssertEqual(OnboardingModel(edition: .direct, defaults: defaults(step: 0)).steps, [.welcome, .accessibility, .screenRecording, .practice])
        // a step saved by a longer guide does not point past this one's end
        XCTAssertEqual(OnboardingModel(edition: .store, defaults: defaults(step: 3)).current, .screenRecording)
    }

    /// An entry typed by the direct edition (the same history file) is still listed, labelled as plain text,
    /// and cannot be typed again; grabs look the same in both editions.
    func testHistoryLabelsTypedEntriesNeutrallyInTheStoreEdition() {
        let typed = HistoryView.kindLabel(.typed, .store)
        XCTAssertNotEqual(typed.title, HistoryView.kindLabel(.typed, .direct).title)
        XCTAssertNotEqual(typed.symbol, "keyboard")
        XCTAssertEqual(HistoryView.kindLabel(.grab, .store).title, HistoryView.kindLabel(.grab, .direct).title)
        XCTAssertFalse(HistoryView.offersTypeAgain(.store))
        XCTAssertTrue(HistoryView.offersTypeAgain(.direct))
        XCTAssertNil(HistoryView(store: HistoryStore(dir: tempDir()), edition: .store, onType: { _ in }).onType)
        XCTAssertNotNil(HistoryView(store: HistoryStore(dir: tempDir()), edition: .direct, onType: { _ in }).onType)
        let typeKeys = Shortcuts.get(.type).display
        XCTAssertFalse(HistoryView.emptyMessage(.store).contains(typeKeys))
        XCTAssertTrue(HistoryView.emptyMessage(.store).contains(Shortcuts.get(.grab).display))
        XCTAssertTrue(HistoryView.emptyMessage(.direct).contains(typeKeys))
    }

    /// Typed entries written by the direct edition still load.
    func testTypedEntriesStillLoad() throws {
        let d = tempDir()
        let typed = HistoryItem(kind: .typed, text: "typed earlier", app: "Notes", outcome: "esc 3/10")
        try JSONEncoder.history.encode([typed]).write(to: d.appendingPathComponent("history.json"))
        let store = HistoryStore(dir: d, days: { 3650 })
        XCTAssertEqual(store.items.map(\.id), [typed.id])
        XCTAssertEqual(store.items.first?.kind, .typed)
        XCTAssertEqual(store.items.first?.text, "typed earlier")
        XCTAssertEqual(store.search("earlier").map(\.id), [typed.id])
    }

    // MARK: - helpers

    private var dirs: [URL] = []

    override func tearDown() {
        for d in dirs { try? FileManager.default.removeItem(at: d) }
        dirs = []
        super.tearDown()
    }

    /// Defaults whose saved guide step is `step`, held in the volatile registration domain: the tests read it
    /// and write nothing (not the app's own defaults, and no file).
    private func defaults(step: Int) -> UserDefaults {
        let d = UserDefaults(suiteName: "pourtype-tests-\(UUID().uuidString)")!
        d.register(defaults: ["onboarding.step": step])
        return d
    }

    private func tempDir() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("pourtype-edition-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        dirs.append(d)
        return d
    }
}
