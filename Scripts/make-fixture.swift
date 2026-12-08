#!/usr/bin/env swift
//
// make-fixture.swift — builds a reproducible multi-speaker test clip with macOS TTS.
//
// Each argument is one spoken turn: "voice|pauseSeconds|text". The pause is
// digital silence (RMS 0.0), which is what the silence detector should find.
// All pieces are rendered at 44.1kHz mono PCM so they can be concatenated by
// a plain buffer copy, then converted to AAC to match AudioRecorder's output.
//
// Usage:
//   Scripts/make-fixture.swift out.m4a \
//     "Eddy|@0|안녕하세요. 회의를 시작하겠습니다." \
//     "Flo|@5|네, 지난주 진행 상황부터 말씀드릴게요."
//
// Voice names come from `say -v '?'`.
//
import AVFoundation
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("✗ \(message)\n".utf8))
    exit(1)
}

let args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 2 else {
    fail("사용법: make-fixture.swift <출력.m4a> \"voice|pause|text\" ...")
}

let outputURL = URL(fileURLWithPath: args[0])
let sampleRate = 44_100.0

struct Turn {
    let voice: String
    let pause: Double
    let text: String
}

var turns: [Turn] = []
for spec in args.dropFirst() {
    let parts = spec.components(separatedBy: "|")
    guard parts.count >= 3 else { fail("잘못된 턴 형식: \(spec)") }
    turns.append(
        Turn(
            voice: parts[0],
            pause: Double(parts[1].replacingOccurrences(of: "@", with: "")) ?? 0,
            text: parts.dropFirst(2).joined(separator: "|")
        )
    )
}

let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("whispeep-fixture-\(UUID().uuidString)", isDirectory: true)
try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: scratch) }

let pcmSettings: [String: Any] = [
    AVFormatIDKey: kAudioFormatLinearPCM,
    AVSampleRateKey: sampleRate,
    AVNumberOfChannelsKey: 1,
    AVLinearPCMBitDepthKey: 16,
    AVLinearPCMIsFloatKey: false,
    AVLinearPCMIsBigEndianKey: false,
    AVLinearPCMIsNonInterleaved: false,
]

// ---------------------------------------------------------------- pieces
func renderSpeech(_ turn: Turn, to url: URL) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    process.arguments = [
        "-v", turn.voice,
        "-o", url.path,
        "--data-format=LEI16@44100",
        turn.text,
    ]
    do { try process.run() } catch { fail("say 실행 실패: \(error.localizedDescription)") }
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { fail("say 실패: \(turn.voice)") }
}

func renderSilence(seconds: Double, to url: URL) {
    guard let file = try? AVAudioFile(forWriting: url, settings: pcmSettings) else {
        fail("무음 파일 생성 실패")
    }
    let frames = AVAudioFrameCount(sampleRate * seconds)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else {
        fail("무음 버퍼 생성 실패")
    }
    buffer.frameLength = frames
    if let channel = buffer.floatChannelData?[0] {
        for i in 0..<Int(frames) { channel[i] = 0 }
    }
    try? file.write(from: buffer)
}

var pieces: [URL] = []
for (index, turn) in turns.enumerated() {
    if turn.pause > 0 {
        let url = scratch.appendingPathComponent(String(format: "s%02d.aiff", index))
        renderSilence(seconds: turn.pause, to: url)
        pieces.append(url)
    }
    let url = scratch.appendingPathComponent(String(format: "t%02d.wav", index))
    renderSpeech(turn, to: url)
    pieces.append(url)
}

// ---------------------------------------------------------------- concat
// `say` renders at 22.05kHz regardless of --data-format, so every piece goes
// through an AVAudioConverter and lands in one 44.1kHz mono float array.
func samples(of url: URL) -> [Float] {
    guard let input = try? AVAudioFile(forReading: url) else { return [] }
    let sourceFormat = input.processingFormat
    guard let target = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: sampleRate,
        channels: 1,
        interleaved: false
    ) else { return [] }

    let capacity = AVAudioFrameCount(input.length)
    guard capacity > 0,
          let inBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: capacity) else { return [] }
    try? input.read(into: inBuffer)
    guard inBuffer.frameLength > 0 else { return [] }

    if sourceFormat.sampleRate == sampleRate, sourceFormat.channelCount == 1 {
        guard let channel = inBuffer.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(inBuffer.frameLength)))
    }

    guard let converter = AVAudioConverter(from: sourceFormat, to: target) else { return [] }
    let ratio = sampleRate / sourceFormat.sampleRate
    let outCapacity = AVAudioFrameCount(Double(inBuffer.frameLength) * ratio) + 1024
    guard let outBuffer = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: outCapacity) else { return [] }

    var supplied = false
    var error: NSError?
    converter.convert(to: outBuffer, error: &error) { _, status in
        if supplied {
            status.pointee = .endOfStream
            return nil
        }
        supplied = true
        status.pointee = .haveData
        return inBuffer
    }
    guard error == nil, let channel = outBuffer.floatChannelData?[0] else { return [] }
    return Array(UnsafeBufferPointer(start: channel, count: Int(outBuffer.frameLength)))
}

var allSamples: [Float] = []
for piece in pieces {
    allSamples.append(contentsOf: samples(of: piece))
}
guard !allSamples.isEmpty else { fail("오디오를 만들지 못했습니다.") }

let combinedURL = scratch.appendingPathComponent("combined.caf")
guard let out = try? AVAudioFile(forWriting: combinedURL, settings: pcmSettings) else {
    fail("출력 파일 생성 실패")
}

let chunk = 44_100
var offset = 0
while offset < allSamples.count {
    let end = min(offset + chunk, allSamples.count)
    let frames = AVAudioFrameCount(end - offset)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: out.processingFormat, frameCapacity: frames) else { break }
    buffer.frameLength = frames
    if let channel = buffer.floatChannelData?[0] {
        for i in 0..<Int(frames) { channel[i] = allSamples[offset + i] }
    }
    try? out.write(from: buffer)
    offset = end
}

let totalFrames = allSamples.count

// ---------------------------------------------------------------- AAC
let convert = Process()
convert.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
convert.arguments = ["-f", "m4af", "-d", "aac", "-b", "128000", combinedURL.path, outputURL.path]
do { try convert.run() } catch { fail("afconvert 실행 실패") }
convert.waitUntilExit()
guard convert.terminationStatus == 0, FileManager.default.fileExists(atPath: outputURL.path) else {
    fail("AAC 변환 실패")
}

let seconds = Double(totalFrames) / sampleRate
print("✓ \(outputURL.lastPathComponent) — \(String(format: "%.1f", seconds))초, 턴 \(turns.count)개")
for (index, turn) in turns.enumerated() {
    print("  \(index + 1). \(turn.voice) (+\(turn.pause)s 침묵) \(turn.text.prefix(36))")
}
