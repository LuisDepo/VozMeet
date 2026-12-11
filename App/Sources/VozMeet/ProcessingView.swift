import SwiftUI
import VozMeetCore

/// Pantalla "En proceso" (§6): una tarjeta por grabación con la etapa real y tiempos.
struct ProcessingView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageTitle(title: "En proceso") {
                if model.jobs.contains(where: { model.isFinished($0) }) {
                    Button("Quitar terminadas") { model.clearFinished() }
                }
            }
            if let n = model.resumedNotice {
                HStack {
                    Label(n, systemImage: "arrow.clockwise.circle").foregroundStyle(.blue)
                    Spacer()
                    Button("Entendido") { model.resumedNotice = nil }.buttonStyle(.borderless)
                }
                .padding(10).background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
            if model.jobs.isEmpty {
                ContentUnavailableView {
                    Label("Sin grabaciones en proceso", systemImage: "gearshape")
                } description: {
                    Text("Agrega grabaciones en «Nueva grabación» o arrástralas a esta ventana. Hasta \(AppModel.maxQueue) por cola.")
                } actions: {
                    Button("Nueva grabación") { model.section = .newRecording }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(model.jobs) { JobCard(job: $0) }
                    }
                }
            }
        }
        .padding(24)
    }
}

struct JobCard: View {
    @Environment(AppModel.self) private var model
    let job: Job
    @State private var showError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(job.title).font(.headline)
                Spacer()
                statusBadge
            }
            Text(job.url.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            switch job.status {
            case .waiting:
                Text(model.position(of: job).map { "En cola · posición \($0)" } ?? "En cola").foregroundStyle(.secondary)
            case let .running(stage, fraction):
                ProgressView(value: overall(stage: stage, fraction: fraction)) {
                    Text(stage)
                } currentValueLabel: {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in Text(timeText(stage: stage, fraction: fraction)) }
                }
            case .done:
                VStack(alignment: .leading, spacing: 4) {
                    if let s = job.startedAt, let e = job.finishedAt {
                        Text("Terminado en \(Format.hms(e.timeIntervalSince(s))).").foregroundStyle(.secondary)
                    }
                    if job.unnamedVoices > 0 {
                        Text("\(job.unnamedVoices) voces sin nombre: identifícalas para que se reconozcan en las próximas reuniones.")
                            .foregroundStyle(.orange)
                    }
                    ForEach(job.warnings, id: \.self) { Text("Aviso: \($0)").font(.caption).foregroundStyle(.secondary) }
                }
            case .failed:
                Text("No se pudo procesar.").foregroundStyle(.red)
            }
            HStack {
                if job.status == .done {
                    Button("Identificar voces") { model.identifying = job.resultID }
                        .buttonStyle(.borderedProminent)
                    Button("Mostrar en Finder") { model.showInFinder(job.outputURL?.path) }
                }
                if case let .failed(msg) = job.status {
                    Button("Ver error") { showError = true }
                        .alert("Error", isPresented: $showError) { Button("Aceptar") {} } message: { Text(msg) }
                }
                Spacer()
                if !job.isActive {
                    Button("Quitar") { model.remove(job) }.buttonStyle(.borderless)
                }
            }
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder var statusBadge: some View {
        switch job.status {
        case .waiting: Label("En cola", systemImage: "hourglass").foregroundStyle(.secondary)
        case .running: Label("Procesando", systemImage: "gearshape.2").foregroundStyle(.blue)
        case .done: Label("Listo", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Label("Error", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
    }

    /// Avance total aproximado según la etapa real (pesos medidos en las pruebas del motor).
    func overall(stage: String, fraction: Double) -> Double {
        let order: [(Stage, Double)] = [(.decoding, 0.03), (.checking, 0.01), (.detectingSpeech, 0.06),
                                        (.diarizing, 0.32), (.transcribing, 0.45), (.recovering, 0.08), (.finishing, 0.05)]
        guard let st = Stage(rawValue: stage), let idx = order.firstIndex(where: { $0.0 == st }) else { return 0 }
        let before = order[..<idx].reduce(0) { $0 + $1.1 }
        return min(0.99, before + order[idx].1 * min(max(fraction, 0), 1))
    }

    func timeText(stage: String, fraction: Double) -> String {
        guard let s = job.startedAt else { return "" }
        let elapsed = Date().timeIntervalSince(s)
        let p = overall(stage: stage, fraction: fraction)
        var t = "Transcurrido \(Format.hms(elapsed))"
        if p > 0.1 { t += " · quedan ≈ \(Format.hms(max(0, elapsed / p - elapsed)))" }
        return t
    }
}
