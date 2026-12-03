import AVFAudio
import Synchronization
import Testing
@testable import RoomMix

/// Граф комнаты на настоящем `SpatialEngine` в offline-рендере. Регрессия: ветка, подключённая
/// к Environment на работающем движке, переставала опрашиваться - источник молчал навсегда.
@MainActor
struct SpatialEngineRoomTests {
    private static let sampleRate = 48_000.0
    private static let blockFrames: AVAudioFrameCount = 512
    private let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!

    /// Сколько раз движок опросил ноду.
    private final class Pulls: Sendable {
        let count = Atomic<Int>(0)
        var value: Int { count.load(ordering: .relaxed) }
    }

    /// Синус 1 кГц в оба канала.
    private func makeTone(_ pulls: Pulls) -> AVAudioSourceNode {
        let step = Float(2 * Double.pi * 1_000 / Self.sampleRate)
        return AVAudioSourceNode(format: format) { _, _, frames, output in
            let start = pulls.count.wrappingAdd(1, ordering: .relaxed).oldValue
            for buffer in UnsafeMutableAudioBufferListPointer(output) {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                for i in 0..<Int(frames) { data[i] = 0.5 * sin(step * Float(start * Int(frames) + i)) }
            }
            return noErr
        }
    }

    private func render(_ engine: SpatialEngine, blocks: Int) throws -> (left: Float, right: Float) {
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: Self.blockFrames))
        var result: (Float, Float) = (0, 0)
        for _ in 0..<blocks {
            let status = try engine.renderOffline(Self.blockFrames, to: buffer)
            #expect(status == .success)
            let channels = try #require(buffer.floatChannelData)
            func rms(_ c: Int) -> Float {
                var sum: Float = 0
                for i in 0..<Int(buffer.frameLength) { sum += channels[c][i] * channels[c][i] }
                return (sum / Float(max(1, buffer.frameLength))).squareRoot()
            }
            result = (rms(0), rms(1))
        }
        return result
    }

    @Test func roomBranchKeepsPullingAfterLiveSwitches() throws {
        let engine = try SpatialEngine(offlineFormat: format)
        let pullsA = Pulls()
        let left = RoomPosition(x: -2, y: 0, z: 0)
        try engine.attach(id: "a", node: makeTone(pullsA), format: format, stream: nil, mode: .mixer, position: left)
        _ = try render(engine, blocks: 5)

        // Микшер -> Комната на работающем движке.
        try engine.setMode(id: "a", .room)
        var before = pullsA.value
        let room = try render(engine, blocks: 20)
        #expect(pullsA.value > before, "ветка комнаты не опрашивается")
        #expect(room.left > 0.01)
        #expect(room.left > room.right * 1.5, "источник слева должен быть громче слева")

        // Туда-обратно.
        try engine.setMode(id: "a", .mixer)
        _ = try render(engine, blocks: 5)
        try engine.setMode(id: "a", .room)
        before = pullsA.value
        _ = try render(engine, blocks: 10)
        #expect(pullsA.value > before)

        // Второй источник сразу в комнату, пока первый уже там.
        let pullsB = Pulls()
        try engine.attach(
            id: "b", node: makeTone(pullsB), format: format, stream: nil, mode: .room,
            position: RoomPosition(x: 2, y: 0, z: 0)
        )
        let beforeA = pullsA.value, beforeB = pullsB.value
        _ = try render(engine, blocks: 10)
        #expect(pullsA.value > beforeA)
        #expect(pullsB.value > beforeB)
        engine.stop()
    }

    /// Компрессор "Фона", reverb и препятствие в цепочке не ломают опрос ветки комнаты.
    @Test func backgroundBranchKeepsPulling() throws {
        let engine = try SpatialEngine(offlineFormat: format)
        let pulls = Pulls()
        let behind = RoomPosition(x: 2, y: 0, z: 2.5)
        try engine.attach(id: "a", node: makeTone(pulls), format: format, stream: nil, mode: .room, position: behind)
        engine.setBackground(id: "a", true)
        engine.setBarrier(id: "a", .object)
        engine.setRoomAcoustics(RoomPreset.hall.acoustics)
        engine.setReverbCharacter(.mediumHall, shelfGain: RoomPreset.hall.acoustics.reverbHighShelfGain)
        var before = pulls.value
        let out = try render(engine, blocks: 20)
        #expect(pulls.value > before)
        #expect(max(out.left, out.right) > 0.001)

        // Смена пресета и выключение "Фона" на ходу.
        engine.setRoomAcoustics(RoomPreset.smallRoom.acoustics)
        engine.setReverbCharacter(.smallRoom, shelfGain: RoomPreset.smallRoom.acoustics.reverbHighShelfGain)
        engine.setBackground(id: "a", false)
        engine.setBarrier(id: "a", .wall)
        before = pulls.value
        _ = try render(engine, blocks: 10)
        #expect(pulls.value > before)
        engine.stop()
    }

    /// Наибольшая вторая разность левого канала за `blocks` блоков: у синуса 1 кГц она мала и постоянна,
    /// разрыв (щелчок) даёт всплеск. `change` вызывается перед каждым блоком.
    private func maxJump(_ engine: SpatialEngine, blocks: Int, change: (Int) -> Void) throws -> Float {
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: Self.blockFrames))
        var previous: (Float, Float)?
        var jump: Float = 0
        for block in 0..<blocks {
            change(block)
            _ = try engine.renderOffline(Self.blockFrames, to: buffer)
            let left = try #require(buffer.floatChannelData)[0]
            for i in 0..<Int(buffer.frameLength) {
                if let (a, b) = previous { jump = max(jump, abs(left[i] - 2 * b + a)) }
                previous = (previous?.1 ?? left[i], left[i])
            }
        }
        return jump
    }

    /// Регрессия 8b: «Эхо» на ходу меняло усиление фильтра хвоста - каждый тик сглаживания давал щелчок.
    /// Плавная часть помещения (`setRoomAcoustics`) должна звучать так же гладко, как неподвижная комната.
    @Test func roomSlidersDoNotClick() throws {
        let engine = try SpatialEngine(offlineFormat: format)
        try engine.attach(
            id: "a", node: makeTone(Pulls()), format: format, stream: nil, mode: .room,
            position: RoomPosition(x: 0, y: 0, z: -2)
        )
        _ = try render(engine, blocks: 40)
        let still = try maxJump(engine, blocks: 60) { _ in }
        let moving = try maxJump(engine, blocks: 60) { block in
            // Туда-обратно по обоим ползункам, шаг - как у тика сглаживания.
            let u = Float(block < 30 ? block : 60 - block) / 30
            engine.setRoomAcoustics(RoomAcoustics(size: 0.2 + 0.6 * u, echo: u))
        }
        engine.stop()
        #expect(still > 0)
        #expect(moving < still * 2, "всплеск \(moving) при фоне \(still)")
    }

    @Test func farSourceIsQuieter() throws {
        func level(at distance: Float) throws -> Float {
            let engine = try SpatialEngine(offlineFormat: format)
            try engine.attach(
                id: "a", node: makeTone(Pulls()), format: format, stream: nil, mode: .mixer,
                position: RoomPosition(x: 0, y: 0, z: -distance)
            )
            _ = try render(engine, blocks: 3)
            try engine.setMode(id: "a", .room)
            let out = try render(engine, blocks: 20)
            engine.stop()
            return max(out.left, out.right)
        }
        let near = try level(at: 1)
        let far = try level(at: 8)
        #expect(near > 0.01)
        #expect(far < near * 0.5)
    }

    /// Знак yaw слушателя AVAudio3D (на нём держится `HeadPose.listenerOrientation`):
    /// источник спереди, слушатель повернулся на yaw = +90° -> источник слева, значит yaw > 0 - вправо.
    @Test func listenerYawSign() throws {
        func output(yaw: Float) throws -> (left: Float, right: Float) {
            let engine = try SpatialEngine(offlineFormat: format)
            engine.setListenerOrientation(AVAudio3DAngularOrientation(yaw: yaw, pitch: 0, roll: 0))
            try engine.attach(
                id: "a", node: makeTone(Pulls()), format: format, stream: nil, mode: .room,
                position: RoomPosition(x: 0, y: 0, z: -2)
            )
            let out = try render(engine, blocks: 20)
            engine.stop()
            return out
        }
        let turnedRight = try output(yaw: 90)
        #expect(turnedRight.left > turnedRight.right * 1.5, "yaw +90°: источник спереди должен уйти влево")
        let turnedLeft = try output(yaw: -90)
        #expect(turnedLeft.right > turnedLeft.left * 1.5, "yaw −90°: источник спереди должен уйти вправо")
    }

    /// Ориентация, выставленная на работающем движке, применяется к уже созданному Environment.
    @Test func listenerOrientationAppliesLive() throws {
        let engine = try SpatialEngine(offlineFormat: format)
        try engine.attach(
            id: "a", node: makeTone(Pulls()), format: format, stream: nil, mode: .room,
            position: RoomPosition(x: 0, y: 0, z: -2)
        )
        let centered = try render(engine, blocks: 10)
        #expect(abs(centered.left - centered.right) < max(centered.left, centered.right) * 0.2)
        engine.setListenerOrientation(AVAudio3DAngularOrientation(yaw: 90, pitch: 0, roll: 0))
        let turned = try render(engine, blocks: 20)
        #expect(turned.left > turned.right * 1.5)
        engine.stop()
    }

    /// Смена устройства: все источники сняты, Environment выброшен - новый источник комнаты
    /// должен опрашиваться и звучать пространственно на свежем Environment.
    @Test func roomWorksAfterEnvironmentReset() throws {
        let engine = try SpatialEngine(offlineFormat: format)
        let left = RoomPosition(x: -2, y: 0, z: 0)
        try engine.attach(id: "a", node: makeTone(Pulls()), format: format, stream: nil, mode: .room, position: left)
        _ = try render(engine, blocks: 5)

        // Пока в комнате кто-то есть, Environment не трогается.
        engine.resetEnvironmentIfIdle()
        let pullsKept = Pulls()
        try engine.attach(id: "b", node: makeTone(pullsKept), format: format, stream: nil, mode: .room, position: left)
        _ = try render(engine, blocks: 5)
        #expect(pullsKept.value > 0)

        engine.detach(id: "a")
        engine.detach(id: "b")
        engine.resetEnvironmentIfIdle()

        let pulls = Pulls()
        try engine.attach(id: "c", node: makeTone(pulls), format: format, stream: nil, mode: .room, position: left)
        let room = try render(engine, blocks: 20)
        #expect(pulls.value > 0, "после сброса Environment ветка комнаты не опрашивается")
        #expect(room.left > 0.01)
        #expect(room.left > room.right * 1.5, "источник слева должен быть громче слева")
    }
}

/// Номинальные RT60 корзин (`ReverbCharacter.nominal`) - замер, а не паспорт: если Apple поменяет заводские
/// пресеты, выбор корзины по (V, RT60) поплывёт, и этот тест это покажет.
@MainActor
struct FactoryReverbTests {
    /// Импульс в Environment с полностью «мокрым» источником, T30 по интегралу Шрёдера.
    private func decayTime(_ character: ReverbCharacter) throws -> Double {
        let sampleRate = 48_000.0
        let stereo = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2))
        let mono = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let engine = AVAudioEngine()
        try engine.enableManualRenderingMode(.offline, format: stereo, maximumFrameCount: 4_096)
        let environment = AVAudioEnvironmentNode()
        let player = AVAudioPlayerNode()
        engine.attach(environment)
        engine.attach(player)
        try engine.connectNode(environment, to: engine.mainMixerNode, format: stereo)
        try engine.connectNode(player, to: environment, format: mono)
        environment.outputType = .headphones
        environment.reverbParameters.enable = true
        environment.reverbParameters.loadFactoryReverbPreset(character.factoryPreset)
        environment.reverbParameters.level = 0
        player.renderingAlgorithm = .HRTFHQ
        player.reverbBlend = 1
        player.position = AVAudio3DPoint(x: 0, y: 0, z: -2)

        let impulse = try #require(AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 64))
        impulse.frameLength = 64
        let samples = try #require(impulse.floatChannelData)[0]
        for i in 0..<64 { samples[i] = i == 0 ? 1 : 0 }
        try engine.start()
        player.scheduleBuffer(impulse)
        try player.playAudio()

        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: 4_096))
        var energy: [Double] = []
        while energy.count < Int(sampleRate * 4) {
            _ = try engine.renderOffline(4_096, to: buffer)
            let channels = try #require(buffer.floatChannelData)
            for i in 0..<Int(buffer.frameLength) {
                let l = Double(channels[0][i]), r = Double(channels[1][i])
                energy.append(l * l + r * r)
            }
        }
        engine.stop()

        // Интеграл Шрёдера: остаток энергии от момента t до конца.
        var remaining = energy
        for i in stride(from: remaining.count - 2, through: 0, by: -1) { remaining[i] += remaining[i + 1] }
        let total = remaining[0]
        guard total > 0 else { return 0 }
        func time(atDB db: Double) -> Double {
            let threshold = total * Foundation.pow(10, db / 10)
            return Double(remaining.firstIndex { $0 <= threshold } ?? remaining.count) / sampleRate
        }
        // T30: спад с −5 до −35 дБ, растянутый на 60 дБ.
        return (time(atDB: -35) - time(atDB: -5)) * 2
    }

    @Test(arguments: ReverbCharacter.allCases.filter { $0 != .outdoor })
    func factoryReverbDecay(character: ReverbCharacter) throws {
        let measured = try decayTime(character)
        let nominal = Double(character.nominal.rt60)
        #expect(abs(measured - nominal) <= nominal * 0.15, "\(character): замер \(measured) с, в таблице \(nominal) с")
    }

    @Test func outdoorHasNoRealTail() throws {
        #expect(try decayTime(.outdoor) < Double(ReverbCharacter.outdoor.nominal.rt60))
    }
}
