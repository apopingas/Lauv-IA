import Foundation
import AVFoundation

/// Tonos minimalistas sintetizados en memoria (sin archivos externos) para Orión Live:
/// iniciar llamada, colgar y silenciar/activar micrófono.
@MainActor
final class LiveSounds {
    static let shared = LiveSounds()

    private var player: AVAudioPlayer?
    private let startTone: Data
    private let endTone: Data
    private let muteTone: Data
    private let unmuteTone: Data

    private init() {
        // Dos notas suaves ascendentes (C5 → E5): inicio cálido y minimalista
        startTone = Self.makeWav(notes: [
            (frequency: 523.25, start: 0.00, duration: 0.16, gain: 0.20),
            (frequency: 659.25, start: 0.08, duration: 0.22, gain: 0.22)
        ], totalDuration: 0.34)

        // Dos notas suaves descendentes (B4 → F#4): colgar limpio y discreto
        endTone = Self.makeWav(notes: [
            (frequency: 493.88, start: 0.00, duration: 0.13, gain: 0.18),
            (frequency: 369.99, start: 0.07, duration: 0.20, gain: 0.18)
        ], totalDuration: 0.30)

        // Toque corto grave al silenciar micrófono
        muteTone = Self.makeWav(notes: [
            (frequency: 370.0, start: 0.00, duration: 0.08, gain: 0.18)
        ], totalDuration: 0.10)

        // Toque corto agudo al reactivar micrófono
        unmuteTone = Self.makeWav(notes: [
            (frequency: 554.37, start: 0.00, duration: 0.08, gain: 0.18)
        ], totalDuration: 0.10)
    }

    func playCallStart() {
        play(startTone)
    }

    func playCallEnd() {
        play(endTone)
    }

    func playMute(isMuted: Bool) {
        play(isMuted ? muteTone : unmuteTone)
    }

    private func play(_ data: Data) {
        guard let audioPlayer = try? AVAudioPlayer(data: data) else { return }
        audioPlayer.volume = 0.85
        audioPlayer.prepareToPlay()
        player = audioPlayer
        audioPlayer.play()
    }

    // MARK: - Síntesis PCM16 WAV (44.1 kHz mono)

    private static func makeWav(
        notes: [(frequency: Double, start: Double, duration: Double, gain: Double)],
        totalDuration: Double
    ) -> Data {
        let sampleRate: Double = 44_100
        let sampleCount = Int(sampleRate * totalDuration)
        var pcm = [Int16](repeating: 0, count: sampleCount)

        for i in 0..<sampleCount {
            let t = Double(i) / sampleRate
            var sample = 0.0

            for note in notes {
                let localT = t - note.start
                guard localT >= 0, localT <= note.duration else { continue }
                let progress = localT / note.duration
                // Envolvente suave (ataque rápido de 8 ms + decaimiento exponencial) para evitar clics
                let attack = min(1.0, localT / 0.008)
                let decay = pow(1.0 - progress, 2.2)
                let envelope = attack * decay

                // Seno fundamental + un toque muy sutil de armónico para timbre cristalino
                let wave = sin(2.0 * .pi * note.frequency * localT)
                    + 0.15 * sin(2.0 * .pi * (note.frequency * 2.0) * localT)
                sample += wave * note.gain * envelope
            }

            let clamped = max(-1.0, min(1.0, sample))
            pcm[i] = Int16(clamped * 32_767.0)
        }

        return encodeWav(pcm: pcm, sampleRate: UInt32(sampleRate))
    }

    private static func encodeWav(pcm: [Int16], sampleRate: UInt32) -> Data {
        let dataSize = UInt32(pcm.count * 2)
        let chunkSize = 36 + dataSize
        let byteRate = sampleRate * 2
        var data = Data(capacity: Int(44 + dataSize))

        func appendUInt32(_ value: UInt32) {
            var le = value.littleEndian
            data.append(Data(bytes: &le, count: 4))
        }
        func appendUInt16(_ value: UInt16) {
            var le = value.littleEndian
            data.append(Data(bytes: &le, count: 2))
        }

        data.append(contentsOf: "RIFF".utf8)
        appendUInt32(chunkSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendUInt32(16)          // PCM subchunk size
        appendUInt16(1)           // PCM format
        appendUInt16(1)           // Mono
        appendUInt32(sampleRate)
        appendUInt32(byteRate)
        appendUInt16(2)           // Block align
        appendUInt16(16)          // Bits per sample
        data.append(contentsOf: "data".utf8)
        appendUInt32(dataSize)

        pcm.withUnsafeBufferPointer { buffer in
            data.append(UnsafeBufferPointer(
                start: UnsafeRawPointer(buffer.baseAddress!).assumingMemoryBound(to: UInt8.self),
                count: Int(dataSize)
            ))
        }
        return data
    }
}
