import AppKit
import SwiftUI

/// A table tab: the grid, and under it the bar with the row count and the pages.
struct TableContentView: View {
    @Bindable var model: TableGridModel
    let style: AppStyle

    var body: some View {
        VStack(spacing: 0) {
            if model.showsFilterBar, !model.columns.isEmpty {
                FilterBarView(model: model, style: style)
                Divider()
            }
            content
            Divider()
            bottomBar
        }
        .task(id: ObjectIdentifier(model)) {
            if model.isFirstLoad {
                await model.load()
            }
        }
    }

    @ViewBuilder private var content: some View {
        if model.isFirstLoad {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = model.error, model.columns.isEmpty {
            failure(error)
        } else {
            ZStack(alignment: .top) {
                TableGridView(
                    model: model, style: style, revision: model.revision, sorts: model.sorts,
                    run: { action in Task { await action(model) } },
                    copy: { text in
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                )
                if model.rows.isEmpty, model.error == nil, !model.isLoading {
                    Text(model.offset > 0 ? "No rows on this page" : model.appliedFilters.isEmpty ? "This table has no rows" : "No rows match the filter")
                        .font(.callout)
                        .foregroundStyle(style.secondary)
                        .padding(.top, 70)
                        .uiID("grid.empty")
                }
                if let error = model.error {
                    // The rows on screen stay; the failed reload is reported over them.
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .padding(.top, 34)
                        .uiID("grid.error", text: error)
                }
            }
        }
    }

    private func failure(_ error: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.red)
            Text("The rows of \(model.table) could not be read")
                .font(.headline)
            Text(error)
                .font(.callout)
                .foregroundStyle(style.secondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .uiID("grid.failure", text: error)
            Button("Try again") { Task { await model.reload() } }
                .uiID("grid.retry")
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            Picker("View", selection: .constant(0)) {
                Text("Data").tag(0)
                Text("Structure").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(true)
            .help("The structure view is not built yet")

            if model.isLoading, !model.isFirstLoad {
                ProgressView().controlSize(.small)
            }
            Button { model.toggleFilterBar() } label: {
                Label(
                    model.appliedFilters.isEmpty ? "Filters" : "Filters (\(model.appliedFilters.count))",
                    systemImage: model.appliedFilters.isEmpty ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill"
                )
            }
            .disabled(model.columns.isEmpty)
            .help(model.showsFilterBar ? "Hide the filter bar (⌘F)" : "Show the filter bar (⌘F)")
            .uiID("grid.filters", text: model.appliedFilters.isEmpty ? "Filters" : "Filters (\(model.appliedFilters.count))")
            Spacer()
            if !model.hiddenColumns.isEmpty {
                Button("\(model.hiddenColumns.count) hidden") { model.showAllColumns() }
                    .controlSize(.small)
                    .help("Show all columns")
                    .uiID("grid.showAll")
            }
            Text(model.countText)
                .font(.callout)
                .foregroundStyle(style.secondary)
                .monospacedDigit()
                .uiID("grid.count", text: model.countText)
            Button { Task { await model.previousPage() } } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(!model.canGoBack)
            .help("Previous page")
            .accessibilityLabel("Previous page")
            .uiID("grid.previous")
            Button { model.openPageSettings() } label: {
                Image(systemName: "gearshape")
            }
            .help("Limit and offset")
            .accessibilityLabel("Page settings")
            .uiID("grid.pageSettings")
            .popover(isPresented: $model.showsPageSettings, arrowEdge: .top) {
                pageSettings
            }
            Button { Task { await model.nextPage() } } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(!model.canGoForward)
            .help("Next page")
            .accessibilityLabel("Next page")
            .uiID("grid.next")
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
        .frame(height: 30)
    }

    private var pageSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    Text("Limit")
                    TextField("Limit", text: $model.limitText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)
                        .onSubmit(go)
                        .uiID("grid.limit")
                }
                GridRow {
                    Text("Offset")
                    TextField("Offset", text: $model.offsetText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)
                        .onSubmit(go)
                        .uiID("grid.offset")
                }
            }
            if let error = model.pageError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 160, alignment: .leading)
                    .uiID("grid.pageError", text: error)
            }
            HStack {
                Spacer()
                Button("Go", action: go)
                    .keyboardShortcut(.defaultAction)
                    .uiID("grid.go")
            }
        }
        .padding(14)
    }

    private func go() {
        Task { await model.applyPageSettings() }
    }
}
