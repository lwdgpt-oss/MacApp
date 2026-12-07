import AppKit
import Foundation
import Darwin

final class DJFiles: NSObject, NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    let prefs = UserDefaults.standard
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 640), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    let table = NSTableView()
    let pathLabel = NSTextField(labelWithString: "Выберите папку")
    let status = NSTextField(labelWithString: "")
    let back = NSButton(title: "‹", target: nil, action: nil)
    var root: URL?
    var current: URL?
    var entries: [Entry] = []
    var watcher: DispatchSourceFileSystemObject?
    var refreshTimer: Timer?
    var dragging = false
    var pendingRefresh = false
    var settingsWindow: NSWindow?
    struct Entry: Equatable { let url: URL; let folder: Bool }

    func applicationDidFinishLaunching(_ notification: Notification) {
        prefs.register(defaults: ["font": 14, "rowHeight": 32, "dark": true])
        window.title = "DJ Files"
        window.minSize = NSSize(width: 260, height: 200)
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName("DJFilesMainWindow")
        let choose = NSButton(title: "Папка…", target: self, action: #selector(chooseFolder))
        let settings = NSButton(title: "Настройки", target: self, action: #selector(showSettings))
        back.target = self
        back.action = #selector(goBack)
        pathLabel.lineBreakMode = .byTruncatingHead
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [back, pathLabel, choose, settings])
        bar.orientation = .horizontal
        bar.spacing = 8
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.delegate = self
        table.dataSource = self
        table.allowsMultipleSelection = true
        table.target = self
        table.doubleAction = #selector(openFolder)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        let content = NSStackView(views: [bar, scroll, status])
        content.orientation = .vertical
        content.alignment = .width
        content.spacing = 8
        content.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        window.contentView = content
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true
        applySettings()
        if let path = prefs.string(forKey: "root") {
            root = URL(fileURLWithPath: path, isDirectory: true)
            let saved = prefs.string(forKey: "current") ?? path
            current = URL(fileURLWithPath: saved, isDirectory: true)
            if !FileManager.default.fileExists(atPath: saved) { current = root }
        }
        reload()
        watch()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            self?.reload()
        }
        let menu = NSMenu()
        let appItem = NSMenuItem()
        menu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Настройки…", action: #selector(showSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Завершить DJ Files", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        NSApp.mainMenu = menu
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    @objc func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = current
        panel.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let url = panel.url, let self = self else { return }
            self.root = url
            self.prefs.set(url.path, forKey: "root")
            self.navigate(url)
        }
    }
    func navigate(_ url: URL) {
        current = url
        prefs.set(url.path, forKey: "current")
        table.deselectAll(nil)
        reload()
        watch()
    }
    @objc func goBack() {
        guard let current = current, current != root else { return }
        navigate(current.deletingLastPathComponent())
    }
    @objc func openFolder() {
        let row = table.clickedRow
        guard entries.indices.contains(row), entries[row].folder else { return }
        navigate(entries[row].url)
    }
    func reload() {
        if dragging { pendingRefresh = true; return }
        guard let folder = current else { status.stringValue = "Папка не выбрана"; return }
        pathLabel.stringValue = folder.path
        pathLabel.toolTip = folder.path
        back.isEnabled = current != root
        do {
            let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
            let next = urls.compactMap { url -> Entry? in
                guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]), values.isSymbolicLink != true else { return nil }
                if values.isDirectory == true { return Entry(url: url, folder: true) }
                if values.isRegularFile == true && url.pathExtension.lowercased() == "mp3" { return Entry(url: url, folder: false) }
                return nil
            }.sorted { a, b in
                if a.folder != b.folder { return a.folder }
                return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
            }
            if next != entries {
                let selected = Set(table.selectedRowIndexes.compactMap { entries.indices.contains($0) ? entries[$0].url : nil })
                entries = next
                table.reloadData()
                table.selectRowIndexes(IndexSet(entries.indices.filter { selected.contains(entries[$0].url) }), byExtendingSelection: false)
            }
            status.stringValue = "Папок: \(entries.filter { $0.folder }.count) · Треков: \(entries.filter { !$0.folder }.count)"
        } catch {
            entries = []
            table.reloadData()
            status.stringValue = "Папка недоступна. Проверьте подключение или выберите другую."
        }
    }
    func watch() {
        watcher?.cancel()
        watcher = nil
        guard let url = current else { return }
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend, .attrib, .revoke], queue: .main)
        source.setEventHandler { [weak self] in self?.reload() }
        source.setCancelHandler { close(fd) }
        watcher = source
        source.resume()
    }
    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = entries[row]
        let name = entry.folder ? entry.url.lastPathComponent : entry.url.deletingPathExtension().lastPathComponent
        let label = NSTextField(labelWithString: name)
        label.font = .systemFont(ofSize: CGFloat(prefs.integer(forKey: "font")))
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = name
        let image = NSImageView()
        image.image = NSImage(systemSymbolName: entry.folder ? "folder.fill" : "music.note", accessibilityDescription: nil)
        image.contentTintColor = entry.folder ? .systemBlue : .secondaryLabelColor
        image.widthAnchor.constraint(equalToConstant: 18).isActive = true
        let rowView = NSStackView(views: [image, label])
        rowView.orientation = .horizontal
        rowView.alignment = .centerY
        rowView.spacing = 8
        rowView.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        return rowView
    }
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard entries.indices.contains(row), !entries[row].folder else { return nil }
        return entries[row].url as NSURL
    }
    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) { dragging = true }
    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragging = false
        if pendingRefresh { pendingRefresh = false; reload() }
    }
    func applySettings() {
        window.appearance = NSAppearance(named: prefs.bool(forKey: "dark") ? .darkAqua : .aqua)
        settingsWindow?.appearance = window.appearance
        table.rowHeight = CGFloat(max(prefs.integer(forKey: "rowHeight"), prefs.integer(forKey: "font") + 6))
        table.reloadData()
    }
    @objc func changeFont(_ sender: NSSlider) { prefs.set(sender.integerValue, forKey: "font"); applySettings() }
    @objc func changeHeight(_ sender: NSSlider) { prefs.set(sender.integerValue, forKey: "rowHeight"); applySettings() }
    @objc func changeTheme(_ sender: NSSegmentedControl) { prefs.set(sender.selectedSegment == 1, forKey: "dark"); applySettings() }
    @objc func showSettings() {
        if let existing = settingsWindow { existing.makeKeyAndOrderFront(nil); return }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 200), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Настройки DJ Files"
        w.isReleasedWhenClosed = false
        let font = NSSlider(value: prefs.double(forKey: "font"), minValue: 10, maxValue: 24, target: self, action: #selector(changeFont))
        font.numberOfTickMarks = 15
        font.allowsTickMarkValuesOnly = true
        let height = NSSlider(value: prefs.double(forKey: "rowHeight"), minValue: 24, maxValue: 56, target: self, action: #selector(changeHeight))
        height.numberOfTickMarks = 17
        height.allowsTickMarkValuesOnly = true
        let theme = NSSegmentedControl(labels: ["Светлая", "Тёмная"], trackingMode: .selectOne, target: self, action: #selector(changeTheme))
        theme.selectedSegment = prefs.bool(forKey: "dark") ? 1 : 0
        let stack = NSStackView(views: [NSTextField(labelWithString: "Размер шрифта"), font, NSTextField(labelWithString: "Высота строки"), height, theme])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        w.contentView = stack
        settingsWindow = w
        w.appearance = window.appearance
        w.center()
        w.makeKeyAndOrderFront(nil)
    }
}
let app = NSApplication.shared
let delegate = DJFiles()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
