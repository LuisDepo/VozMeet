import AVFoundation
import Foundation

/// Decodifica el audio de una grabación (MP4/M4A/WAV…) a 16 kHz mono, paquete por paquete.
///
/// Causa raíz que resuelve: las copias de Teams traen unos pocos paquetes AAC dañados y un índice
/// que declara más duración de la real. `AVAudioFile`/`AVAssetReader` con PCM abortan TODA la lectura
/// en el primer paquete malo (error -50), y por eso la v1 las daba por inservibles. Aquí cada paquete se
/// decodifica por separado; uno dañado se sustituye por silencio de su misma duración (el tiempo no se
/// desplaza) y se sigue. Resultado verificado contra ffmpeg: 45:53 vs 45:55 y 2:06:34 vs 2:06:37.
public struct DecodedAudio: Sendable {
    public let samples: [Float]
    public let sampleRate: Double
    public let declaredSeconds: Double
    public let badPackets: Int
    public let goodPackets: Int
    public let stopReason: String?

    public var seconds: Double { Double(samples.count) / sampleRate }
}

public enum TolerantAudioDecoder {
    public static let targetRate: Double = 16_000

    public static func decode(_ url: URL) async throws -> DecodedAudio {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw BenchError.message("El archivo no tiene pista de audio: \(url.lastPathComponent)")
        }
        let declared = try await asset.load(.duration).seconds
        guard let fd = try await track.load(.formatDescriptions).first,
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(fd)
        else { throw BenchError.message("Formato de audio desconocido") }
        var asbd = asbdPtr.pointee
        guard let inFmt = AVAudioFormat(streamDescription: &asbd) else {
            throw BenchError.message("Formato de audio no soportado")
        }
        let outFmt = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: targetRate, channels: 1, interleaved: false)!
        guard let converter = AVAudioConverter(from: inFmt, to: outFmt) else {
            throw BenchError.message("No se pudo crear el conversor de audio")
        }
        var cookieSize = 0
        if let cookie = CMAudioFormatDescriptionGetMagicCookie(fd, sizeOut: &cookieSize), cookieSize > 0 {
            converter.magicCookie = Data(bytes: cookie, count: cookieSize)
        }

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else {
            throw BenchError.message("No se pudo leer: \(reader.error?.localizedDescription ?? "?")")
        }

        let ratio = targetRate / inFmt.sampleRate
        let isCompressed = inFmt.streamDescription.pointee.mFormatID != kAudioFormatLinearPCM
        let framesPerPacket = max(Int(inFmt.streamDescription.pointee.mFramesPerPacket), 1)
        let silencePerBadPacket = Int((Double(framesPerPacket) * ratio).rounded())
        let maxPacket = 1 << 16
        let pcm = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: AVAudioFrameCount(8192 * max(ratio, 1)))!
        var samples: [Float] = []
        samples.reserveCapacity(Int(max(declared, 0) * targetRate) + 16_000)
        var good = 0, bad = 0

        if !isCompressed {
            // PCM (WAV): ningún paquete puede "dañarse"; basta con convertir por bloques.
            while let sb = output.copyNextSampleBuffer() {
                try appendPCM(sb, inFmt: inFmt, converter: converter, out: pcm, into: &samples)
                good += 1
            }
        } else {
            let comp = AVAudioCompressedBuffer(format: inFmt, packetCapacity: 1, maximumPacketSize: maxPacket)
            while let sb = output.copyNextSampleBuffer() {
                guard let block = CMSampleBufferGetDataBuffer(sb) else { continue }
                var descs: UnsafePointer<AudioStreamPacketDescription>?
                var descBytes = 0  // sizeOut va en BYTES, no en número de descriptores.
                CMSampleBufferGetAudioStreamPacketDescriptionsPtr(sb, packetDescriptionsPointerOut: &descs, sizeOut: &descBytes)
                let count = descBytes / MemoryLayout<AudioStreamPacketDescription>.stride
                guard let descs, count > 0 else { continue }
                for i in 0..<count {
                    let d = descs[i]
                    let size = Int(d.mDataByteSize)
                    guard size > 0, size <= maxPacket,
                          CMBlockBufferCopyDataBytes(
                            block, atOffset: Int(d.mStartOffset), dataLength: size, destination: comp.data) == noErr
                    else {
                        bad += 1
                        samples.append(contentsOf: repeatElement(0, count: silencePerBadPacket))
                        continue
                    }
                    comp.byteLength = UInt32(size)
                    comp.packetCount = 1
                    comp.packetDescriptions![0] = AudioStreamPacketDescription(
                        mStartOffset: 0, mVariableFramesInPacket: d.mVariableFramesInPacket, mDataByteSize: UInt32(size))
                    var fed = false
                    var err: NSError?
                    pcm.frameLength = 0
                    let status = converter.convert(to: pcm, error: &err) { _, st in
                        if fed { st.pointee = .noDataNow; return nil }
                        fed = true
                        st.pointee = .haveData
                        return comp
                    }
                    if status == .error || err != nil {
                        bad += 1
                        converter.reset()
                        samples.append(contentsOf: repeatElement(0, count: silencePerBadPacket))
                    } else {
                        good += 1
                        let n = Int(pcm.frameLength)
                        samples.append(contentsOf: UnsafeBufferPointer(start: pcm.floatChannelData![0], count: n))
                    }
                }
            }
        }
        // Al llegar al final real de los datos, un índice inflado produce "Invalid sample cursor": es el fin, no un fallo.
        let stop = reader.status == .failed ? reader.error?.localizedDescription : nil
        return DecodedAudio(
            samples: samples, sampleRate: targetRate, declaredSeconds: declared,
            badPackets: bad, goodPackets: good, stopReason: stop)
    }

    private static func appendPCM(
        _ sb: CMSampleBuffer, inFmt: AVAudioFormat, converter: AVAudioConverter, out: AVAudioPCMBuffer,
        into samples: inout [Float]
    ) throws {
        let n = CMSampleBufferGetNumSamples(sb)
        guard n > 0, let inBuf = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: AVAudioFrameCount(n)) else { return }
        inBuf.frameLength = AVAudioFrameCount(n)
        CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(n), into: inBuf.mutableAudioBufferList)
        let cap = AVAudioFrameCount(Double(n) * out.format.sampleRate / inFmt.sampleRate) + 64
        let dst = AVAudioPCMBuffer(pcmFormat: out.format, frameCapacity: cap)!
        var fed = false
        var err: NSError?
        _ = converter.convert(to: dst, error: &err) { _, st in
            if fed { st.pointee = .noDataNow; return nil }
            fed = true
            st.pointee = .haveData
            return inBuf
        }
        if let err { throw err }
        samples.append(contentsOf: UnsafeBufferPointer(start: dst.floatChannelData![0], count: Int(dst.frameLength)))
    }

    /// Escribe muestras 16 kHz mono como WAV PCM 16 bits.
    public static func writeWAV(_ samples: ArraySlice<Float>, to url: URL, sampleRate: Double = targetRate) throws {
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ]
        try? FileManager.default.removeItem(at: url)
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count))!
        buf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            buf.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
        }
        try file.write(from: buf)
    }
}

public enum BenchError: Error, CustomStringConvertible {
    case message(String)
    public var description: String { if case .message(let m) = self { return m }; return "" }
}
