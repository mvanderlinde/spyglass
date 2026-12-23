import SwiftUI

/// Says which camera dropped out, over whatever else is on screen.
struct DropoutBanner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var alarm: DropoutAlarm { .shared }

    var body: some View {
        VStack(spacing: 8) {
            ForEach(alarm.dropouts) { dropout in
                HStack(spacing: 12) {
                    Image(systemName: dropout.ended == nil
                        ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(dropout.ended == nil ? .red : .green)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(dropout.title).font(.headline)
                        Text(dropout.detail).font(.footnote).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 0)
                    if dropout.ended != nil || dropout.isRinging {
                        Button(dropout.ended == nil ? "Silence" : "OK") { alarm.silence(dropout) }
                            .glassButton(prominent: dropout.ended == nil)
                            .accessibilityIdentifier("dropout.silence")
                    }
                }
                .padding(14)
                .glassSurface(in: .rect(cornerRadius: 24))
                .transition(
                    reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity)
                )
            }
        }
        .frame(maxWidth: 520)
        .padding(.horizontal, 12)
        .padding(.top, 52)
        .animation(.smooth, value: alarm.dropouts)
    }
}
