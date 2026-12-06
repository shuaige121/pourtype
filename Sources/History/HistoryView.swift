import SwiftUI

// The history window: search on the left, the full text (and the screenshot of a grab) on
// the right; copy it again or type it again (Type again only in an edition that types).

struct HistoryView: View {
    /// "Type again" types into another app, so plain Return (which also ends a search) must never trigger it.
    static let typeAgainShortcut = KeyboardShortcut(.return, modifiers: .command)

    @ObservedObject var store: HistoryStore
    let edition: Edition
    /// Type again; nil where the edition does not type (and then the action is not offered).
    let onType: ((String) -> Void)?
    @State private var query = ""
    @State private var selection: HistoryItem.ID?
    @State private var problem: String?          // a delete that did not happen, shown until dismissed

    init(store: HistoryStore, edition: Edition = .current, onType: ((String) -> Void)? = nil, initialSelection: HistoryItem.ID? = nil) {
        self.store = store
        self.edition = edition
        self.onType = edition.types ? onType : nil
        _selection = State(initialValue: initialSelection)
    }

    /// Whether this edition offers Type again for an entry.
    static func offersTypeAgain(_ e: Edition) -> Bool { e.types }

    /// How an entry's kind is shown. Where nothing types, an entry typed by the other edition (same history
    /// file) is listed as plain text.
    static func kindLabel(_ k: HistoryItem.Kind, _ e: Edition) -> (title: String, symbol: String) {
        switch k {
        case .grab: return (L.t("识别的文字", "Grabbed text"), "text.viewfinder")
        case .typed: return e.types ? (L.t("打出的文字", "Typed text"), "keyboard") : (L.t("文字", "Text"), "doc.text")
        }
    }

    /// The empty list's explanation.
    static func emptyMessage(_ e: Edition) -> String {
        e.types ? L.f("用 %1$@ 识别的文字和用 %2$@ 打出的文字会出现在这里。",
                      "Text you grab with %1$@ or type with %2$@ shows up here.",
                      Shortcuts.get(.grab).display, Shortcuts.get(.type).display)
                : L.f("用 %1$@ 识别的文字会出现在这里。", "Text you grab with %1$@ shows up here.", Shortcuts.get(.grab).display)
    }

    private var shown: [HistoryItem] { store.search(query) }
    private var selected: HistoryItem? { store.items.first { $0.id == selection } }

    var body: some View {
        NavigationSplitView {
            List(shown, selection: $selection) { item in
                Row(item: item, edition: edition).tag(item.id)
                    .contextMenu {
                        Button(L.t("复制", "Copy")) { copy(item.text) }
                        if let onType { Button(L.t("再打一次", "Type again")) { onType(item.text) } }
                        Divider()
                        Button(L.t("删除", "Delete"), role: .destructive) { delete(item.id) }
                    }
            }
            .searchable(text: $query, placement: .sidebar, prompt: L.t("搜索文字或 App", "Search text or app"))
            .navigationSplitViewColumnWidth(min: 260, ideal: 300)
            .overlay {
                if store.items.isEmpty {
                    ContentUnavailableView(L.t("还没有记录", "Nothing yet"), systemImage: "clock",
                                           description: Text(HistoryView.emptyMessage(edition)))
                }
            }
        } detail: {
            if let item = selected {
                Detail(item: item, store: store, edition: edition, onType: onType, onDelete: { delete(item.id) })
            } else {
                Text(L.t("选择一条记录", "Select an entry")).foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 720, minHeight: 440)
        .alert(L.t("没能删除", "Could not delete"), isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
        } message: {
            Text(problem ?? "")
        }
    }

    /// The store keeps what it could not remove, so the list stays true; say why.
    private func delete(_ id: HistoryItem.ID) {
        if let e = store.delete([id]) { problem = HistoryView.problemText(e) }
    }

    static func problemText(_ e: Error) -> String {
        L.f("没删掉的记录仍留在历史里。%1$@", "What could not be deleted is still in the history. %1$@", e.localizedDescription)
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

private struct Row: View {
    let item: HistoryItem
    let edition: Edition
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: HistoryView.kindLabel(item.kind, edition).symbol)
                .foregroundStyle(.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.text.replacingOccurrences(of: "\n", with: " ")).lineLimit(2)
                Text([item.app, item.date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(L.locale))].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }
}

private struct Detail: View {
    let item: HistoryItem
    @ObservedObject var store: HistoryStore
    let edition: Edition
    var onType: ((String) -> Void)?
    var onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                let kind = HistoryView.kindLabel(item.kind, edition)
                Label(kind.title, systemImage: kind.symbol)
                    .font(.headline)
                Spacer()
                Text("\(item.text.count) " + L.t("字", "chars")).foregroundStyle(.secondary)
            }
            if let u = store.imageURL(item), let img = NSImage(contentsOf: u) {
                Image(nsImage: img).resizable().scaledToFit().frame(maxHeight: 180)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
            }
            ScrollView {
                Text(item.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    .font(.body).padding(10)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(.background.secondary))
            HStack {
                // the outcome of a typing run ("esc 120/300"), shown only where the app types
                if edition.types, let o = item.outcome { Text(o).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button(L.t("删除", "Delete"), role: .destructive, action: onDelete)
                Button(L.t("复制", "Copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.text, forType: .string)
                }
                if let onType {
                    Button(L.t("再打一次", "Type again")) { onType(item.text) }
                        .keyboardShortcut(HistoryView.typeAgainShortcut)
                        .help("⌘↩")
                }
            }
        }
        .padding(16)
    }
}
