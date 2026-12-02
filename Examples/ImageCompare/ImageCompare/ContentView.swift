import SwiftUI
import UniformTypeIdentifiers

/// One window. Drop images or folders anywhere; the app works out how to show them.
struct ContentView: View {
    @State private var model = AppModel()
    @State private var isOpening = false
    @State private var isTargeted = false
    @State private var showsSummary = false
    @State private var relativeGrading = false
    @State private var metric = Metric.psnr

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    if isTargeted {
                        Rectangle().strokeBorder(.tint, lineWidth: 4).ignoresSafeArea()
                    }
                }
                .overlay(alignment: .bottom) {
                    if let errorMessage = model.errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .padding(8)
                            .background(.regularMaterial, in: .capsule)
                            .padding()
                    }
                }
                .dropDestination(for: URL.self) { urls, _ in
                    model.open(urls)
                    return !urls.isEmpty
                } isTargeted: { isTargeted = $0 }
                .toolbar { toolbar }
                .environment(\.openDroppedURLs) { model.open($0) }
        }
        .fileImporter(isPresented: $isOpening, allowedContentTypes: [.image, .folder], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                model.open(urls)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.content {
        case .empty:
            ContentUnavailableView {
                Label("Drop Images or Folders", systemImage: "square.and.arrow.down.on.square")
            } description: {
                Text("One or two images open side by side. A folder of subfolders, several folders, or files named like kitchen_ref.png and kitchen_fast.png open as a table.")
            } actions: {
                Button("Open…") { isOpening = true }
            }
        case .pair(let pair):
            PairView(model: pair)
        case .table(let batch):
            BatchView(model: batch, showsSummary: showsSummary, relativeGrading: relativeGrading, metric: metric)
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button("Open…", systemImage: "folder") { isOpening = true }
        }
        if case .table(let batch) = model.content {
            ToolbarItem(placement: .primaryAction) {
                Picker("Metric", selection: $metric) {
                    ForEach(Metric.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .help("Score shown and sorted in candidate columns")
            }
            ToolbarItem(placement: .primaryAction) {
                Toggle("Summary", systemImage: "chart.bar.doc.horizontal", isOn: $showsSummary)
                    .help("Show summary statistics for each column")
            }
            ToolbarItem(placement: .primaryAction) {
                Toggle("Relative Colors", systemImage: "paintpalette", isOn: $relativeGrading)
                    .help("Color scores relative to the best and worst in this data instead of fixed thresholds")
            }
            ToolbarItem(placement: .primaryAction) {
                StructureMenu(model: batch)
            }
        }
        ToolbarItem(placement: .cancellationAction) {
            Button("Clear", systemImage: "xmark") { model.clear() }
                .disabled({ if case .empty = model.content { true } else { false } }())
        }
    }
}

#Preview {
    ContentView()
}
