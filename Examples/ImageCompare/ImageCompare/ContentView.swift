import SwiftUI

struct ContentView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case pair = "Two Images"
        case batch = "Folders"

        var id: Self { self }
    }

    @State private var mode = Mode.pair

    var body: some View {
        NavigationStack {
            Group {
                switch mode {
                case .pair:
                    PairView()
                case .batch:
                    BatchView()
                }
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Mode", selection: $mode) {
                        ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
            }
        }
    }
}

#Preview {
    ContentView()
}
