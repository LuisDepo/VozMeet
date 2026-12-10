import CoreML
import FluidAudio
import Foundation
import WhisperKit

/// Modelos que usa la medición de la Etapa 1. Todos se guardan bajo `Paths.models`.
public enum BenchModel: String, CaseIterable, Sendable {
    case parakeetUltra = "parakeet-ultra"
    case parakeetV3 = "parakeet-v3"
    case community1 = "community-1"
    case sileroVad = "silero-vad"
    case nemotron3 = "nemotron-3"
    case whisperTurbo = "whisper-turbo"

    public var label: String {
        switch self {
        case .parakeetUltra: return "Parakeet Ultra (transcripción)"
        case .parakeetV3: return "Parakeet v3, codificador int8-v2 (comparación)"
        case .community1: return "pyannote Community-1 offline (diarización + huellas)"
        case .sileroVad: return "Silero VAD v6.2.1"
        case .nemotron3: return "Nemotron 3 Diarization, preset offline (≤8 hablantes)"
        case .whisperTurbo: return "WhisperKit large-v3 turbo (comparación)"
        }
    }

    /// Variante de WhisperKit: la completa (no la comprimida de 632 MB).
    public static let whisperVariant = "openai_whisper-large-v3-v20240930_turbo"
}

public enum ModelFetcher {
    /// Descarga (si falta) y carga el modelo; devuelve una descripción breve de lo cargado.
    @discardableResult
    public static func fetchAndLoad(_ model: BenchModel) async throws -> String {
        try FileManager.default.createDirectory(at: Paths.models, withIntermediateDirectories: true)
        switch model {
        case .parakeetUltra:
            let dir = Paths.models.appendingPathComponent(Repo.parakeetUltra.folderName, isDirectory: true)
            _ = try await AsrModels.downloadAndLoad(to: dir, version: .ultra)
            return dir.path
        case .parakeetV3:
            // El codificador int8 por defecto tiene el error de tokens corruptos (FluidAudio #760).
            let dir = Paths.models.appendingPathComponent(Repo.parakeetV3.folderName, isDirectory: true)
            _ = try await AsrModels.downloadAndLoad(to: dir, version: .v3, encoderPrecision: .int8V2)
            return dir.path
        case .community1:
            _ = try await OfflineDiarizerModels.load(from: Paths.models)
            return Paths.models.appendingPathComponent(Repo.diarizer.folderName).path
        case .sileroVad:
            // VadManager agrega "Models" a la carpeta base.
            _ = try await VadManager(modelDirectory: Paths.appSupport)
            return Paths.models.appendingPathComponent(Repo.vad.folderName).path
        case .nemotron3:
            _ = try await Nemotron3Models.loadFromHuggingFace(config: .offline, cacheDirectory: Paths.models)
            return Paths.models.appendingPathComponent(Repo.nemotron3Diarization.folderName).path
        case .whisperTurbo:
            let folder = try await WhisperKit.download(
                variant: BenchModel.whisperVariant, downloadBase: Paths.whisperBase)
            let config = WhisperKitConfig(
                modelFolder: folder.path, tokenizerFolder: Paths.whisperBase, verbose: false,
                prewarm: false, load: true, download: false)
            _ = try await WhisperKit(config)
            return folder.path
        }
    }
}
