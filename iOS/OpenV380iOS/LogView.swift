import SwiftUI
import UIKit

/// The app's recent connection log, to see why a camera won't connect (no passwords are logged).
struct LogView: View {
    @State private var lines = Diag.recent
    @State private var copied = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                        Text(line).font(.caption2.monospaced()).textSelection(.enabled).id(i)
                    }
                }
                .padding(8)
            }
            .onAppear { proxy.scrollTo(lines.count - 1, anchor: .bottom) }
        }
        .overlay { if lines.isEmpty { Text("Nothing logged yet").foregroundStyle(.secondary) } }
        .navigationTitle("Connection Log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { lines = Diag.recent } label: { Image(systemName: "arrow.clockwise") }
                Button(copied ? "Copied" : "Copy") {
                    UIPasteboard.general.string = lines.joined(separator: "\n"); copied = true
                }
            }
        }
    }
}
