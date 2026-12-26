import AVFoundation
import SwiftUI
import UIKit

/// Hosts an `AVSampleBufferDisplayLayer` inside a `UIView` subclass that keeps the
/// layer bounds synchronized during every Auto Layout pass so Picture-in-Picture
/// can initialize reliably with non-zero dimensions.
struct PiPLayerView: UIViewRepresentable {
    let displayLayer: AVSampleBufferDisplayLayer
    var onLayoutReady: (() -> Void)?

    func makeUIView(context: Context) -> PiPContainerView {
        let view = PiPContainerView(displayLayer: displayLayer)
        view.onLayoutReady = onLayoutReady
        return view
    }

    func updateUIView(_ uiView: PiPContainerView, context: Context) {
        uiView.onLayoutReady = onLayoutReady
        uiView.attachIfNeeded(displayLayer)
    }
}

final class PiPContainerView: UIView {
    private weak var hostedLayer: AVSampleBufferDisplayLayer?
    private var hasNotifiedLayout = false
    var onLayoutReady: (() -> Void)?

    init(displayLayer: AVSampleBufferDisplayLayer) {
        super.init(frame: .zero)
        backgroundColor = .clear
        clipsToBounds = true
        attachIfNeeded(displayLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func attachIfNeeded(_ displayLayer: AVSampleBufferDisplayLayer) {
        if hostedLayer !== displayLayer || displayLayer.superlayer !== layer {
            displayLayer.removeFromSuperlayer()
            layer.addSublayer(displayLayer)
            hostedLayer = displayLayer
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let hostedLayer else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hostedLayer.frame = bounds
        CATransaction.commit()

        if !hasNotifiedLayout, bounds.width > 0, bounds.height > 0 {
            hasNotifiedLayout = true
            onLayoutReady?()
        }
    }
}
