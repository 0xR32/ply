import AppKit
import PlyKit

/// A prompt's image grown over its pane; a click anywhere on it puts it back.
final class ZoomView: NSView {
    let path: String
    var onClose: () -> Void = {}
    private let own: CGSize
    private let from: CGRect
    private let shade = CALayer()
    private let image = CALayer()
    private var closing = false

    init(picture: PromptImage, number: UInt32, from: CGRect, in pane: CGRect, ground: CGColor) {
        path = picture.path
        own = picture.size
        self.from = from
        super.init(frame: pane)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        shade.backgroundColor = ground.copy(alpha: 0.9)
        image.contents = picture.image
        image.contentsGravity = .resizeAspect
        image.cornerRadius = 6
        image.masksToBounds = true
        layer?.addSublayer(shade)
        layer?.addSublayer(image)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Image \(number), enlarged")
        let pixels = Int(pane.height * 2)
        DispatchQueue.global(qos: .userInitiated).async { [path] in
            let sharp = PromptImage.read(path, rows: pixels)
            DispatchQueue.main.async { MainActor.assumeIsolated { if let sharp { self.quietly { self.image.contents = sharp.image } } } }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var isFlipped: Bool { true }

    private func quietly(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        guard !closing else { return }
        quietly {
            shade.frame = bounds
            image.frame = grown(own, in: bounds, margin: 24)
        }
    }

    func open() {
        layoutSubtreeIfNeeded()
        move(from: from, to: image.frame, shade: (0, 1))
    }

    /// Shrinks back to `frame`, or fades where it is when the image left the screen, and goes.
    func close(to frame: CGRect?) {
        closing = true
        let start = image.frame
        quietly {
            image.frame = frame ?? start
            image.opacity = frame == nil ? 0 : 1
            shade.opacity = 0
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in MainActor.assumeIsolated { self?.removeFromSuperview() } }
        move(from: start, to: image.frame, shade: (1, 0))
        CATransaction.commit()
    }

    private func move(from: CGRect, to: CGRect, shade opacity: (Float, Float)) {
        func add(_ layer: CALayer, _ key: String, _ a: Any, _ b: Any) {
            let m = CABasicAnimation(keyPath: key)
            m.fromValue = a
            m.toValue = b
            m.duration = Motion.card
            m.timingFunction = Motion.curve
            layer.add(m, forKey: key)
        }
        add(shade, "opacity", opacity.0, opacity.1)
        if Motion.reduced { return add(image, "opacity", opacity.0, opacity.1) }
        add(image, "bounds", CGRect(origin: .zero, size: from.size), CGRect(origin: .zero, size: to.size))
        add(image, "position", CGPoint(x: from.midX, y: from.midY), CGPoint(x: to.midX, y: to.midY))
    }

    override func hitTest(_ p: NSPoint) -> NSView? { !closing && frame.contains(p) ? self : nil }
    override func mouseDown(with e: NSEvent) { onClose() }
    override func scrollWheel(with e: NSEvent) {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}
