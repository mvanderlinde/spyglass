import Accessibility
import AVFoundation
import Observation
import UIKit
import UserNotifications

/// A camera that went away while it was being watched or listened to.
struct Dropout: Identifiable, Equatable {
    let id: String
    let camera: Camera
    var loss: StreamHealth.Loss
    let started: Date
    var ended: Date?
    var isSilenced = false

    var isRinging: Bool { ended == nil && !isSilenced }

    var title: String {
        let what = loss == .video ? "video" : "sound"
        return ended == nil
            ? "\(camera.displayName) has no \(what)" : "\(camera.displayName) is back"
    }

    var detail: String {
        let time = started.formatted(date: .omitted, time: .shortened)
        guard let ended else { return "Since \(time)" }
        let length = Duration.seconds(ended.timeIntervalSince(started).rounded())
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
        return "Dropped out at \(time) for \(length)"
    }
}

/// Watches every camera that's playing live and has its alarm turned on.
///
/// Two things guard against the alarm itself failing while the screen is locked. iOS suspends
/// an app that goes quiet, which is just what a lost camera causes, so silence is played to
/// stay awake. And a notification is always waiting a little way ahead, and keeps being put
/// off, so iOS delivers it if the app is ever closed or stuck.
@MainActor @Observable
final class DropoutAlarm {
    static let shared = DropoutAlarm()

    private(set) var dropouts: [Dropout] = []
    private(set) var isTesting = false

    @ObservationIgnored private var players: [Watched] = []
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var lastCheck = ContinuousClock.now
    /// When each camera's waiting notification was last put off.
    @ObservationIgnored private var backups: [String: ContinuousClock.Instant] = [:]
    @ObservationIgnored private let tone = AlarmSound.tone()
    @ObservationIgnored private let silence = AlarmSound.silence()

    private struct Watched { weak var player: LivePlayer? }

    private static let backupInterval = Duration.seconds(5)
    private static let backupMargin = 20

    // MARK: - Watching

    func watch(_ player: LivePlayer) {
        guard !players.contains(where: { $0.player === player }) else { return }
        players.append(Watched(player: player))
        guard loop == nil else { return }
        lastCheck = .now
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.check()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// For when the user stops a camera, which isn't a dropout.
    func unwatch(_ player: LivePlayer) {
        players.removeAll { $0.player == nil || $0.player === player }
        // It may still be playing elsewhere, such as in picture-in-picture over the wall.
        if !players.contains(where: { $0.player?.alarmID == player.alarmID }) {
            forget(player.alarmID)
        }
        if players.isEmpty {
            loop?.cancel()
            loop = nil
        }
        updateSounds()
    }

    private func check() {
        let now = ContinuousClock.now
        // After being suspended, everything looks long gone. Give it a chance to come back.
        let wasSuspended = now - lastCheck > .seconds(10)
        lastCheck = now

        players.removeAll { $0.player == nil }
        // One camera can be playing in two places, and needs both to be well.
        for (id, copies) in Dictionary(grouping: players.compactMap(\.player), by: \.alarmID) {
            if wasSuspended { copies.forEach { $0.restartHealthCount() } }
            let camera = copies[0].camera, settings = copies[0].alarmSettings
            guard settings.isOn else {
                forget(id)
                continue
            }
            let losses = copies.compactMap {
                $0.health.loss(at: now, isListening: !$0.isMuted, settings: settings)
            }
            if let loss = losses.first(where: { $0 == .video }) ?? losses.first {
                lost(id, camera, loss)
            } else if copies.allSatisfy({
                $0.health.isWorking(at: now, isListening: !$0.isMuted, settings: settings)
            }) {
                recovered(id)
            }
            postponeBackup(id, camera, settings)
        }
        updateSounds()
    }

    private func forget(_ id: String) {
        dropouts.removeAll { $0.id == id && $0.ended == nil }
        guard backups.removeValue(forKey: id) != nil else { return }
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: [Self.backupID(id)])
    }

    private func lost(_ id: String, _ camera: Camera, _ loss: StreamHealth.Loss) {
        let index = dropouts.firstIndex { $0.id == id }
        if let index, dropouts[index].ended == nil {
            // Sound can be missed a moment before the picture is.
            if loss == .video { dropouts[index].loss = loss }
            return
        }
        let dropout = Dropout(id: id, camera: camera, loss: loss, started: .now)
        if let index { dropouts[index] = dropout } else { dropouts.append(dropout) }
        notify(dropout)
    }

    private func recovered(_ id: String) {
        guard let index = dropouts.firstIndex(where: { $0.id == id && $0.ended == nil })
        else { return }
        dropouts[index].ended = .now
        notify(dropouts[index])
    }

    // MARK: - Responding

    func silence(_ dropout: Dropout) {
        guard let index = dropouts.firstIndex(where: { $0.id == dropout.id }) else { return }
        if dropouts[index].ended == nil {
            dropouts[index].isSilenced = true
        } else {
            dropouts.remove(at: index)
        }
        updateSounds()
    }

    /// Lets the user hear how loud it is.
    func toggleTest() {
        isTesting.toggle()
        updateSounds()
    }

    func endTest() {
        isTesting = false
        updateSounds()
    }

    var isSounding: Bool { tone?.isPlaying ?? false }

    private func updateSounds() {
        let isRinging = isTesting || dropouts.contains(where: \.isRinging)
        set(tone, playing: isRinging)
        // Only needed where sound is what keeps the app running.
        set(silence, playing: players.contains {
            guard let player = $0.player else { return false }
            return !player.isMuted && player.alarmSettings.isOn
        })
    }

    private func set(_ sound: AVAudioPlayer?, playing: Bool) {
        guard let sound, sound.isPlaying != playing else { return }
        if playing {
            try? AVAudioSession.sharedInstance().setActive(true)
            sound.play()
        } else {
            sound.pause()
            sound.currentTime = 0
        }
    }

    // MARK: - Notifications

    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound])) ?? false
    }

    /// Explains the noise on the lock screen. The alarm itself makes the sound.
    private func notify(_ dropout: Dropout) {
        AccessibilityNotification.Announcement(dropout.title).post()
        guard UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = dropout.title
        content.body = dropout.detail
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: "dropout.\(dropout.id)", content: content, trigger: nil
        ))
    }

    private func postponeBackup(_ id: String, _ camera: Camera, _ settings: AlarmSettings) {
        if let last = backups[id], .now - last < Self.backupInterval { return }
        backups[id] = .now
        let content = UNMutableNotificationContent()
        content.title = "Spyglass stopped watching \(camera.displayName)"
        content.body = "Open the app to start again."
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: Self.backupID(id), content: content,
            trigger: UNTimeIntervalNotificationTrigger(
                timeInterval: Double(settings.seconds + Self.backupMargin), repeats: false
            )
        ))
    }

    private static func backupID(_ id: String) -> String { "backup.\(id)" }
}
