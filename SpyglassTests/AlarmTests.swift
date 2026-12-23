import AVFoundation
import Foundation
import Network
import Testing
@testable import Spyglass

struct AlarmSettingsTests {
    private let camera = Camera(
        id: "yard", displayName: "Yard", aspectRatio: 1, liveStreams: [], wallStream: nil
    )

    @Test func remembersEachCameraSeparately() throws {
        let defaults = try #require(UserDefaults(suiteName: "spyglass.tests.\(UUID().uuidString)"))
        let server = FrigateServer(baseURL: try #require(URL(string: "http://home:5000")))
        let other = Camera(
            id: "door", displayName: "Door", aspectRatio: 1, liveStreams: [], wallStream: nil
        )
        let settings = AlarmSettings(isOn: true, seconds: 40, includesSound: false)
        settings.save(for: camera, on: server, to: defaults)
        #expect(AlarmSettings.load(for: camera, on: server, from: defaults) == settings)
        #expect(!AlarmSettings.load(for: other, on: server, from: defaults).isOn)
    }

    @Test func noticesWhatIsMissing() {
        let start = ContinuousClock.now
        var health = StreamHealth(now: start)
        let settings = AlarmSettings(isOn: true, seconds: 15)
        func loss(_ seconds: Int, listening: Bool = true, _ settings: AlarmSettings) -> StreamHealth.Loss? {
            health.loss(at: start + .seconds(seconds), isListening: listening, settings: settings)
        }
        #expect(loss(14, settings) == nil)
        #expect(loss(15, settings) == .video)

        health.gotVideo(at: start + .seconds(20))
        #expect(loss(20, settings) == .sound)
        #expect(loss(20, listening: false, settings) == nil)
        #expect(loss(20, AlarmSettings(isOn: true, seconds: 15, includesSound: false)) == nil)
        #expect(loss(20, AlarmSettings(isOn: true, seconds: 30)) == nil)
    }

    @Test func onlyRealArrivalsCountAsComingBack() {
        let start = ContinuousClock.now, settings = AlarmSettings(isOn: true, seconds: 15)
        var health = StreamHealth(now: start)
        func works(_ seconds: Int, listening: Bool = true) -> Bool {
            health.isWorking(at: start + .seconds(seconds), isListening: listening, settings: settings)
        }
        #expect(!works(0), "Nothing has arrived yet")
        health.gotVideo(at: start + .seconds(1))
        #expect(!works(1))
        #expect(works(1, listening: false))
        health.gotSound(at: start + .seconds(1))
        #expect(works(1))

        // Gone, but not for long enough to ring.
        #expect(!works(8))
        #expect(health.loss(at: start + .seconds(8), isListening: true, settings: settings) == nil)
        health.restartCount(at: start + .seconds(20))
        #expect(!works(20))
        #expect(health.loss(at: start + .seconds(30), isListening: true, settings: settings) == nil)
    }

    @Test func makesPlayableSounds() throws {
        let data = AlarmSound.wav(seconds: 0.5) { _ in 2 }
        let player = try AVAudioPlayer(data: data)
        #expect(abs(player.duration - 0.5) < 0.01)
    }
}

private let liveHost = ProcessInfo.processInfo.environment["SPYGLASS_SERVER"]

/// Passes connections on to the real server until it's told to cut them off.
private final class Cable: @unchecked Sendable {
    private let queue = DispatchQueue(label: "cable")
    private let listener: NWListener
    private let target: NWEndpoint
    private var connections: [NWConnection] = []
    private var isCut = false

    init(to host: String, port: UInt16) throws {
        target = .hostPort(host: .init(host), port: .init(rawValue: port)!)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        listener.start(queue: queue)
    }

    var port: UInt16? { listener.port?.rawValue }

    func setCut(_ cut: Bool) {
        queue.sync {
            isCut = cut
            if cut {
                connections.forEach { $0.cancel() }
                connections = []
            }
        }
    }

    func close() {
        setCut(true)
        listener.cancel()
    }

    private func accept(_ near: NWConnection) {
        guard !isCut else { return near.cancel() }
        let far = NWConnection(to: target, using: .tcp)
        connections += [near, far]
        near.start(queue: queue)
        far.start(queue: queue)
        pass(from: near, to: far)
        pass(from: far, to: near)
    }

    private func pass(from: NWConnection, to: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, done, error in
            if let data { to.send(content: data, completion: .contentProcessed { _ in }) }
            if error != nil {
                from.cancel()
                to.cancel()
            } else if done {
                // Lets anything still on its way arrive first.
                to.send(
                    content: nil, contentContext: .finalMessage, isComplete: true,
                    completion: .contentProcessed { _ in }
                )
            } else {
                self.pass(from: from, to: to)
            }
        }
    }
}

extension ServerTests {
@MainActor @Suite(.enabled(if: liveHost != nil))
struct DropoutAlarmTests {
    private func wait(_ limit: Int, until condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(limit)
        while !condition() {
            if .now > deadline { return false }
            try await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    /// Cuts a real camera off, then brings it back.
    @Test func ringsWhenACameraDropsAndStopsWhenItReturns() async throws {
        let host = try #require(liveHost)
        let address = try #require(FrigateServer.parseAddress(host))
        let direct = try await FrigateClient.connect(
            to: FrigateServer(baseURL: address), password: nil
        )
        let url = direct.server.baseURL
        let realHost = try #require(url.host())
        let cable = try Cable(to: realHost, port: UInt16(url.port ?? 80))
        defer { cable.close() }
        #expect(try await wait(5) { (cable.port ?? 0) != 0 })
        let server = FrigateServer(
            baseURL: try #require(URL(string: "http://127.0.0.1:\(cable.port ?? 0)"))
        )
        let client = FrigateClient(server: server, password: nil)
        let camera = try #require(try await client.cameras().first)

        let alarm = DropoutAlarm.shared
        let player = LivePlayer(camera: camera, stream: camera.liveStreams.first, client: client)
        player.isMuted = false
        player.start()
        defer { player.stop() }
        #expect(try await wait(30) { player.state == .live })
        // Only now, so a slow first connection doesn't count.
        AlarmSettings(isOn: true, seconds: 10).save(for: camera, on: server)
        #expect(try await !wait(12) { alarm.dropouts.contains { $0.id == player.alarmID } },
            "False alarm: \(player.state)")

        // Another copy of the camera, as when picture-in-picture is open over the wall.
        let copy = LivePlayer(camera: camera, stream: camera.liveStreams.first, client: client)
        copy.start()
        #expect(try await wait(30) { copy.state == .live })
        // It may have been slow enough to connect to set the alarm off by itself.
        #expect(try await wait(10) { !alarm.dropouts.contains(where: \.isRinging) })

        cable.setCut(true)
        #expect(try await wait(16) { alarm.isSounding }, "Never rang")
        let dropout = try #require(alarm.dropouts.first { $0.id == player.alarmID })
        #expect(dropout.isRinging)
        #expect(dropout.ended == nil)

        copy.stop()
        #expect(alarm.isSounding, "Closing one copy hid that the other was lost")

        // Still cut off, so it has to keep ringing.
        let ended = try await wait(4) { alarm.dropouts.first { $0.id == player.alarmID }?.ended != nil }
        #expect(!ended, "Said it was back when it was \(player.state)")
        #expect(alarm.isSounding)

        cable.setCut(false)
        #expect(try await wait(45) { alarm.dropouts.first { $0.id == player.alarmID }?.ended != nil })
        #expect(player.state == .live)
        #expect(!alarm.isSounding)
        if let ended = alarm.dropouts.first(where: { $0.id == player.alarmID }) { alarm.silence(ended) }
        #expect(!alarm.dropouts.contains { $0.id == player.alarmID })

        // Stopping on purpose shouldn't set it off.
        player.stop()
        #expect(try await !wait(12) { alarm.isSounding })
    }
}
}
