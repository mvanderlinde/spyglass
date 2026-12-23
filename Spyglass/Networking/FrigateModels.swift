import Foundation

struct Camera: Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    let aspectRatio: Double
    /// go2rtc stream names, best first. Empty when only snapshots are available.
    let liveStreams: [String]
}

/// The parts of `/api/config` the app uses.
struct FrigateConfig: Decodable, Sendable {
    let cameras: [String: CameraConfig]
    let go2rtc: Go2RTC?

    struct CameraConfig: Decodable, Sendable {
        let enabled: Bool?
        let friendlyName: String?
        let detect: Detect?
        let live: Live?
        let ui: UI?

        enum CodingKeys: String, CodingKey {
            case enabled, detect, live, ui
            case friendlyName = "friendly_name"
        }
    }

    struct Detect: Decodable, Sendable {
        let width: Double?
        let height: Double?
    }

    struct Live: Decodable, Sendable {
        let streams: [String: String]?
    }

    struct UI: Decodable, Sendable {
        let order: Int?
    }

    struct Go2RTC: Decodable, Sendable {
        let streamNames: Set<String>

        enum CodingKeys: String, CodingKey { case streams }

        /// Stream sources hold camera passwords, so only the names are read.
        private struct Ignored: Decodable { init(from decoder: any Decoder) {} }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let streams = try container.decodeIfPresent([String: Ignored].self, forKey: .streams)
            streamNames = Set((streams ?? [:]).keys)
        }
    }

    /// Enabled cameras in the order set in Frigate, then alphabetically.
    var enabledCameras: [Camera] {
        let available = go2rtc?.streamNames ?? []
        return cameras
            .filter { $0.value.enabled ?? true }
            .map { name, config in
                let streams = (config.live?.streams ?? [:])
                    .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
                    .map(\.value)
                    .filter(available.contains)
                var ratio = 16.0 / 9.0
                if let width = config.detect?.width, let height = config.detect?.height,
                   width > 0, height > 0 {
                    ratio = width / height
                }
                let camera = Camera(
                    id: name,
                    displayName: config.friendlyName.flatMap { $0.isEmpty ? nil : $0 }
                        ?? Self.prettified(name),
                    aspectRatio: ratio,
                    liveStreams: streams
                )
                return (order: config.ui?.order ?? 0, camera: camera)
            }
            .sorted {
                if $0.order != $1.order { return $0.order < $1.order }
                return $0.camera.displayName.localizedStandardCompare($1.camera.displayName)
                    == .orderedAscending
            }
            .map(\.camera)
    }

    static func prettified(_ name: String) -> String {
        name.split(whereSeparator: { $0 == "_" || $0 == "-" })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }
}
