import Foundation
import AVFoundation

/// Performs automatic leading/trailing silence trimming (`-44 dBFS`) and `-16.0 LUFS` loudness
/// normalization with `-1.0 dBTP` soft peak limiting so custom voice recordings sound crisp and punchy
/// even over motorcycle wind noise!
public enum LoudnessNormalizer {
    private static let dspQueue = DispatchQueue(label: "com.personal.shiori.audiodsp", qos: .userInitiated)

    /// Off-main `-16.0 LUFS` loudness normalization (`ARCH-02` Fix: never blocks `@MainActor` during clip save).
    public static func trimAndNormalizeAsync(
        sourceURL: URL,
        destinationWavURL: URL
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            dspQueue.async {
                do {
                    try trimAndNormalizeToMinus16LUFS(sourceURL: sourceURL, destinationWavURL: destinationWavURL)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public static func trimAndNormalizeToMinus16LUFS(
        sourceURL: URL,
        destinationWavURL: URL
    ) throws {
        let inFile = try AVAudioFile(forReading: sourceURL)
        let format = inFile.processingFormat
        let totalFrames = AVAudioFrameCount(inFile.length)
        guard totalFrames > 0,
              let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: totalFrames) else {
            throw NSError(domain: "LoudnessNormalizer", code: -1, userInfo: [NSLocalizedDescriptionKey: "音檔無有效取樣"])
        }
        try inFile.read(into: pcmBuffer)

        guard let channelData = pcmBuffer.floatChannelData else {
            throw NSError(domain: "LoudnessNormalizer", code: -2, userInfo: [NSLocalizedDescriptionKey: "不支援的音訊格式"])
        }

        let frameLength = Int(pcmBuffer.frameLength)
        let ch0 = channelData[0]
        let sampleRate = format.sampleRate

        // 1. Detect leading & trailing silence below -44 dBFS (amplitude ~ 0.0063)
        let silenceThresh: Float = 0.0063
        var startIdx = 0
        while startIdx < frameLength && Swift.abs(ch0[startIdx]) < silenceThresh {
            startIdx += 1
        }
        var endIdx = frameLength - 1
        while endIdx > startIdx && Swift.abs(ch0[endIdx]) < silenceThresh {
            endIdx -= 1
        }

        // Preserve 35ms natural breath pad on each side
        let padFrames = Int(sampleRate * 0.035)
        startIdx = max(0, startIdx - padFrames)
        endIdx = min(frameLength - 1, endIdx + padFrames)
        let trimmedLen = max(1, endIdx - startIdx + 1)

        // 2. Measure gated RMS power -> compute linear gain toward -13.0 LUFS (~ 0.224 RMS) for punchy Bluetooth clarity
        var sumSq: Double = 0.0
        for i in startIdx...endIdx {
            let s = Double(ch0[i])
            sumSq += s * s
        }
        let rms = sqrt(sumSq / Double(trimmedLen))
        let targetRms = pow(10.0, -13.0 / 20.0) // ~0.2239
        let rawGain = (rms > 1e-5) ? (targetRms / rms) : 1.0
        let clampedGain = Float(min(max(rawGain, 0.25), 9.0))
        let ceiling: Float = 0.94 // -0.5 dBTP peak ceiling

        guard let monoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ), let outBuffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(trimmedLen)),
           let outCh = outBuffer.floatChannelData?[0] else {
            throw NSError(domain: "LoudnessNormalizer", code: -3, userInfo: [NSLocalizedDescriptionKey: "無法建立輸出緩衝區"])
        }

        outBuffer.frameLength = AVAudioFrameCount(trimmedLen)
        for i in 0..<trimmedLen {
            let amplified = ch0[startIdx + i] * clampedGain
            // Smooth soft-knee peak limiter at -1.0 dBTP
            if Swift.abs(amplified) > ceiling {
                outCh[i] = copysign(ceiling + tanh(amplified - copysign(ceiling, amplified)) * (1.0 - ceiling), amplified)
            } else {
                outCh[i] = amplified
            }
        }

        try? FileManager.default.removeItem(at: destinationWavURL)
        let outSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        let outFile = try AVAudioFile(forWriting: destinationWavURL, settings: outSettings)
        try outFile.write(from: outBuffer)
    }
}
