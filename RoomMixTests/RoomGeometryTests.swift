import CoreGraphics
import CoreAudio
import Testing
@testable import RoomMix

struct RoomGeometryTests {
    private let outer: CGFloat = 200

    @Test(arguments: zip([Float(1), 2, 4, 8], [CGFloat(50), 100, 150, 200]))
    func ringsAreEvenlySpaced(meters: Float, expected: CGFloat) {
        #expect(abs(RoomGeometry.radius(forDistance: meters, outer: outer) - expected) < 0.001)
    }

    @Test func radiusClampsToRange() {
        #expect(RoomGeometry.radius(forDistance: 0.1, outer: outer) == 0)
        #expect(RoomGeometry.radius(forDistance: 50, outer: outer) == outer)
        #expect(RoomGeometry.distance(forRadius: -10, outer: outer) == RoomGeometry.minDistance)
        #expect(RoomGeometry.distance(forRadius: 999, outer: outer) == RoomGeometry.maxDistance)
    }

    @Test(arguments: [Float(0.5), 0.8, 1, 3, 5.5, 8])
    func distanceRoundTrip(meters: Float) {
        let radius = RoomGeometry.radius(forDistance: meters, outer: outer)
        #expect(abs(RoomGeometry.distance(forRadius: radius, outer: outer) - meters) < 0.001)
    }

    /// Вверх на канвасе = вперёд (−Z), вправо = +X, вниз = сзади (+Z).
    @Test func screenDirectionsMapToAVAudio3D() {
        let front = RoomGeometry.position(forOffset: CGSize(width: 0, height: -100), outer: outer, height: 0)
        #expect(abs(front.x) < 1e-5 && abs(front.z + 2) < 1e-4)
        let right = RoomGeometry.position(forOffset: CGSize(width: 50, height: 0), outer: outer, height: 0)
        #expect(abs(right.x - 1) < 1e-4 && abs(right.z) < 1e-5)
        let behind = RoomGeometry.position(forOffset: CGSize(width: 0, height: 150), outer: outer, height: 0)
        #expect(abs(behind.z - 4) < 1e-3)
    }

    @Test func offsetRoundTripKeepsAngleAndHeight() {
        let original = RoomPosition(x: -1.5, y: 0.75, z: 2)
        let offset = RoomGeometry.offset(for: original, outer: outer)
        let back = RoomGeometry.position(forOffset: offset, outer: outer, height: original.y)
        #expect(abs(back.x - original.x) < 1e-3)
        #expect(abs(back.z - original.z) < 1e-3)
        #expect(back.y == original.y)
    }

    @Test func centerPointsForward() {
        let position = RoomGeometry.position(forOffset: .zero, outer: outer, height: 0)
        #expect(position.x == 0 && position.z == -RoomGeometry.minDistance)
    }

    @Test func heightStepsAndClamps() {
        #expect(RoomGeometry.height(0, steppedBy: 1) == 0.25)
        #expect(RoomGeometry.height(0.25, steppedBy: -3) == -0.5)
        #expect(RoomGeometry.height(1.9, steppedBy: 5) == RoomGeometry.maxHeight)
        #expect(RoomGeometry.height(-1.9, steppedBy: -5) == RoomGeometry.minHeight)
        #expect(RoomGeometry.clampHeight(9) == RoomGeometry.maxHeight)
    }

    @Test func initialPositionsAreSpreadAt2m() {
        let positions = (0..<11).map(RoomGeometry.initialPosition(index:))
        for position in positions {
            #expect(abs(position.horizontalDistance - RoomGeometry.defaultDistance) < 1e-4)
            #expect(position.y == 0)
        }
        // Первые два - симметрично слева и справа впереди.
        #expect(positions[0].x < 0 && positions[1].x > 0 && positions[0].z < 0)
        #expect(abs(positions[0].x + positions[1].x) < 1e-4)
        // Все 11 азимутов разные; 11-й - строго сзади.
        for i in positions.indices {
            for j in positions.indices where j > i {
                let dx = positions[i].x - positions[j].x, dz = positions[i].z - positions[j].z
                #expect((dx * dx + dz * dz).squareRoot() > 0.5)
            }
        }
        #expect(abs(positions[10].x) < 1e-4 && positions[10].z > 1.99)
    }
}

struct PositionSmootherTests {
    @Test func stepMovesTowardTargetAndSnaps() {
        let from = RoomPosition(x: 0, y: 0, z: -2)
        let to = RoomPosition(x: 2, y: 1, z: 0)
        let a = PositionSmoother.coefficient
        #expect(a > 0.5 && a < 1)
        var current = from
        var steps = 0
        while current != to && steps < 100 {
            current = PositionSmoother.step(from: current, to: to, coefficient: a)
            steps += 1
        }
        #expect(current == to)
        // 10-20 мс сглаживания: при 120 Гц до цели - не больше ~5 шагов (~40 мс до точного совпадения).
        #expect(steps <= 5)
        let first = PositionSmoother.step(from: from, to: to, coefficient: a)
        #expect(first != to && first.x > 0)
    }
}

struct OutputKindTests {
    private let headphones = OutputKind.headphonesDataSource
    private let internalSpeaker: UInt32 = 0x6973_706B // 'ispk'

    @Test func classifiesTransports() {
        #expect(OutputKind.classify(transport: kAudioDeviceTransportTypeBluetooth, dataSource: nil) == .headphones)
        #expect(OutputKind.classify(transport: kAudioDeviceTransportTypeBluetoothLE, dataSource: nil) == .headphones)
        #expect(OutputKind.classify(transport: kAudioDeviceTransportTypeBuiltIn, dataSource: headphones) == .headphones)
        #expect(OutputKind.classify(transport: kAudioDeviceTransportTypeBuiltIn, dataSource: internalSpeaker) == .speakers)
        #expect(OutputKind.classify(transport: kAudioDeviceTransportTypeBuiltIn, dataSource: nil) == .speakers)
        #expect(OutputKind.classify(transport: kAudioDeviceTransportTypeUSB, dataSource: nil) == .speakers)
        #expect(OutputKind.classify(transport: kAudioDeviceTransportTypeHDMI, dataSource: nil) == .speakers)
    }

    @Test func headphonesFourCC() {
        #expect(fourCC(OutputKind.headphonesDataSource) == "hdpn")
    }
}
