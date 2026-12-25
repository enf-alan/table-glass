import AppKit
import SwiftUI

@MainActor
final class UpdateWindowController: NSWindowController, NSWindowDelegate {
    private let model: UpdateModel

    init(_ model: UpdateModel) {
        self.model = model
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 160), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Software Update"
        window.isReleasedWhenClosed = false
        #if DEBUG
        if DebugDriver.keepsWindowsHidden { window.level = DebugDriver.hiddenLevel }
        #endif
        super.init(window: window)
        let host = NSHostingController(rootView: UpdateView(model: model, close: { [weak window] in window?.close() }))
        host.sizingOptions = [.preferredContentSize]
        window.contentViewController = host
        window.delegate = self
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func windowWillClose(_ notification: Notification) { model.leave() }
}

struct UpdateView: View {
    let model: UpdateModel
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 10) {
                Text(title)
                    .font(.headline)
                    .uiID("update.title", text: title)
                Text(detail)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .uiID("update.detail", text: detail)
                extra
                HStack(spacing: 10) { buttons }
                    .padding(.top, 6)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(20)
        .frame(width: 520)
    }

    private var title: String {
        switch model.phase {
        case .idle, .checking: "Checking for updates..."
        case .upToDate: "TableGlass is up to date"
        case .noRelease: "There is no release yet"
        case .available: "A new version of TableGlass is available"
        case .downloading: "Downloading the update..."
        case .preparing: "Checking the download..."
        case .ready: "The update is ready"
        case .failed: "The update did not work"
        }
    }

    private var detail: String {
        switch model.phase {
        case .idle, .checking: "You have version \(model.current)."
        case .upToDate: "You have version \(model.current), the newest one."
        case .noRelease: "No version of TableGlass has been released on GitHub so far. You have version \(model.current)."
        case .available(let release): "Version \(release.version) is available. You have \(model.current)."
        case .downloading(let release):
            "\(Self.megabytes(model.received)) of \(Self.megabytes(release.archive?.size ?? 0))"
        case .preparing(let release): "Version \(release.version)"
        case .ready(let release): "TableGlass quits and opens again as version \(release.version). It asks first about changes that are not saved."
        case .failed(let problem): problem
        }
    }

    private static func megabytes(_ bytes: Int64) -> String {
        "\((Double(bytes) / 1_000_000).formatted(.number.precision(.fractionLength(1)))) MB"
    }

    @ViewBuilder private var extra: some View {
        switch model.phase {
        case .idle, .checking, .preparing: ProgressView().progressViewStyle(.linear)
        case .downloading(let release):
            ProgressView(value: min(1, Double(model.received) / Double(max(1, release.archive?.size ?? 1))))
        case .available(let release):
            if let published = release.published {
                Text("Released \(published, format: .relative(presentation: .named))")
                    .font(.callout).foregroundStyle(.secondary)
                    .help(published.formatted(date: .complete, time: .shortened))
            }
            if !release.notes.isEmpty { UpdateNotes(text: release.notes) }
            if let obstacle = model.obstacle(release) {
                Label(obstacle, systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .uiID("update.obstacle", text: obstacle)
            }
        default: EmptyView()
        }
    }

    @ViewBuilder private var buttons: some View {
        switch model.phase {
        case .available(let release):
            Button("Skip This Version") { model.skip(); close() }.uiID("update.skip")
            Spacer()
            Button("Remind Me Later") { close() }.keyboardShortcut(.cancelAction).uiID("update.later")
            if model.obstacle(release) == nil {
                Button("Download Update") { Task { await model.startDownload() } }.keyboardShortcut(.defaultAction).uiID("update.download")
            } else {
                Button("Open Download Page") { Self.open(release.page); close() }.keyboardShortcut(.defaultAction).uiID("update.page")
            }
        case .idle, .checking, .downloading, .preparing:
            Spacer()
            Button("Cancel") { close() }.keyboardShortcut(.cancelAction).uiID("update.cancel")
        case .upToDate, .noRelease:
            Spacer()
            Button("OK") { close() }.keyboardShortcut(.defaultAction).uiID("update.ok")
        case .ready:
            Spacer()
            Button("Later") { close() }.keyboardShortcut(.cancelAction).uiID("update.later")
            Button("Install and Relaunch") { model.install() }.keyboardShortcut(.defaultAction).uiID("update.install")
        case .failed:
            Button("Open Download Page") { Self.open(model.environment.feed.page) }.uiID("update.page")
            Spacer()
            Button("Close") { close() }.keyboardShortcut(.cancelAction).uiID("update.close")
            Button("Try Again") { Task { await model.checkNow() } }.keyboardShortcut(.defaultAction).uiID("update.again")
        }
    }

    private static func open(_ page: URL) {
        #if DEBUG
        if DebugDriver.opensURL(page) { return }
        #endif
        NSWorkspace.shared.open(page)
    }
}

/// The release notes. Links in them are plain text.
private struct UpdateNotes: View {
    let text: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(ChatBlock.blocks(text.replacingOccurrences(of: "\r\n", with: "\n")).enumerated()), id: \.offset) { _, block in
                    switch block {
                    case .text(let text): Text(ChatBlock.styled(text))
                    case .heading(let text): Text(ChatBlock.styled(text)).font(.callout.weight(.semibold)).padding(.top, 3)
                    case .bullet(let text, let mark, let level):
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(mark).foregroundStyle(.secondary)
                            Text(ChatBlock.styled(text))
                        }
                        .padding(.leading, CGFloat(min(level, 5)) * 14)
                    case .code(let text, _): Text(text).font(.system(.caption, design: .monospaced))
                    case .table(let rows): Text(rows.map { $0.joined(separator: "  |  ") }.joined(separator: "\n"))
                    }
                }
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
        }
        .frame(height: 190)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .uiID("update.notes", text: text)
    }
}
