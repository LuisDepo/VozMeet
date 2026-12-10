import SwiftUI

/// "Nueva grabación": zona de arrastre como en la v1.
struct NewRecordingView: View {
    @Environment(AppModel.self) private var model
    var dropTargeted: Bool

    var body: some View {
        VStack(spacing: 16) {
            Text("🎙️").font(.system(size: 64))
            Text("Arrastra grabaciones aquí").font(.system(size: 20, weight: .semibold))
            Text("MP3 · MP4 · M4A · WAV · Hasta \(AppModel.maxQueue) en cola").foregroundStyle(.secondary)
            Button("Seleccionar archivos") { pickFiles(model) }.controlSize(.large)
        }
        .padding(48)
        .frame(maxWidth: 560)
        .background(dropTargeted ? Color.blue.opacity(0.08) : Color(nsColor: .controlBackgroundColor).opacity(0.6),
                    in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18)
            .strokeBorder(dropTargeted ? Color.blue : Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 2, dash: [7, 5])))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }
}
