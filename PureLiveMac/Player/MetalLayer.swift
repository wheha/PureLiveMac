import AppKit
import QuartzCore

/// MoltenVK may briefly set drawableSize to 1x1, which can leave the layer stuck.
/// Ignore those sizes so live video keeps filling the player view.
final class MetalLayer: CAMetalLayer {
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set {
            if Int(newValue.width) > 1 && Int(newValue.height) > 1 {
                super.drawableSize = newValue
            }
        }
    }
}
