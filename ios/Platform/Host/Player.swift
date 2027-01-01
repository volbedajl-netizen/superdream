import AVFAudio
import PlatformKit
import SwiftUI

/// Both players use the same media policy, including after returning from the library.
/// Establish mixing before activation so starting a game never takes over other audio.
public enum GameAudioSession {
  public static func activate() throws {
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
    try session.setActive(true)
  }
}

@MainActor private final class Console: NSObject, ObservableObject {
  let session: Session
  let screen = UIImageView()
  #if CONSOLE_MODULE
    weak var shell: DeckShell?
  #endif
  #if !CONSOLE_MODULE
    lazy var stage = Stage(frame: .zero)
    lazy var landscape = FieldStage(frame: .zero)
    enum Mode { case video, stage, landscape }
  #endif
  #if DEBUG && targetEnvironment(simulator)
    private var tape: [Int32] = {
      let args = CommandLine.arguments
      guard let i = args.firstIndex(of: "-ControllerTape"), i + 1 < args.count else { return [] }
      return Array(
        args[i + 1].split(separator: ",").prefix(3000).compactMap { Int32($0) }.reversed())
    }()
  #endif
  var keys: Int32 = 0
  private var taps: Int32 = 0
  private var link: CADisplayLink?
  private var next: Double = 0
  @Published private(set) var speed = 1.0
  private let engine = AVAudioEngine()
  #if !CONSOLE_MODULE
    @Published var mode = Mode.video
    @Published private(set) var panel: StagePanel?

  #endif
  init(_ session: Session) {
    self.session = session
    super.init()
    screen.layer.magnificationFilter = .nearest
    screen.contentMode = .scaleAspectFit
    screen.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    screen.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    let source = AVAudioSourceNode(format: format) { _, _, n, list in
      let channels = UnsafeMutableAudioBufferListPointer(list)
      guard channels.count == 2, let l = channels[0].mData, let r = channels[1].mData else {
        return -50
      }
      Session.drain(l.assumingMemoryBound(to: Float.self), r.assumingMemoryBound(to: Float.self), n)
      return 0
    }
    engine.attach(source)
    engine.connect(source, to: engine.mainMixerNode, format: format)
  }

  func press(_ bit: Int32, _ down: Bool) {
    if down {
      if keys & bit == 0 { taps |= bit }
      keys |= bit
    } else {
      keys &= ~bit
    }
  }

  func resume() {
    guard link == nil else { return }
    next = 0
    if speed == 1 {
      do {
        try GameAudioSession.activate()
        try engine.start()
      } catch { NSLog("Audio unavailable %@", error.localizedDescription) }
    }
    let display = CADisplayLink(target: self, selector: #selector(draw))
    display.preferredFramesPerSecond = 60
    display.add(to: .main, forMode: .common)
    link = display
  }

  func pause() {
    link?.invalidate()
    link = nil
    keys = 0
    taps = 0
    engine.stop()
    session.clearAudio()
  }

  func setSpeed(_ value: Double) {
    guard value != speed else { return }
    let active = link != nil
    if active { pause() }
    speed = value
    if active { resume() }
  }

  @objc private func draw(_ display: CADisplayLink) {
    let time = display.targetTimestamp
    if time < next { return }
    if time - next > 0.05 { next = time }
    var steps = 0
    repeat {
      var input = keys | taps
      #if DEBUG && targetEnvironment(simulator)
        if let sample = tape.popLast() { input = sample & 1023 }
      #endif
      session.step(input)
      taps = 0
      next += 1 / (session.rate * speed)
      steps += 1
    } while next <= time && steps < 4
    if next <= time { next = time + 1 / (session.rate * speed) }
    let pixels = session.display
    #if CONSOLE_MODULE
      pixels.withUnsafeBytes {
        shell?.illuminate($0.baseAddress, width: session.width, height: session.height)
      }
    #endif
    if let provider = CGDataProvider(data: pixels as CFData),
      let frame = CGImage(
        width: session.width, height: session.height, bitsPerComponent: 8,
        bitsPerPixel: 32, bytesPerRow: 4 * session.width, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    {
      screen.image = UIImage(cgImage: frame)
    }
    #if !CONSOLE_MODULE
      let current: Mode =
        !session.instances.isEmpty ? .stage : session.field != nil ? .landscape : .video
      if current == .stage || mode == .stage { stage.show(session.instances, cue: session.cue) }
      if current == .landscape || mode == .landscape { landscape.show(session.field) }
      let snapshot = current == .video ? nil : session.panel
      if snapshot != panel { panel = snapshot }
      if current != mode { mode = current }
    #endif
  }
}

#if CONSOLE_MODULE
  /// Safe-area coordinates, independent of pixel density and the cartridge's resolution.
  /// The display is never a touch surface. On a fold it occupies a pane of its own.
  private struct ClassicLayout {
    let picture: CGRect
    private(set) var deck: CGRect?
    private(set) var keys: [String: CGRect] = [:]

    static func fit(_ ratio: CGFloat, in space: CGRect) -> CGRect {
      let w = min(space.width, space.height * ratio)
      return CGRect(
        x: space.midX - w / 2, y: space.midY - w / ratio / 2, width: w, height: w / ratio)
    }

    init(safe: CGRect, division: CGRect?, ratio: CGFloat) {
      let screen: CGRect
      let grip: CGRect
      var rail: CGFloat = 0
      if let fold = division, safe.intersects(fold), fold.height > fold.width {
        // Book. The right leaf is a complete controller, including the library key.
        screen = CGRect(
          x: safe.minX, y: safe.minY, width: fold.minX - safe.minX, height: safe.height)
        grip = CGRect(x: fold.maxX, y: safe.minY, width: safe.maxX - fold.maxX, height: safe.height)
      } else if let fold = division, safe.intersects(fold) {
        screen = CGRect(
          x: safe.minX, y: safe.minY, width: safe.width, height: fold.minY - safe.minY)
        grip = CGRect(x: safe.minX, y: fold.maxY, width: safe.width, height: safe.maxY - fold.maxY)
      } else if safe.width >= 400 && safe.width >= safe.height * 1.09 {
        // In landscape keep the two thumb tracks clear of every game pixel.
        rail = min(202, max(122, safe.width * 0.177))
        screen = safe.insetBy(dx: rail, dy: 0)
        grip = safe
      } else {
        let height = min(468, max(238, min(safe.width * 0.86, safe.height * 0.49)))
        screen = CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: safe.height - height)
        grip = CGRect(x: safe.minX, y: screen.maxY, width: safe.width, height: height)
      }
      picture = Self.fit(ratio, in: screen.insetBy(dx: 12, dy: 12))

      let wide = rail > 0
      let span = wide ? grip.width - rail : min(355, grip.width * 0.53)
      let left = grip.midX - span / 2
      let right = grip.midX + span / 2
      let reach = min(186, (grip.height - 58) * 0.46)
      let y = grip.midY
      let top = y - reach
      let bottom = y + reach
      let diameter = min(186, wide ? rail - 6 : grip.width * 0.43, 2 * reach - 52)
      func place(_ id: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
        keys[id] = CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h)
      }
      place("pad", left, y, diameter, diameter)
      let size = min(85, (wide ? rail - 8 : grip.width * 0.43) * 0.48, diameter * 0.62)
      place("a", right + size * 0.53, y - size * 0.29, size, size)
      place("b", right - size * 0.53, y + size * 0.29, size, size)
      let shoulder = wide ? min(106, rail - 60) : min(112, grip.width * 0.284)
      place("l", wide ? left + 24 : left, top, shoulder, 46)
      place("r", wide ? right - 24 : right, top, shoulder, 46)
      place("library", wide ? left - shoulder / 2 - 4 : grip.midX, top, 44, 44)
      place("select", wide ? left : grip.midX - 47, bottom, 80, 44)
      place("start", wide ? right : grip.midX + 47, bottom, 80, 44)
    }
  }

  extension ClassicLayout {
    fileprivate init?(plan: DeckPlan, ratio: CGFloat) {
      guard ratio > 0, ratio.isFinite else { return nil }
      picture = Self.fit(ratio, in: plan.picture)
      deck = plan.deck
      for id in plan.form.keys.keys where id != "flip" {
        guard let hit = plan.target(id) else { return nil }
        keys[id] = hit
      }
    }
  }

  /// A static, moulded shell for sizes that don't take a photographed deck.
  /// The drawing is cached by UIKit. Presses only move the individual key layers.
  private final class VioletPlastic: UIView {
    let key: String?
    var layout: ClassicLayout? { didSet { setNeedsDisplay() } }

    init(key: String? = nil) {
      self.key = key
      super.init(frame: .zero)
      contentMode = .redraw
      isOpaque = key == nil
      isUserInteractionEnabled = false
      backgroundColor = key == nil ? .black : .clear
    }
    required init?(coder: NSCoder) { fatalError() }

    private func color(_ rgb: Int, _ alpha: CGFloat = 1) -> UIColor {
      UIColor(
        red: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
        blue: CGFloat(rgb & 255) / 255, alpha: alpha)
    }

    override func draw(_ rect: CGRect) {
      guard let ctx = UIGraphicsGetCurrentContext() else { return }
      func shade(_ path: UIBezierPath, _ stops: [Int], diagonal: Bool = false) {
        let r = path.bounds
        let gradient = CGGradient(
          colorsSpace: CGColorSpaceCreateDeviceRGB(),
          colors: stops.map { color($0).cgColor } as CFArray, locations: nil)!
        ctx.saveGState()
        path.addClip()
        ctx.drawLinearGradient(
          gradient,
          start: CGPoint(x: r.minX, y: r.minY),
          end: CGPoint(x: diagonal ? r.maxX : r.minX, y: r.maxY), options: [])
        ctx.restoreGState()
      }
      func capsule(_ r: CGRect) -> UIBezierPath {
        UIBezierPath(roundedRect: r, cornerRadius: min(r.height, r.width) / 2)
      }
      func rim(_ path: UIBezierPath, _ opacity: CGFloat, _ width: CGFloat = 1) {
        color(0xe7caff, opacity).setStroke()
        path.lineWidth = width
        path.stroke()
      }

      guard let key else {
        shade(UIBezierPath(rect: bounds), [0x542c80, 0x30204f, 0x1d163c, 0x402063], diagonal: true)
        guard let layout else { return }
        // Translucent rails with a faint set of copper traces beneath the resin.
        for side in [bounds.minX + 10, bounds.maxX - 10] {
          let inward: CGFloat = side < bounds.midX ? 1 : -1
          for i in 0..<4 {
            let x = side + CGFloat(i * 5) * inward
            let y = bounds.height * 0.31 + CGFloat(i * 3)
            let line = UIBezierPath()
            line.move(to: CGPoint(x: x, y: 0))
            line.addLine(to: CGPoint(x: x, y: y))
            line.addLine(to: CGPoint(x: x + 28 * inward, y: y + 28))
            line.addLine(to: CGPoint(x: x + 28 * inward, y: bounds.height))
            rim(line, 0.08, 1.5)
          }
        }
        // The inset around the display and keys interrupts a broad reflection.
        let sheen = UIBezierPath(
          ovalIn: bounds.insetBy(dx: -bounds.width * 0.34, dy: 0)
            .offsetBy(dx: -bounds.width * 0.25, dy: -bounds.height * 0.62))
        color(0xd9baff, 0.058).setFill()
        sheen.fill()
        rim(sheen, 0.08)
        if let library = layout.keys["library"], let right = layout.keys["r"],
          library.maxX < layout.picture.minX
        {
          let led = CGRect(x: right.maxX + 19, y: right.midY - 4, width: 8, height: 8)
          ctx.saveGState()
          ctx.setShadow(offset: .zero, blur: 9, color: color(0x79eadc).cgColor)
          color(0x9dffe2).setFill()
          capsule(led).fill()
          ctx.restoreGState()
          rim(capsule(led.insetBy(dx: -2, dy: -2)), 0.22)
        }
        for (id, box) in layout.keys {
          let r = box.insetBy(dx: 2, dy: 2)
          let socket = capsule(id == "pad" ? box : r)
          shade(socket, [0x1c0b30, 0x562280, 0xa762ce])
          rim(socket, 0.31)
          shade(capsule(socket.bounds.insetBy(dx: 3, dy: 3)), [0x0d0622, 0x2e1244])
        }
        let lcd = layout.picture
        let frame = UIBezierPath(roundedRect: lcd.insetBy(dx: -11, dy: -11), cornerRadius: 12)
        shade(frame, [0x110b1b, 0x39224d, 0x8552a9])
        rim(frame, 0.34)
        color(0x090712).setFill()
        UIBezierPath(roundedRect: lcd.insetBy(dx: -8, dy: -8), cornerRadius: 9).fill()
        return
      }

      let pad = key == "pad"
      let r = bounds.insetBy(
        dx: pad ? bounds.width * 0.084 : 6, dy: pad ? bounds.height * 0.084 : 6
      )
      .offsetBy(dx: 0, dy: -2)
      let face: UIBezierPath
      if pad {
        // Four rounded arms cut from one piece, with no seam through the pivot.
        face = UIBezierPath()
        let radius = r.width * 0.5
        let arm = radius * 0.36
        let corner = radius * 0.105
        for i in 0..<4 {
          let a = CGFloat(i) * .pi / 2
          func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: r.midX + x * cos(a) - y * sin(a), y: r.midY + x * sin(a) + y * cos(a))
          }
          if i == 0 { face.move(to: p(-arm, -arm)) }
          face.addLine(to: p(-arm, -radius + corner))
          face.addQuadCurve(to: p(-arm + corner, -radius), controlPoint: p(-arm, -radius))
          face.addLine(to: p(arm - corner, -radius))
          face.addQuadCurve(to: p(arm, -radius + corner), controlPoint: p(arm, -radius))
          face.addLine(to: p(arm, -arm))
        }
        face.close()
      } else {
        face = capsule(r)
      }
      ctx.saveGState()
      ctx.translateBy(x: 0, y: 4)
      color(0x350d52).setFill()
      face.fill()
      rim(face, 0.22)
      ctx.restoreGState()
      shade(
        face,
        key == "a"
          ? [0xd79cff, 0x9b59d2, 0x8135ae, 0x602389, 0x7c41a5]
          : [0xa465d4, 0x793bac, 0x602489, 0x511b7b, 0x662c89], diagonal: true)
      rim(face, 0.4, 1.2)
      if pad {
        let hub = r.insetBy(dx: r.width * 0.392, dy: r.height * 0.392)
        shade(capsule(hub), [0x491461, 0x763b9e])
        for i in 0..<4 {
          ctx.saveGState()
          ctx.translateBy(x: r.midX, y: r.midY)
          ctx.rotate(by: CGFloat(i) * .pi / 2)
          let notch = UIBezierPath()
          notch.move(to: CGPoint(x: -5, y: -r.width * 0.35))
          notch.addLine(to: CGPoint(x: 0, y: -r.width * 0.39))
          notch.addLine(to: CGPoint(x: 5, y: -r.width * 0.35))
          notch.lineJoinStyle = .round
          notch.lineCapStyle = .round
          rim(notch, 0.7, 2.5)
          ctx.restoreGState()
        }
      } else if key == "library" {
        let icon = UIImage(
          systemName: "books.vertical.fill",
          withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium))
        icon?.withTintColor(color(0xf4e6ff), renderingMode: .alwaysOriginal)
          .draw(in: CGRect(x: r.midX - 9, y: r.midY - 8, width: 18, height: 16))
      } else {
        let size: CGFloat = key.count > 1 ? 11 : min(26, r.height * 0.46)
        let label = NSAttributedString(
          string: key.uppercased(),
          attributes: [
            .font: UIFont.systemFont(ofSize: size, weight: .bold),
            .foregroundColor: color(0xf5eaff),
          ])
        let text = label.size()
        label.draw(at: CGPoint(x: r.midX - text.width / 2, y: r.midY - text.height / 2))
      }
    }
  }

  private struct ClassicDeck: UIViewRepresentable {
    let console: Console
    let exit: () -> Void

    func makeUIView(context: Context) -> Hardware { Hardware(console, exit: exit) }
    func updateUIView(_ view: Hardware, context: Context) { view.setNeedsLayout() }
    static func dismantleUIView(_ view: Hardware, coordinator: ()) { view.release() }

    final class Hardware: UIView {
      private let console: Console
      private let deck = DeckShell(), controls = UIView()
      private let cross = DeckCross(), adaptiveCross = DeckCross()
      private let plastic = VioletPlastic(), pad = VioletPlastic(key: "pad")
      private let haptic = UIImpactFeedbackGenerator(style: .light)
      private final class DeckButton: UIButton {
        let face = UIImageView()
        let cap: VioletPlastic
        init(_ name: String) {
          cap = VioletPlastic(key: name)
          super.init(frame: .zero)
          face.isHidden = true
          addSubview(face)
          addSubview(cap)
          accessibilityLabel = name.capitalized
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isHighlighted: Bool {
          didSet {
            face.isHidden = !isHighlighted
            cap.transform = isHighlighted ? CGAffineTransform(translationX: 0, y: 3) : .identity
            cap.alpha = isHighlighted ? 0.82 : 1
          }
        }
      }
      private var buttons = [String: DeckButton]()
      private var failed = Set<String>()
      private var requested: String?
      private struct Geometry: Equatable {
        let bounds, safe: CGRect
        let division: CGRect?
      }
      private var previous: Geometry?
      private static let keys: [String: Int32] = [
        "a": 1, "b": 2, "select": 4, "start": 8, "r": 256, "l": 512, "library": 0,
      ]

      init(_ console: Console, exit: @escaping () -> Void) {
        self.console = console
        super.init(frame: .zero)
        backgroundColor = .black
        clipsToBounds = true
        addSubview(plastic)
        addSubview(console.screen)
        addSubview(deck)
        console.shell = deck
        addSubview(controls)
        controls.addSubview(cross)
        controls.addSubview(adaptiveCross)
        adaptiveCross.addSubview(pad)
        console.screen.accessibilityLabel = "Original display"
        console.screen.isAccessibilityElement = true
        cross.changed = { [weak console] v in
          console?.press(16, v.x > 0.4)
          console?.press(32, v.x < -0.4)
          console?.press(64, v.y < -0.4)
          console?.press(128, v.y > 0.4)
        }
        adaptiveCross.changed = { [weak self] v in
          guard let self else { return }
          cross.changed?(v)
          pad.transform = CGAffineTransform(translationX: 3 * CGFloat(v.x), y: 3 * CGFloat(v.y))
        }
        for (name, bit) in Self.keys {
          let button = DeckButton(name)
          button.addAction(
            UIAction { [weak self] _ in
              self?.haptic.impactOccurred()
              if bit != 0 { self?.console.press(bit, true) }
            }, for: [.touchDown, .touchDragEnter])
          if bit == 0 {
            button.addAction(UIAction { _ in exit() }, for: .touchUpInside)
          } else {
            button.addAction(
              UIAction { [weak self] _ in self?.console.press(bit, false) },
              for: [.touchUpInside, .touchDragExit, .touchUpOutside, .touchCancel])
          }
          buttons[name] = button
          controls.addSubview(button)
        }
        deck.failed = { [weak self] in
          guard let self, let requested else { return }
          failed.insert(requested)
          refresh()
        }
        deck.ready = { [weak self] in self?.refresh() }
      }
      required init?(coder: NSCoder) { fatalError() }

      private func refresh() {
        previous = nil
        setNeedsLayout()
      }

      func release() {
        cross.release()
        adaptiveCross.release()
        for bit in Self.keys.values { console.press(bit, false) }
      }

      override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
      }

      override func layoutSubviews() {
        super.layoutSubviews()
        guard let window, !bounds.isEmpty else { return }
        // SwiftUI extends the case to the glass. Read the usable area from the
        // window even if the hosting view has suppressed its own safe insets.
        let safe = bounds.intersection(
          convert(window.safeAreaLayoutGuide.layoutFrame, from: window)
        )
        .intersection(safeAreaLayoutGuide.layoutFrame)
        guard !safe.isEmpty else { return }
        var division: CGRect?
        if #available(iOS 27.1, *) { division = reservedRegions(kind: .division).first?.frame }
        #if DEBUG
          if CommandLine.arguments.contains("-Book") {
            division = CGRect(x: bounds.midX - 8, y: 0, width: 16, height: bounds.height)
          } else if CommandLine.arguments.contains("-Table") {
            division = CGRect(x: 0, y: bounds.midY - 8, width: bounds.width, height: 16)
          }
        #endif
        let geometry = Geometry(bounds: bounds, safe: safe, division: division)
        guard previous != geometry else { return }
        previous = geometry
        let ratio = CGFloat(console.session.width) / CGFloat(console.session.height)
        let insets = UIEdgeInsets(
          top: safe.minY, left: safe.minX, bottom: bounds.maxY - safe.maxY,
          right: bounds.maxX - safe.maxX)
        if let plan = DeckPlan(bounds, safe: insets, division: division),
          !failed.contains(plan.name), plan.form.patches["no-flip"] != nil,
          let layout = ClassicLayout(plan: plan, ratio: ratio)
        {
          requested = plan.name
          deck.load(plan)
          if deck.name != plan.name {
            // Decoding the moulded case is asynchronous. Seat the picture once
            // so it never jumps between two different layouts during loading.
            if !controls.isHidden { release() }
            controls.isHidden = true
            deck.isHidden = true
            plastic.isHidden = true
            console.screen.frame = layout.picture
            return
          }
          if deck.photos["no-flip"] != nil {
            arrange(layout, plan: plan)
            return
          }
        }
        arrange(ClassicLayout(safe: safe, division: division, ratio: ratio), plan: nil)
      }

      private func arrange(_ layout: ClassicLayout, plan: DeckPlan?) {
        let photo = plan != nil
        let input = photo ? cross : adaptiveCross
        if input.isHidden { release() }
        controls.isHidden = false
        cross.isHidden = !photo
        adaptiveCross.isHidden = photo
        deck.isHidden = !photo
        plastic.isHidden = photo
        console.screen.frame = layout.picture
        controls.frame = layout.deck ?? bounds
        // DeckCross's pressed plates are local to the photographed case.
        input.frame = layout.keys["pad"]!
        if let plan {
          deck.frame = controls.frame
          deck.arrange(plan)
          deck.close(plan, flip: false)
          cross.dress(deck, plan)
        } else {
          plastic.frame = bounds
          plastic.layout = layout
          pad.bounds = input.bounds
          pad.center = CGPoint(x: input.bounds.midX, y: input.bounds.midY)
        }
        for (id, button) in buttons {
          button.frame = layout.keys[id]!
          button.cap.isHidden = photo
          if let plan, let plate = deck.plate(id, plan) {
            button.face.image = UIImage(cgImage: plate.image)
            button.face.frame = plate.frame.offsetBy(dx: -button.frame.minX, dy: -button.frame.minY)
          } else {
            button.face.image = nil
            button.cap.bounds = button.bounds
            button.cap.center = CGPoint(x: button.bounds.midX, y: button.bounds.midY)
          }
        }
      }
    }
  }
#else
  private struct Surface: UIViewRepresentable {
    let surface: UIView
    func makeUIView(context: Context) -> UIView { surface }
    func updateUIView(_ uiView: UIView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? {
      guard let w = proposal.width, let h = proposal.height, w.isFinite, h.isFinite else {
        return nil
      }
      return CGSize(width: w, height: h)
    }
  }
#endif

struct Player: View {
  @StateObject private var console: Console
  @Environment(\.scenePhase) private var phase
  @State private var errorText: String?
  @State private var editingCheats = false
  #if !CONSOLE_MODULE
    @State private var expanded = false
  #endif
  let close: () -> Void

  init(session: Session, close: @escaping () -> Void) {
    _console = StateObject(wrappedValue: Console(session))
    self.close = close
  }

  var body: some View {
    Group {
      #if CONSOLE_MODULE
        ClassicDeck(console: console, exit: exit).ignoresSafeArea()
      #else
        standard
      #endif
    }
    #if !CONSOLE_MODULE
      .onChange(of: console.mode) { _, mode in
        if mode == .video { expanded = false }
      }
    #endif
    .overlay(alignment: .top) {
      Menu {
        ForEach([1.0, 1.5, 2.0, 3.0, 4.0], id: \.self) { value in
          Button {
            console.setSpeed(value)
          } label: {
            if console.speed == value { Label(String(format: "%g×", value), systemImage: "checkmark") }
            else { Text(String(format: "%g×", value)) }
          }
        }
        if console.session.width == 240 {
          Divider()
          Button("Cheat codes…") {
            console.pause()
            editingCheats = true
          }
        }
      } label: {
        Label(String(format: "%g×", console.speed), systemImage: "speedometer")
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(.white)
          .padding(.horizontal, 12).padding(.vertical, 10)
          .background(.black.opacity(0.78), in: Capsule())
      }.accessibilityLabel("Playback settings").padding(.top, 6)
    }
    .sheet(isPresented: $editingCheats, onDismiss: {
      if phase == .active { console.resume() }
    }) {
      PersonalCheatEditor(key: console.session.cartridgeID, apply: { code, format in
        console.session.setCheats(code, format: format)
      }, close: { editingCheats = false })
      .interactiveDismissDisabled()
    }
    .onAppear {
      errorText = console.session.warnings.first
      console.resume()
    }
    .onDisappear { console.pause() }
    .onChange(of: phase) { _, next in
      if next == .active {
        if !editingCheats { console.resume() }
      } else {
        console.pause()
        do { try console.session.save() } catch { errorText = error.localizedDescription }
      }
    }
    .alert(
      "Cartridge", isPresented: Binding(get: { errorText != nil }, set: { _ in errorText = nil })
    ) {
      Button("OK") {}
    } message: {
      Text(errorText ?? "")
    }
  }

  private func exit() {
    console.pause()
    do {
      try console.session.close()
      close()
    } catch {
      errorText = error.localizedDescription
      console.resume()
    }
  }

  #if !CONSOLE_MODULE
    private var standard: some View {
      GeometryReader { geo in
        let wide = geo.size.width > geo.size.height
        let enhanced = console.mode != .video
        let full = expanded || !enhanced
        let ratio = CGFloat(console.session.width) / CGFloat(console.session.height)
        let panel = full ? nil : console.panel
        let inset =
          wide
          ? min(geo.size.width * 0.32, geo.size.height * 0.64)
          : min(geo.size.width * 0.85, geo.size.height * 0.42)
        let centerWidth = max(1, geo.size.width - 308)
        ZStack {
          Ink.night.ignoresSafeArea()
          if enhanced && !expanded {
            if console.mode == .landscape {
              Surface(surface: console.landscape).ignoresSafeArea()
            } else {
              Surface(surface: console.stage)
                .frame(height: wide ? geo.size.height : geo.size.height * 0.68)
                .mask(
                  LinearGradient(
                    stops: [
                      .init(color: .black, location: 0.76),
                      .init(color: .clear, location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom)
                )
                .frame(maxHeight: .infinity, alignment: .top)
                .ignoresSafeArea(edges: .top)
            }
            LinearGradient(
              colors: [.clear, Ink.night.opacity(0.72)],
              startPoint: UnitPoint(x: 0.5, y: 0.62), endPoint: .bottom
            )
            .ignoresSafeArea().allowsHitTesting(false)
          }
          VStack(spacing: 6) {
            header(enhanced: enhanced, wide: wide, panel: panel)
            Spacer(minLength: 0)
            if let panel, console.mode == .landscape {
              Button {
                console.press(1, true)
                console.press(1, false)
              } label: {
                HStack(alignment: .bottom, spacing: 10) {
                  Text(verbatim: panel.text)
                    .font(.system(size: 18, weight: .medium, design: .serif))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(3).frame(
                      maxWidth: .infinity, minHeight: 52, alignment: .topLeading)
                  Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(Ink.brass)
                }
                .foregroundStyle(Ink.paper).padding(.horizontal, 18).padding(.vertical, 13)
                .background(Ink.night.opacity(0.94), in: RoundedRectangle(cornerRadius: 14))
                .overlay(
                  RoundedRectangle(cornerRadius: 14).stroke(Ink.brass.opacity(0.7), lineWidth: 1))
              }
              .buttonStyle(.plain).frame(maxWidth: wide ? centerWidth : 520)
              .accessibilityHint("Advance text")
            } else if let panel {
              dock(panel, size: geo.size, wide: wide, ratio: ratio, centerWidth: centerWidth)
            } else if full || console.mode == .stage {
              video(ratio, small: !full, width: inset)
                .frame(maxWidth: wide ? centerWidth : .infinity)
              if full && wide { Spacer(minLength: 0) }
            }
            if !wide { controls(wide: false).frame(maxWidth: 520) }
          }.padding(.horizontal, 14).padding(.vertical, 4)
          if wide { controls(wide: true).padding(.horizontal, 14) }
        }
      }
    }

    private func header(enhanced: Bool = false, wide: Bool = false, panel: StagePanel? = nil)
      -> some View
    {
      HStack(spacing: 4) {
        Button {
          exit()
        } label: {
          Image(systemName: "chevron.backward").frame(width: 44, height: 44)
        }
        .accessibilityLabel("Library")
        if enhanced {
          Button {
            expanded.toggle()
          } label: {
            Image(systemName: expanded ? "cube" : "rectangle.expand.vertical")
              .frame(width: 44, height: 44)
          }.accessibilityLabel(expanded ? "Show 3D" : "Show original")
        }
      }.buttonStyle(.plain).foregroundStyle(Ink.paper)
        .background(Ink.night.opacity(0.78), in: Capsule())
        .overlay(Capsule().stroke(Ink.brass.opacity(0.4), lineWidth: 0.7))
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .trailing) {
          HStack(spacing: 10) {
            if wide, let meter = panel?.singleMeter(side: 0) {
              StageMeter(meter: meter).frame(maxWidth: 220)
            }
            if let meter = panel?.singleMeter(side: 1) {
              StageMeter(meter: meter).frame(maxWidth: 220)
            }
          }.padding(.leading, 104)
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func dock(
      _ panel: StagePanel, size: CGSize, wide: Bool, ratio: CGFloat,
      centerWidth: CGFloat
    ) -> some View {
      let compact = wide && centerWidth < 390
      let previewWidth =
        wide
        ? min(size.height * 0.40, centerWidth * 0.34)
        : min(size.width * (panel.offersChoices ? 0.37 : 0.46), 205)
      HStack(alignment: .bottom, spacing: 10) {
        VStack(spacing: 7) {
          if !wide, let meter = panel.singleMeter(side: 0) {
            StageMeter(meter: meter)
          }
          if !panel.text.isEmpty {
            StageMessage(text: panel.text, limit: wide ? (compact ? 60 : 82) : 94)
          }
          if wide && !compact && panel.offersChoices { choices(panel) }
        }.frame(maxWidth: .infinity, alignment: .bottom)
        if !panel.offersChoices {
          video(ratio, small: true, width: previewWidth)
            .layoutPriority(1)
        }
      }
      .frame(maxWidth: wide ? centerWidth : 520)
      if (!wide || compact) && panel.offersChoices {
        choices(panel).frame(maxWidth: wide ? centerWidth : 520)
      }
    }

    private func choices(_ panel: StagePanel) -> some View {
      StageChoices(panel: panel) { index in
        guard console.panel == panel, panel.offersChoices, !panel.choices[index].isEmpty else {
          return
        }
        console.session.select(index)
      }
    }

    private func video(_ ratio: CGFloat, small: Bool, width: CGFloat) -> some View {
      Surface(surface: console.screen)
        .aspectRatio(ratio, contentMode: .fit)
        .frame(maxWidth: small ? width : .infinity, maxHeight: small ? width / ratio : .infinity)
        .clipShape(.rect(cornerRadius: small ? 5 : 0))
        .padding(small ? 3 : 0)
        .background(.black.opacity(0.38), in: .rect(cornerRadius: 12))
        .overlay {
          if small {
            RoundedRectangle(cornerRadius: 9).stroke(Ink.brass.opacity(0.64), lineWidth: 0.75)
          }
        }
        .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
        .onTapGesture { if console.mode != .video { expanded.toggle() } }
        .accessibilityLabel("Original display")
    }

    private func controls(wide: Bool) -> some View {
      HStack(spacing: 0) {
        ZStack {
          RoundedRectangle(cornerRadius: 12).frame(width: 44, height: 126)
          RoundedRectangle(cornerRadius: 12).frame(width: 126, height: 44)
          Circle().fill(.black.opacity(0.28)).frame(width: 30)
          ForEach(0..<4) { turn in
            Image(systemName: "chevron.up").font(.system(size: 13, weight: .bold))
              .foregroundStyle(Ink.paper).offset(y: -42)
              .rotationEffect(.degrees(Double(turn) * 90))
          }
        }.foregroundStyle(Ink.paper.opacity(0.17))
          .background(Ink.night.opacity(0.76), in: Circle())
          .shadow(color: .black.opacity(0.3), radius: 5, y: 3)
          .contentShape(Rectangle())
          .accessibilityLabel("Direction pad")
          .gesture(
            DragGesture(minimumDistance: 0).onChanged { touch in
              let x = touch.location.x - 63
              let y = touch.location.y - 63
              console.press(16, x > 19)
              console.press(32, x < -19)
              console.press(64, y < -19)
              console.press(128, y > 19)
            }.onEnded { _ in console.keys &= ~240 })
        Spacer(minLength: 0)
        if !wide {
          VStack(spacing: 6) {
            key("Start", 8)
            key("Select", 4)
          }
        }
        Spacer(minLength: 0)
        HStack(spacing: 6) {
          key("B", 2, large: true).offset(y: 12)
          key("A", 1, large: true).offset(y: -12)
        }
      }.overlay(alignment: .topLeading) { key("L", 512).offset(x: 0, y: -40) }
        .overlay(alignment: .topTrailing) { key("R", 256).offset(x: 0, y: -40) }
        .overlay(alignment: .bottomLeading) {
          if wide {
            HStack {
              key("Select", 4)
              key("Start", 8)
            }.offset(y: 46)
          }
        }
        .padding(.top, 42)
    }
    private func key(_ name: String, _ bit: Int32, large: Bool = false) -> some View {
      Text(name).font(large ? .title2.bold() : .caption.bold())
        .frame(width: large ? 56 : 58, height: large ? 56 : 36)
        .foregroundStyle(bit == 1 ? Ink.night : Ink.paper)
        .background((bit == 1 ? Ink.paper : Ink.night.opacity(0.86)).gradient, in: Capsule())
        .shadow(color: .black.opacity(0.26), radius: 4, y: 3)
        .overlay(Capsule().stroke(Ink.brass.opacity(large ? 0.8 : 0.4), lineWidth: 0.8))
        .contentShape(Capsule())
        .gesture(
          DragGesture(minimumDistance: 0).onChanged { _ in console.press(bit, true) }
            .onEnded { _ in console.press(bit, false) })
    }
  #endif
}

 
/// A personal cheat group. Store the user's text, not an automatic enable flag.
/// The active core owns the decoded codes, and disabling does not undo RAM writes.
public struct PersonalCheatEditor: View {
  @State private var codes: String
  @State private var format: Int32
  @State private var errorText: String?
  private let key: String
  private let apply: (String, Int32) -> Bool
  private let close: () -> Void

  public init(key: String, apply: @escaping (String, Int32) -> Bool, close: @escaping () -> Void) {
    self.key = "personal-cheats." + key
    self.apply = apply
    self.close = close
    let stored = UserDefaults.standard
    _codes = State(initialValue: stored.string(forKey: "personal-cheats." + key + ".codes") ?? "")
    _format = State(initialValue: Int32(stored.integer(forKey: "personal-cheats." + key + ".format")))
  }

  public var body: some View {
    NavigationStack {
      Form {
        Section("Code format") {
          Picker("Format", selection: $format) {
            Text("Auto detect").tag(Int32(0))
            Text("CodeBreaker").tag(Int32(1))
            Text("GameShark").tag(Int32(2))
            Text("Action Replay").tag(Int32(3))
          }
        }
        Section {
          TextEditor(text: $codes)
            .font(.system(.body, design: .monospaced))
            .textInputAutocapitalization(.characters)
            .autocorrectionDisabled()
            .frame(minHeight: 150)
            .accessibilityLabel("Cheat codes")
        } header: {
          Text("One code per line")
        } footer: {
          Text("Enter your own GBA codes, with or without spaces. Only enable one compatible group at a time. Up to 64 lines; use the matching ROM revision. Codes are not automatically enabled on relaunch.")
        }
        Section {
          Button("Apply and enable") { enable() }
          Button("Disable all cheats") {
            if apply("", 0) { remember(); close() }
            else { errorText = "Cheats are unavailable for this cartridge." }
          }
        } footer: {
          Text("Back up your game save before enabling cheats. They can change your save permanently; disabling does not undo changes already made. The 3D presentation may not understand unexpected game states.")
        }
        if let errorText {
          Section { Text(errorText).foregroundStyle(.red) }
        }
      }
      .navigationTitle("Cheat codes")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: close) }
      }
    }
  }

  private func remember() {
    UserDefaults.standard.set(String(codes.prefix(4096)), forKey: key + ".codes")
    UserDefaults.standard.set(Int(format), forKey: key + ".format")
  }
  private func enable() {
    let rows = codes.components(separatedBy: CharacterSet.newlines.union(CharacterSet(charactersIn: ";")))
      .map { $0.filter { !$0.isWhitespace } }.filter { !$0.isEmpty }
    guard !rows.isEmpty, rows.count <= 64 else {
      errorText = "Enter between 1 and 64 code lines."
      return
    }
    let normalized = rows.compactMap { row -> String? in
      let upper = row.uppercased()
      let allowed = format == 1 ? upper.count == 12 : format == 0 ? (upper.count == 12 || upper.count == 16) : upper.count == 16
      guard allowed, upper.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) }) else { return nil }
      return String(upper.prefix(8)) + " " + String(upper.dropFirst(8))
    }
    guard normalized.count == rows.count else {
      errorText = "Each line needs 12 hexadecimal digits for CodeBreaker, or 16 for GameShark / Action Replay."
      return
    }
    guard apply(normalized.joined(separator: "\n"), format) else {
      errorText = "mGBA rejected this group. Check the format and code lines."
      return
    }
    remember()
    close()
  }
}
