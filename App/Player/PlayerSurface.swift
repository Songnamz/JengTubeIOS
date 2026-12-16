import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

/// The picture itself: an AVPlayerLayer, with the web player on top of it when that's in use. There is
/// only one, and it moves between the mini player and the video page, so playback never restarts.
final class PlayerSurfaceView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    private weak var web: UIView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func showWeb(_ view: UIView?) {
        if web !== view { web?.removeFromSuperview() }
        web = view
        guard let view else { return }
        view.frame = bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(view)
    }
}

/// Puts the shared picture wherever this view appears; the newest one on screen gets it.
struct PlayerSurface: UIViewRepresentable {
    func makeUIView(context: Context) -> Holder { Holder() }
    func updateUIView(_ view: Holder, context: Context) {}

    final class Holder: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            let surface = PlayerController.shared.surface
            surface.frame = bounds
            surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(surface)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let surface = PlayerController.shared.surface
            if surface.superview === self { surface.frame = bounds }
        }
    }
}

/// iOS has no call to set the volume; moving the system's own (hidden) slider does it.
@MainActor
final class SystemVolume {
    static let shared = SystemVolume()
    let view: MPVolumeView = {
        let v = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 10, height: 10))
        v.alpha = 0.01
        return v
    }()

    private var slider: UISlider? { view.subviews.compactMap { $0 as? UISlider }.first }

    var value: Float {
        get { AVAudioSession.sharedInstance().outputVolume }
        set { slider?.value = min(1, max(0, newValue)) }
    }
}

struct HiddenVolumeView: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView { SystemVolume.shared.view }
    func updateUIView(_ view: MPVolumeView, context: Context) {}
}
