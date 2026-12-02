import AVFAudio
import Foundation
import Synchronization

/// tonegen - тестовый сигнал для ручной проверки позиций в комнате RoomMix.
///
///     tonegen [tone <Гц> | pink | clicks] [секунды]
///
/// Процесс появится в микшере RoomMix как отдельный источник "tonegen".

let usage = "usage: tonegen [tone <Hz> | pink | clicks] [seconds]   (default: clicks 30)"

func parse(_ arguments: [String]) -> (Signal, Double)? {
    var rest = arguments[...]
    var signal = Signal.clicks
    switch rest.first {
    case "tone":
        rest = rest.dropFirst()
        guard let hz = rest.first.flatMap(Double.init), hz > 20, hz < 20_000 else { return nil }
        signal = .tone(hz)
        rest = rest.dropFirst()
    case "pink":
        signal = .pink
        rest = rest.dropFirst()
    case "clicks":
        rest = rest.dropFirst()
    case nil:
        break
    default:
        if Double(rest.first ?? "") == nil { return nil }
    }
    let seconds = rest.first.flatMap(Double.init) ?? 30
    guard seconds > 0, seconds <= 3600, rest.count <= 1 else { return nil }
    return (signal, seconds)
}

guard let (kind, seconds) = parse(Array(CommandLine.arguments.dropFirst())) else {
    FileHandle.standardError.write(Data((usage + "\n").utf8))
    exit(64)
}

let engine = AVAudioEngine()
let sampleRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
guard sampleRate > 0, let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
    FileHandle.standardError.write(Data("tonegen: no output device\n".utf8))
    exit(1)
}

let state = UnsafeMutablePointer<GeneratorState>.allocate(capacity: 1)
state.initialize(to: GeneratorState(
    signal: kind,
    sampleRate: sampleRate,
    amplitude: 0.25, // −12 дБFS
    totalFrames: Int(seconds * sampleRate),
    fadeFrames: Int(0.01 * sampleRate)
))
let stop = UnsafeMutablePointer<Atomic<Bool>>.allocate(capacity: 1)
stop.initialize(to: Atomic(false))
let node = Generator.makeNode(GeneratorPointer(state: state, stop: stop), format: format)
engine.attach(node)

do {
    try engine.connectNode(node, to: engine.mainMixerNode, format: format)
    try engine.start()
} catch {
    FileHandle.standardError.write(Data("tonegen: \(error)\n".utf8))
    exit(1)
}
print("tonegen: \(kind) for \(seconds) s at \(Int(sampleRate)) Hz, Ctrl-C to stop")

// Ctrl-C: огибающая уводит сигнал в ноль за 10 мс, потом выходим.
var deadline = Date(timeIntervalSinceNow: seconds + 0.2)
signal(SIGINT, SIG_IGN)
let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
interrupt.setEventHandler {
    MainActor.assumeIsolated {
        stop.pointee.store(true, ordering: .relaxed)
        deadline = min(deadline, Date(timeIntervalSinceNow: 0.1))
    }
}
interrupt.resume()

// Огибающая сама уводит сигнал в ноль к концу; запас - на буфер устройства.
while Date() < deadline {
    _ = RunLoop.main.run(mode: .default, before: min(deadline, Date(timeIntervalSinceNow: 0.05)))
}
engine.stop()
state.deinitialize(count: 1)
state.deallocate()
stop.deinitialize(count: 1)
stop.deallocate()
