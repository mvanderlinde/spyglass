import Foundation
import Testing
@testable import Spyglass

struct FrigateConfigTests {
    private func cameras(_ json: String) throws -> [Camera] {
        try JSONDecoder().decode(FrigateConfig.self, from: Data(json.utf8)).enabledCameras
    }

    @Test func sortsNamesAndFiltersCameras() throws {
        let result = try cameras("""
        {"go2rtc": {"streams": {"front_door": ["rtsp://u:p@cam"], "attic": "rtsp://cam"}},
         "cameras": {
          "hidden": {"enabled": false},
          "garage": {"enabled": true, "ui": {"order": 1}},
          "front_door": {"enabled": true, "ui": {"order": 0},
            "detect": {"width": 640, "height": 480},
            "live": {"streams": {"Sub": "missing", "Main": "front_door"}}},
          "attic": {"enabled": true, "friendly_name": "The Attic", "ui": {"order": 0}}
        }}
        """)
        #expect(result.map(\.displayName) == ["Front Door", "The Attic", "Garage"])
        #expect(result[0].liveStreams == ["front_door"])
        #expect(result[0].wallStream == "front_door")
        #expect(result[0].aspectRatio == 640.0 / 480.0)
        #expect(result[1].aspectRatio == 16.0 / 9.0)
    }

    @Test func picksTheLighterStreamForTheWall() throws {
        let result = try cameras("""
        {"go2rtc": {"streams": {"yard": "a", "yard_sub": "b"}},
         "cameras": {"yard": {"live": {"streams": {"Stream 1": "yard_sub", "Stream 2": "yard"}}}}}
        """)
        #expect(result[0].liveStreams == ["yard", "yard_sub"])
        #expect(result[0].wallStream == "yard_sub")
        #expect(!FrigateConfig.isLight("subway_entrance"))
    }

    @Test func worksWithoutGo2RTC() throws {
        let result = try cameras(
            #"{"cameras": {"a": {"live": {"streams": {"Main": "a"}}}}}"#
        )
        #expect(result.count == 1)
        #expect(result[0].liveStreams.isEmpty)
    }
}
