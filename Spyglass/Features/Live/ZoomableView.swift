import SwiftUI

/// Pinch to zoom, drag to pan, and double-tap to jump in or out.
struct ZoomableView<Content: View>: View {
    let onTap: () -> Void
    @ViewBuilder let content: Content

    @State private var zoom = Zoom()
    @State private var base = Zoom()

    var body: some View {
        GeometryReader { geometry in
            content
                .scaleEffect(zoom.scale)
                .offset(zoom.offset)
                .frame(width: geometry.size.width, height: geometry.size.height)
                .contentShape(.rect)
                .gesture(magnify(in: geometry.size))
                .simultaneousGesture(
                    pan(in: geometry.size), isEnabled: zoom.scale > 1
                )
                .onTapGesture(count: 2) { location in
                    withAnimation(.smooth) {
                        zoom = zoom.scale > 1
                            ? Zoom()
                            : Zoom().scaled(to: 2.5, around: location, in: geometry.size)
                    }
                    base = zoom
                }
                .onTapGesture(perform: onTap)
        }
        .clipped()
    }

    private func magnify(in size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged {
                zoom = base.scaled(
                    to: base.scale * $0.magnification, around: $0.startLocation, in: size
                )
            }
            .onEnded { _ in base = zoom }
    }

    private func pan(in size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { zoom = base.moved(by: $0.translation, in: size) }
            .onEnded { _ in base = zoom }
    }
}

extension View {
    /// Uses the whole screen, but on iPad stays clear of the sidebar, which would cover video.
    func fillsScreenBesideSidebar() -> some View {
        ignoresSafeArea(
            edges: UIDevice.current.userInterfaceIdiom == .pad ? .vertical : .all
        )
        .background(Color.black.ignoresSafeArea())
    }
}

struct Zoom: Equatable {
    static var limits: ClosedRange<CGFloat> { 1 ... 6 }

    var scale: CGFloat = 1
    var offset = CGSize.zero

    /// Keeps the point under the fingers in place.
    func scaled(to newScale: CGFloat, around point: CGPoint, in size: CGSize) -> Zoom {
        let scale = min(max(newScale, Self.limits.lowerBound), Self.limits.upperBound)
        let x = point.x - size.width / 2, y = point.y - size.height / 2
        let ratio = scale / self.scale
        return Zoom(scale: scale, offset: CGSize(
            width: x - (x - offset.width) * ratio,
            height: y - (y - offset.height) * ratio
        )).clamped(in: size)
    }

    func moved(by translation: CGSize, in size: CGSize) -> Zoom {
        Zoom(scale: scale, offset: CGSize(
            width: offset.width + translation.width,
            height: offset.height + translation.height
        )).clamped(in: size)
    }

    private func clamped(in size: CGSize) -> Zoom {
        let x = size.width * (scale - 1) / 2, y = size.height * (scale - 1) / 2
        return Zoom(scale: scale, offset: CGSize(
            width: min(max(offset.width, -x), x),
            height: min(max(offset.height, -y), y)
        ))
    }
}
