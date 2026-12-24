import SwiftUI
import UserNotifications

/// One camera's alarm.
struct AlarmSettingsView: View {
    let camera: Camera
    let server: FrigateServer
    @Binding var settings: AlarmSettings

    @Environment(\.dismiss) private var dismiss
    @State private var notificationsDenied = false
    private var alarm: DropoutAlarm { .shared }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Alarm", isOn: $settings.isOn)
                        .accessibilityIdentifier("alarm.on")
                } footer: {
                    Text("Sounds an alarm if \(camera.displayName) disconnects while being viewed live.")
                }
                if settings.isOn {
                    Section {
                        Stepper(value: $settings.seconds, in: AlarmSettings.secondsRange, step: 5) {
                            LabeledContent("Threshold") {
                                Text("\(settings.seconds) seconds").monospacedDigit()
                            }
                        }
                        .accessibilityIdentifier("alarm.seconds")
                    } footer: {
                        Text("""
                        How long the stream needs to disconnect before the alarm sounds. Pauses \
                        or gaps of a few seconds are normal on Wi-Fi, so a very short threshold \
                        may cause false alarms.
                        """)
                    }
                    Section {
                        Toggle("Trigger for Audio Loss", isOn: $settings.includesSound)
                    } footer: {
                        Text("""
                        Triggers the alarm if the audio feed drops off for longer than the \
                        threshold, even if the video feed is still working.
                        """)
                    }
                    Section {
                        Button(
                            alarm.isTesting ? "Stop" : "Test Alarm",
                            systemImage: alarm.isTesting ? "stop.fill" : "speaker.wave.3.fill"
                        ) { alarm.toggleTest() }
                            .accessibilityIdentifier("alarm.test")
                    } footer: {
                        Text("The alarm is as loud as this device's volume, even in silent mode.")
                    }
                    if notificationsDenied {
                        Section {
                            Label(
                                "Notifications are off, so there's no warning if iOS closes the app. Turn them on in Settings.",
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .foregroundStyle(.orange)
                            Button("Open Settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("\(camera.displayName) Alarm")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("alarm.done")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onChange(of: settings) { settings.save(for: camera, on: server) }
        .task(id: settings.isOn) {
            alarm.endTest()
            if settings.isOn { notificationsDenied = await !DropoutAlarm.requestPermission() }
        }
        .onDisappear { alarm.endTest() }
    }
}
