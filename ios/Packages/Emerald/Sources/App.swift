import MetalKit
import SwiftUI

#if EMERALD_PACKAGE
import CartridgeUI
#else
#if !targetEnvironment(macCatalyst)
@main
#endif
struct LittlerootApp: App {
  var body: some Scene {
    WindowGroup {
      #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-Book") || args.contains("-Table") || args.contains("-Open") {
          GeometryReader { geo in
            let size =
              args.contains("-Table")
              ? CGSize(width: 669, height: 951) : CGSize(width: 951, height: 669)
            GameSurface().frame(width: size.width, height: size.height)
              .scaleEffect(min(geo.size.width / size.width, geo.size.height / size.height))
              .position(x: geo.size.width / 2, y: geo.size.height / 2)
          }.background(.black).ignoresSafeArea().statusBarHidden()
        } else {
          GameSurface().ignoresSafeArea().statusBarHidden()
        }
      #else
        GameSurface().ignoresSafeArea().statusBarHidden()
      #endif
    }
  }
}
private struct GameSurface: UIViewControllerRepresentable {
  func makeUIViewController(context: Context) -> GameController { GameController() }
  func updateUIViewController(_ controller: GameController, context: Context) {}
}
#endif
final class GameController: UIViewController, UIAdaptivePresentationControllerDelegate,
  MTKViewDelegate
{
  #if EMERALD_PACKAGE
    var launchItem: Cartridge!
    var openShelf: (() -> Void)?
    func endSession() throws {
      try game?.suspend()
      audio.pause()
      renderer?.transform.cancel()
      game = nil
      tactile.reset()
      link?.invalidate()
      NotificationCenter.default.removeObserver(self)
      gameClose()
    }
  #endif
  private let audio = CartridgeAudio()
  private let playbackButton = UIButton(type: .system)
  private var playbackSpeed = 1.0
  private var balancedGraphics = UserDefaults.standard.object(forKey: "personal.graphics.smooth") as? Bool ?? true
  let controls = Controls()
  // The 3D field has its own controls. The key set stays for the original
  // picture, other cartridges and the older UI tests, which look for keys.
  private let touch = TouchControls()
  private let native: Bool = {
    let args = ProcessInfo.processInfo.arguments
    return !args.contains("-Keys") && (!args.contains("-UITest") || args.contains("-Touch"))
  }()
  private var living = false  // The touch controls own the pad
  private var away = 0  // Frames since they last did
  private let onward = TouchOnward()  // Answers a tap wherever a passive screen has no button
  private var plated = false  // Only the way to the original picture is shown, over a panel or a battle
  private var lapse = 0
  private var sheets = [UIView]()  // The native panels
  private var covered = false  // A native panel fills the screen and answers touch itself
  private let tactile = Tactile()
  private let panels = EmeraldPanels.Views()
  private let openingHUD = OpeningHUD()
  private let clockHUD = ClockHUD()
  private let pairHUD = PairedBattleHUD()
  private let encounterHUD = EncounterHUD()
  private let locationHUD = LocationHUD()
  private let hillWatch = HillWatch()
  private let waveCover = CAShapeLayer()

  private func updateWave(_ tick: Int?) {
    guard let tick else {
      if waveCover.superlayer != nil { waveCover.removeFromSuperlayer() }
      return
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    if waveCover.superlayer == nil { screen.layer.addSublayer(waveCover) }
    let rect = screen.bounds
    waveCover.frame = rect
    if tick <= 64 {
      let pulse = sin(CGFloat(tick) * .pi / 32)
      waveCover.fillColor = CGColor(gray: 0.35, alpha: 0.85 * pulse * pulse)
      waveCover.path = CGPath(rect: rect, transform: nil)
    } else {
      let path = CGMutablePath()
      path.move(to: .zero)
      let front = CGFloat(tick - 64) / 32 * 1.3 - 0.15
      for row in 0...100 {
        let y = CGFloat(row) / 100
        let x = front + 0.14 * sin(6 * .pi * y)
        path.addLine(to: CGPoint(x: rect.width * max(0, min(1, x)), y: rect.height * y))
      }
      path.addLine(to: CGPoint(x: 0, y: rect.height))
      path.closeSubpath()
      waveCover.fillColor = CGColor(gray: 0, alpha: 1)
      waveCover.path = path
    }
  }

  private let poisonWash = PoisonWash()
  private let dialogueHUD = DialogueHUD()
  private let startHUD = StartHUD()
  private weak var clearedMenus: Session?
  private let partyHUD = PartyHUD()
  private let bagHUD = BagHUD()
  private let marketHUD = MarketHUD()
  private let bookHUD = IndexBookHUD()
  private let storageHUD = StorageHUD()
  private let trainerCardHUD = TrainerCardHUD()
  private let tacticsHUD = PartyTacticsHUD()
  private let summaryHUD = PartySummaryHUD()

  private let openBag = UIButton(type: .system)
  private var game: Session?, renderer: Renderer?, screen: MTKView!
  private var link: CADisplayLink?, last = 0.0
  private var lastField: Bool?
  private var motion = FieldCadence()
  private var previousField: Presentation?
  private var waitingSince: CFTimeInterval?
  #if targetEnvironment(macCatalyst)
    var studioSession: Session? { game }

    // A photo sheet uses a disposable study session. Reopen it through the
    // usual launch path, keeping the GPU device, shaders and immutable assets.
    func studioReload(_ checkpoint: URL) async throws {
      guard let item = game?.cartridge, item.study, MacOptions.headless,
        MacOptions.args.contains("-Studio"), MacOptions.args.contains("-UITest"),
        MacOptions.value("-Home") != nil
      else { throw Session.Failure.boot }
      let state = try Data(contentsOf: checkpoint, options: .mappedIfSafe)
      letGo()
      game = nil
      previousField = nil
      previousMap = nil
      renderer?.resetForCheckpoint()
      try start(item)
      guard let game, state.withUnsafeBytes({ gameRestore($0.baseAddress, state.count) }) else {
        throw Session.Failure.checkpoint
      }
      gameStep(0)
      game.profile?.sample()
      // A restore skips the preceding door animation that normally gives
      // live geometry time to load. Keep the cartridge still until both
      // the map and any saved tile changes have reached the renderer.
      if let field = game.profile as? EmeraldProfile, let terrain = field.terrain {
        for _ in 0..<2 {
          guard await terrain.waitForRestoredScene() else { break }
          field.sample()
        }
      }
    }

    var studioPlace: String? {
      guard let game, !game.usesClassicVideo, game.field,
        let profile = game.profile as? EmeraldProfile, profile.mapID >= 0,
        profile.sceneOpacity > 0.95, !profile.encounter.inBattle
      else { return nil }
      return "\(profile.mapID & 255).\(profile.mapID >> 8)"
    }
    func studioPrepareFrame(flip: Bool) -> Bool {
      // No simulation time passes while a restored scene is compiling.
      if game?.profile is EmeraldProfile, ArcadeSeat.prepare(), ArcadeStage.preparing {
        return false
      }
      return !flip || renderer?.transform.ready == true
    }
    var studioFailure: String? {
      guard waitingSince != nil, let game else { return nil }
      if game.awaitingPresentation { return "The game reached an unsupported screen" }
      if renderer?.failedToPrepare(game) == true { return "The scene could not be prepared" }
      return nil
    }
    var studioPending: Bool { waitingSince != nil }
    var studioCounter: UInt32? { gameReadFrame()?.pointee.word(0x0300_22e0) }
  #endif
  private var unclaimedTicks = 0
  private let preparation = UIActivityIndicatorView(style: .medium)
  private var previousMap: Int32?
  private var subframe: Float = 1
  override var prefersHomeIndicatorAutoHidden: Bool { true }
  override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { [.bottom, .left, .right] }
  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = UIColor(red: 0.025, green: 0.08, blue: 0.093, alpha: 1)
    guard let device = MTLCreateSystemDefaultDevice() else {
      fail("Metal unavailable")
      return
    }
    screen = MTKView(frame: .zero, device: device)
    screen.colorPixelFormat = .bgra8Unorm_srgb
    // The renderer keeps depth in tile memory. Only the Mac capture screen makes its own.
    #if targetEnvironment(macCatalyst)
      screen.depthStencilPixelFormat = .depth32Float
    #endif
    screen.isPaused = true
    screen.delegate = self
    screen.autoResizeDrawable = false
    screen.clearColor = MTLClearColorMake(0.003, 0.009, 0.012, 1)
    view.addSubview(screen)
    view.addSubview(controls)
    view.addSubview(touch)
    onward.isHidden = true
    onward.isAccessibilityElement = true
    onward.accessibilityIdentifier = "Continue"
    onward.accessibilityLabel = "Continue"
    onward.accessibilityTraits = .button
    onward.addAction(UIAction { [weak self] _ in
      guard let self, let game else { return }
      if fighting, !pairHUD.isHidden { return game.pair.select(.advance) }
      if fighting { return (game.profile as? EmeraldProfile)?.encounter.select(-1) ?? () }
      game.pad.keys |= 1
      game.pad.taps |= 1
    }, for: .touchDown)
    onward.addAction(UIAction { [weak self] _ in self?.game?.pad.keys &= ~1 },
      for: [.touchUpInside, .touchUpOutside, .touchCancel])
    openBag.configuration = .filled()
    openBag.configuration?.baseBackgroundColor = UIColor(
      red: 0.035, green: 0.13, blue: 0.16, alpha: 0.88)
    openBag.configuration?.cornerStyle = .capsule
    openBag.configuration?.image = UIImage(systemName: "bag.fill")
    openBag.configuration?.imagePadding = 8
    openBag.configuration?.title = "Open bag"
    openBag.isHidden = true
    openBag.addAction(
      UIAction { [weak self] _ in
        (self?.game?.profile as? EmeraldProfile)?.approachBag()
      }, for: .touchUpInside)
    view.addSubview(openBag)
    view.addSubview(locationHUD)
    view.addSubview(hillWatch)
    view.addSubview(dialogueHUD)
    view.addSubview(startHUD)
    view.addSubview(partyHUD)
    view.addSubview(bagHUD)
    view.addSubview(marketHUD)
    view.addSubview(bookHUD)
    view.addSubview(storageHUD)
    view.addSubview(trainerCardHUD)
    view.addSubview(tacticsHUD)
    view.addSubview(summaryHUD)
    view.addSubview(encounterHUD)
    view.addSubview(pairHUD)
    onward.over = [encounterHUD, pairHUD]
    view.addSubview(onward)
    pairHUD.original = { [weak self] in self?.flip() }
    let others = view.subviews
    panels.install(in: view)
    sheets = view.subviews.filter { !others.contains($0) }
    openingHUD.install(in: view, controls: controls)
    clockHUD.install(in: view, controls: controls)
    encounterHUD.plated = native
    pairHUD.plated = native
    encounterHUD.revert = { [weak self] in self?.flip() }
    do {
      renderer = try Renderer(device)
      #if EMERALD_PACKAGE
        try start(launchItem)
      #else
      #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ImportTests")
          && ProcessInfo.processInfo.arguments.contains("-UITest")
        {
          for file in ["Timing.gb", "Wrap.gba", "Wrap.gba"] {
            let url = content.appendingPathComponent(file)
            if FileManager.default.fileExists(atPath: url.path) { _ = try Library.importROM(url) }
          }
        }
      #endif
      Library.projections[Profiles.emerald] = content.appendingPathComponent("shelf/island.bin")
      let games = try Library.entries()
      let args = ProcessInfo.processInfo.arguments
      let preferred =
        args.contains("-UITest")
        ? "study"
        : args.contains("-Title")
          ? Profiles.emerald : UserDefaults.standard.string(forKey: "current")
      if let item = games.first(where: { $0.slot == preferred }) ?? games.first {
        try start(item)
        #if DEBUG
          if args.contains("-Library") { DispatchQueue.main.async { self.showLibrary() } }
        #endif
      } else {
        DispatchQueue.main.async { self.showLibrary() }
      }
    #endif
    } catch {
      DispatchQueue.main.async { self.report(error) }
    }
    controls.library = { [weak self] in self?.showLibrary() }
    controls.stick.changed = { [weak self] d in self?.game?.pad.stick = d }
    controls.press = { [weak self] key, down in
      guard let g = self?.game else { return }
      if down {
        g.pad.keys |= key
        g.pad.taps |= key
      } else {
        g.pad.keys &= ~key
      }
    }
    controls.toggle = { [weak self] in self?.flip() }
    touch.library = { [weak self] in self?.showLibrary() }
    touch.flip = { [weak self] in self?.flip() }
    touch.camera = { [weak self] in self?.renderer?.camera ?? matrix_identity_float4x4 }
    touch.looking = { [weak self] in
      guard let profile = self?.game?.profile as? EmeraldProfile else { return 0 }
      return Int(profile.follow.face)
    }
    touch.advance = { [weak self] down in
      guard let self, let dialogue = game?.dialogue else { return }
      if dialogue.startMenu.page != nil {
        if down { touch.pilot.tap(2) }
      } else if dialogue.page != nil {
        dialogue.press(down)
      } else if down {
        touch.pilot.answer()  // Nothing native is listening. Never a dead end.
      }
    }
    if #available(iOS 27.1, *) {
      view.addInteraction(UIHingeInteraction { [weak self] _, _ in self?.view.setNeedsLayout() })
    }
    let center = NotificationCenter.default
    center.addObserver(
      self, selector: #selector(pause), name: UIApplication.willResignActiveNotification,
      object: nil)
    center.addObserver(
      self, selector: #selector(resume), name: UIApplication.didBecomeActiveNotification,
      object: nil)
    let display = CADisplayLink(target: self, selector: #selector(tick))
    display.preferredFramesPerSecond = 60
    display.add(to: .main, forMode: .common)
    link = display
    playbackButton.configuration = .filled()
    playbackButton.configuration?.cornerStyle = .capsule
    playbackButton.configuration?.baseBackgroundColor = UIColor(white: 0.08, alpha: 0.78)
    playbackButton.configuration?.baseForegroundColor = .white
    playbackButton.configuration?.image = UIImage(systemName: "speedometer")
    playbackButton.configuration?.imagePadding = 5
    playbackButton.showsMenuAsPrimaryAction = true
    playbackButton.accessibilityLabel = "Playback settings"
    playbackButton.layer.zPosition = 10
    view.addSubview(playbackButton)
    updatePlaybackMenu()
    view.setNeedsLayout()
    #if DEBUG
      TouchRehearsal.begin(in: view, touch: touch)
    #endif
  }
  private func updatePlaybackMenu() {
    playbackButton.configuration?.title = String(format: "%g×", playbackSpeed)
    var actions: [UIMenuElement] = [1.0, 1.5, 2.0].map { value in
      UIAction(title: String(format: "%g×", value), state: playbackSpeed == value ? .on : .off) { [weak self] _ in
        self?.setPlaybackSpeed(value)
      }
    }
    let speed = UIMenu(title: "Speed (audio off above 1×)", options: .displayInline, children: actions)
    actions = [
      UIAction(title: "Smoother 3D", image: UIImage(systemName: "gauge.medium"),
               state: balancedGraphics ? .on : .off) { [weak self] _ in
        guard let self else { return }
        balancedGraphics.toggle()
        UserDefaults.standard.set(balancedGraphics, forKey: "personal.graphics.smooth")
        previousField = nil
        view.setNeedsLayout()
        updatePlaybackMenu()
      },
    ]
    let graphics = UIMenu(title: "Graphics", options: .displayInline, children: actions)
    #if EMERALD_PACKAGE
    playbackButton.menu = UIMenu(children: [
      speed, graphics,
      UIAction(title: "Cheat codes…", image: UIImage(systemName: "list.bullet.rectangle")) { [weak self] _ in
        self?.editCheats()
      }
    ])
    #else
    playbackButton.menu = UIMenu(children: [speed, graphics])
    #endif
  }
  private func setPlaybackSpeed(_ value: Double) {
    guard value != playbackSpeed else { return }
    // Stop the audio callback before resetting the shared ring. While fast
    // forwarding the core still advances every frame, but audio is muted.
    audio.pause()
    playbackSpeed = value
    previousField = nil
    if value == 1, link?.isPaused == false { audio.start() }
    updatePlaybackMenu()
  }
  #if EMERALD_PACKAGE
  private func editCheats() {
    guard let game, presentedViewController == nil, !game.cartridge.rescuePreview else { return }
    letGo()
    audio.pause()
    link?.isPaused = true
    let editor = PersonalCheatEditor(key: game.cartridge.digest, apply: { [weak self, weak game] lines, format in
      guard let self, let game, self.game === game else { return false }
      return lines.withCString { gameSetCheats($0, format) }
    }, close: { [weak self] in
      self?.dismiss(animated: true) { self?.resume() }
    })
    let sheet = UIHostingController(rootView: editor)
    sheet.isModalInPresentation = true
    present(sheet, animated: true)
  }
  #endif
  /// Every change between the 3D view and the original picture.
  func flip() {
    guard let game else { return }
    letGo()
    if game.original, let renderer, !renderer.transform.active,
      ArcadeSeat.take(over: view, box: renderer.originalRect)
    {
      // The machine in the picture stands up by itself.
      game.original = false
      view.setNeedsLayout()
      return
    }
    renderer?.transform.completion = { [weak self] _ in self?.view.setNeedsLayout() }
    renderer?.transform.flip(game, in: view) { [weak self] in self?.flip() }
  }
  private func letGo() {
    controls.stick.release()
    controls.cross.release()
    touch.drop()
    game?.pad = Pad()
  }
  // The live world without a battle on top. The same frame that cuts to an
  // arena changes the framing and the controls.
  private var roaming: Bool {
    guard native, let game, game.field, !game.pair.active,
      let emerald = game.profile as? EmeraldProfile
    else { return false }
    // The PC moves a grid cursor with the regular stick and A/B. The
    // walking pilot consumes directions while a field script has the lock.
    return emerald.encounter.mode == 0 && !emerald.encounter.departing
      && !emerald.decorations.active
  }
  private var fighting: Bool {
    guard native, let game, !game.original, !living, !game.panels.visible else { return false }
    return !encounterHUD.isHidden || !pairHUD.isHidden
  }
  private var stage: TouchPilot.Stage {
    guard let game else { return .waiting }
    if game.dialogue.startMenu.page != nil || (game.dialogue.page?.choice ?? -1) >= 0 { return .choosing }
    return game.dialogue.page != nil || game.panels.visible || gameLocked() ? .waiting : .walking
  }
  /// Screens that only show something go on with a tap anywhere, as with A.
  private var passive: Bool {
    if fighting, let e = (game?.profile as? EmeraldProfile)?.encounter {
      let bare = [partyHUD, bagHUD, summaryHUD, tacticsHUD].allSatisfy { $0.isHidden }
      // Two against two: only while no move, target or answer is open.
      if !pairHUD.isHidden { return bare && game?.pair.page?.canAdvance == true }
      return bare && !encounterHUD.isHidden && e.mode == 3 && !(e.duel.active && e.duel.choices)
    }
    guard covered, let game else { return false }
    func idle(_ hud: UIView) -> Bool { !hud.isHidden && !hud.subviews.contains { $0 is UIControl && !$0.isHidden } }
    if !game.panels.visible { return idle(openingHUD) }
    return view.subviews.contains {
      !$0.isHidden && ($0 is HallHUD || $0 is EvolutionHUD || $0 is DexEntryHUD || $0 is HealingHUD)
        || $0 is HatchHUD && idle($0)
    }
  }
  /// Bag, party, box and the other panels need no keys and may use the whole
  /// screen. Anything unlisted keeps the deck.
  private var panelled: Bool {
    guard native, let game, !game.original, !living, encounterHUD.isHidden, pairHUD.isHidden else { return false }
    // Game Corner and decoration controls still use the handheld keys.
    if game.panels.visible {
      return sheets.contains { !$0.isHidden } && !sheets.contains {
          !$0.isHidden
            && ($0 is LotteryHUD || $0 is GameCornerHUD
              || $0 is DecorationHUD)
      }
    }
    if !openingHUD.isHidden { return !game.playingOpening }
    if !clockHUD.isHidden { return true }
    return [partyHUD, bagHUD, marketHUD, bookHUD, storageHUD, trainerCardHUD, tacticsHUD, summaryHUD]
      .contains { !$0.isHidden }
  }
  func start(_ item: Cartridge) throws {
    if game?.cartridge.slot == item.slot { return }
    guard let renderer else { return }
    let data = try Data(contentsOf: item.url, options: .mappedIfSafe)
    guard Library.identify(data) == item.digest, gameRecognizes(item.url.path) else {
      throw Library.Failure.unsupported
    }
    letGo()
    try game?.suspend()
    audio.pause()
    self.renderer?.transform.cancel()
    game = nil
    tactile.reset()
    gameClose()
    #if EMERALD_PACKAGE
      try Library.recover(item)
    #else
      try SaveBackup.recover(item)
    #endif
    let enhancement = renderer.prepare(item)
    #if EMERALD_PACKAGE
      guard enhancement != nil else { throw CocoaError(.fileReadCorruptFile) }
    #endif
    let session = try Session(item, enhancement: enhancement)
    session.drawable = { [weak renderer, weak session] in
      guard let renderer, let session else { return true }
      return renderer.ready(session)
    }
    game = session
    unclaimedTicks = 0
    waitingSince = nil
    preparation.stopAnimating()
    poisonWash.update(0, on: screen.layer)
    dialogueHUD.update(nil)
    startHUD.update(nil)
    partyHUD.update(nil)
    bagHUD.update(nil)
    marketHUD.update(nil, field: false)
    bookHUD.update(nil)
    storageHUD.update(nil)
    trainerCardHUD.update(nil)
    tacticsHUD.update(nil)
    pairHUD.update(nil)
    summaryHUD.update(nil)
    locationHUD.beginSession()
    hillWatch.update(false)
    panels.update(nil)
    openingHUD.update(nil)
    clockHUD.update(nil)
    if let profile = game?.profile as? EmeraldProfile {
      profile.encounter.available = renderer.supportsRescue
      #if DEBUG
        profile.tiled = ProcessInfo.processInfo.arguments.contains("-Tiled")
      #endif
      profile.sample()
    }
    #if DEBUG
      let args = ProcessInfo.processInfo.arguments
      if args.contains("-UITest"), let i = args.firstIndex(of: "-State"), i + 1 < args.count {
        let data = try Data(contentsOf: URL(fileURLWithPath: args[i + 1]))
        _ = data.withUnsafeBytes { gameRestore($0.baseAddress, data.count) }
        gameStep(0)
        game?.profile?.sample()
      }
    #endif
    if !ProcessInfo.processInfo.arguments.contains("-UITest") {
      UserDefaults.standard.set(item.slot, forKey: "current")
    }
    playbackSpeed = 1
    updatePlaybackMenu()
    audio.clock.reset(sessionStep: true)
    lastField = nil
    // Another cartridge has its keys at once. Emerald gets a moment to show its own controls.
    let own = native && game?.profile is EmeraldProfile
    away = own ? 0 : 60
    if own { controls.isHidden = true }
    audio.start()
    view.setNeedsLayout()
  }
  func report(_ error: Error) {
    let alert = UIAlertController(
      title: "Couldn’t open game", message: error.localizedDescription, preferredStyle: .alert)
    alert.addAction(
      UIAlertAction(title: "Library", style: .default) { [weak self] _ in self?.showLibrary() })
    present(alert, animated: true)
  }
  func showLibrary() {
    guard presentedViewController == nil else { return }
    tactile.reset()
    audio.pause()
    link?.isPaused = true
    letGo()
    // Save before presenting the shelf. The app may be closed from there
    // without a cartridge swap or another frame of gameplay.
    do {
      try game?.suspend()
    } catch {
      let alert = UIAlertController(
        title: "Couldn’t save your place", message: error.localizedDescription,
        preferredStyle: .alert)
      alert.addAction(
        UIAlertAction(title: "Return to game", style: .default) { [weak self] _ in
          self?.resume()
        })
      present(alert, animated: true)
      return
    }
    #if EMERALD_PACKAGE
    openShelf?()
    #else
    do {
      try Shelf.openLibrary(on: self, games: Library.entries(), current: { [weak self] in self?.game?.cartridge.slot },
        stop: { [weak self] in
          guard let self else { throw SaveBackup.Failure.busy }
          try game?.suspend()
          renderer?.transform.cancel()
          game = nil
          tactile.reset()
          gameClose()
        },
        start: { [weak self] in try self?.start($0) },
        resume: { [weak self] in self?.resume() },
        camera: { [weak self] in self },
        report: { [weak self] in self?.report($0) })
    } catch { report(error) }
    #endif
  }
  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    resume()
  }
  func fail(_ reason: String) {
    NSLog("%@", reason)
    let label = UILabel(frame: view.bounds)
    label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    label.numberOfLines = 0
    label.text = reason
    label.textColor = .white
    label.textAlignment = .center
    view.addSubview(label)
  }
  private var late = [ObjectIdentifier: () -> Void]()
  private func later<V: UIView>(_ view: V, _ arrange: @escaping (V) -> Void) {
    if view.isHidden { late[ObjectIdentifier(view)] = { arrange(view) } } else { arrange(view) }
  }
  private func arrive(_ view: UIView) {
    if !view.isHidden { late.removeValue(forKey: ObjectIdentifier(view))?() }
  }
  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    guard let game else { return }
    var hinge: CGRect?
    if #available(iOS 27.1, *) { hinge = view.reservedRegions(kind: .division).first?.frame }
    #if DEBUG
      let args = ProcessInfo.processInfo.arguments
      if args.contains("-Book") {
        hinge = CGRect(x: view.bounds.midX - 8, y: 0, width: 16, height: view.bounds.height)
      }
      if args.contains("-Table") {
        hinge = CGRect(x: 0, y: view.bounds.midY - 8, width: view.bounds.width, height: 16)
      }
    #endif
    // The 3D camera, HUD and touch targets share the entire inner display.
    // Only the physical Classic case has a seam between its two halves.
    let division = game.original || game.playingOpening ? hinge : nil
    let layout = Layout(view.bounds, division: division, classic: !game.field)
    let safe = view.safeAreaInsets
    playbackButton.frame = CGRect(x: view.bounds.midX - 44, y: safe.top + 4, width: 88, height: 40)
    view.bringSubviewToFront(playbackButton)
    let wide = living || covered
    let scene = wide ? Layout(world: view.bounds, safe: safe, division: nil) : layout
    let sheet = wide ? Layout(world: view.bounds, safe: .zero, division: nil) : layout
    touch.frame = view.bounds
    onward.frame = view.bounds
    let plates = TouchLayout(view.bounds, safe: safe, layout: scene)
    touch.arrange(plates)
    openBag.frame = CGRect(
      x: layout.screen.midX - 75, y: layout.screen.maxY - (layout.mode == .field ? 82 : 55),
      width: 150, height: 46)
    pairHUD.frame = view.bounds
    let pairLayout = Layout(view.bounds, division: nil, classic: false)
    game.pairScreen = pairLayout.screen
    if pairHUD.arrange(pairLayout, safe: view.bounds.inset(by: view.safeAreaInsets)) {
      game.pairStage = pairHUD.stage
    } else {
      game.pairStage = .zero
      game.pair.reset()
    }
    encounterHUD.frame = view.bounds
    encounterHUD.layout = layout
    encounterHUD.setNeedsLayout()
    dialogueHUD.arrange(scene, safe: view.safeAreaInsets)
    startHUD.arrange(sheet, safe: view.safeAreaInsets)
    screen.frame = view.bounds
    var available = sheet.screen.intersection(view.bounds.inset(by: view.safeAreaInsets))
    if wide { available = plates.clear(available) }
    if scene.mode == .field && !wide {
      // Reserve the thumb tracks when menus or dialog need the whole framebuffer.
      available = available.insetBy(dx: min(154, available.width * 0.205), dy: 0)
      available.origin.y += 58
      available.size.height -= 58
    }
    locationHUD.arrange(available)
    partyHUD.arrange(sheet, available: available)
    bagHUD.arrange(sheet, available: available)
    // Hidden, these three still draw themselves anew for a new size, which would hold up the
    // first pictures of a flip. They take their places when they are shown.
    late = [:]
    let room = available
    later(marketHUD) { $0.arrange(sheet, available: room) }
    later(bookHUD) { $0.arrange(sheet, available: room) }
    later(storageHUD) { $0.arrange(sheet, available: room) }
    trainerCardHUD.arrange(sheet, available: available)
    tacticsHUD.arrange(available: available)
    summaryHUD.arrange(sheet, available: available)
    hillWatch.arrange(layout.screen.intersection(view.bounds.inset(by: safe)))
    panels.arrange(sheet, available: available)
    let pageArea = available
    clockHUD.arrange(sheet, available: available)
    if wide { available = layout.screen.intersection(view.bounds.inset(by: safe)) }
    // Wherever the original picture is shown upright, it goes from edge to edge above its own hardware.
    let still = game.original || game.playingOpening || native && renderer?.transform.active == true
    let upright =
      controls.deckAvailable
      ? DeckPlan(view.bounds, safe: safe, division: still ? hinge : nil) : nil
    let plan = still || !game.field ? upright : nil
    if let upright, plan != nil || wide { available = upright.framed }
    let sizeOnGlass = min(available.width / 240, available.height / 160) * 0.96
    let picture = CGRect(
      x: available.midX - 120 * sizeOnGlass, y: available.midY - 80 * sizeOnGlass,
      width: 240 * sizeOnGlass, height: 160 * sizeOnGlass)
    openingHUD.arrange(sheet, available: pageArea, picture: picture)
    renderer?.originalRect = available.applying(
      CGAffineTransform(scaleX: 1 / view.bounds.width, y: 1 / view.bounds.height))
    renderer?.glass = !living  // Needs a quiet ground only under the keys
    renderer?.focusFraction = living && scene.mode == .portrait ? V2(1, 1.14) : V2(
      Float(layout.screen.width / view.bounds.width),
      Float(layout.screen.height / view.bounds.height))
    let size = screen.bounds.size
    #if targetEnvironment(macCatalyst)
      let scale = view.window?.screen.scale ?? 2
    #else
      let scale = view.window?.screen.nativeScale ?? 2
    #endif
    // A slightly smaller 3D drawable lowers GPU cost and helps audio keep up.
    // Native resolution remains available; the original pixel view is unchanged.
    let renderScale: CGFloat = balancedGraphics && !still ? 0.78 : 1
    let pixels = CGSize(
      width: max(1, (size.width * scale * renderScale).rounded()),
      height: max(1, (size.height * scale * renderScale).rounded())
    )
    if screen.drawableSize != pixels { screen.drawableSize = pixels }
    // On the way to 3D the keys fade where they are. They take their new places afterwards.
    controls.arrange(
      still ? Layout(view.bounds, division: hinge, classic: true) : layout, view.safeAreaInsets,
      still, game.field, game.profile != nil && !game.playingOpening,
      game.cartridge.title, plan: plan)
    if native, renderer?.transform.active == true { fly() } else { renderer?.transform.seat = nil }
    slide(native && renderer?.transform.active == true ? seated : controls.isHidden ? 0 : 1)
  }
  private var flight: DeckPlan.Flight?
  /// The picture moves with the eye, and the flip begins from wherever it is.
  private func fly() {
    guard let plan = controls.plan, plan.window != nil, let renderer, renderer.transform.active else {
      flight = nil
      renderer?.transform.seat = nil
      return
    }
    var f = plan.flight(CGFloat(renderer.transform.presence) / 0.5, across: view.bounds.width)
    if UIAccessibility.isReduceMotionEnabled {
      f = DeckPlan.Flight()
      f.framed = plan.framed
      f.gone = min(1, CGFloat(renderer.transform.presence) * 2)
    }
    let box = f.framed.applying(CGAffineTransform(scaleX: 1 / view.bounds.width, y: 1 / view.bounds.height))
    renderer.originalRect = box
    renderer.transform.seat = box
    flight = f
  }
  /// The case and cartridge image follow the same optical centre. Keep
  /// the case until its LCD clears the bounds, then retire it as one layer.
  private var seated: CGFloat {
    CGFloat(renderer?.transform.presence ?? 0) < 0.5 ? 1 : 0
  }
  private func slide(_ t: CGFloat) {
    renderer?.framed = controls.plan != nil && t >= 1 && !controls.isHidden
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    guard let plan = controls.plan else {
      controls.layer.sublayerTransform = CATransform3DIdentity
      controls.layer.opacity = 1
      return
    }
    let f = renderer?.transform.active == true ? flight ?? DeckPlan.Flight() : DeckPlan.Flight()
    let c = CGPoint(x: controls.frame.midX, y: controls.frame.midY)
    controls.layer.sublayerTransform = plan.growth(f, about: c)
    controls.layer.opacity = Float(1 - f.gone)
    controls.shell.pass(f.way)
  }
  @objc func pause() {
    tactile.reset()
    audio.pause()
    link?.isPaused = true
    letGo()
    game?.panels.reset()
    game?.opening.reset()
    game?.clock.reset()
    do { try game?.suspend() } catch { fail("Resume save failed · \(error)") }
  }
  @objc func resume() {
    let modal = presentedViewController ?? parent?.presentedViewController
    let hidden = modal != nil && !isOpeningFromLibrary(modal)
    link?.isPaused = hidden
    if !hidden && game != nil && playbackSpeed == 1 { audio.start() }
  }
  // A first-time Metal compile can outlast the approach to an arena.
  // Keep the last drawable and pause input sampling at this exact tick.
  // The display link continues polling without blocking the main thread.
  private func holdScene(_ game: Session, at time: CFTimeInterval) {
    if waitingSince == nil {
      waitingSince = time
      previousField = nil
      letGo()
    }
    if game.awaitingPresentation || renderer?.failedToPrepare(game) == true {
      preparation.stopAnimating()
      link?.isPaused = true
      audio.pause()
      let alert = UIAlertController(
        title: game.awaitingPresentation
          ? "Enhanced screen unavailable" : "Couldn’t prepare this scene",
        message: "Your game is paused. You can return to the library or switch to Classic.",
        preferredStyle: .alert)
      if !game.awaitingPresentation {
        let retry = UIAlertAction(title: "Try Again", style: .default) { [weak self, weak game] _ in
          guard let self, let game, game === self.game else { return }
          self.renderer?.retryPreparation(game)
          self.waitingSince = CACurrentMediaTime()
          self.resume()
        }
        alert.addAction(retry)
        alert.preferredAction = retry
      }
      alert.addAction(
        UIAlertAction(title: "Library", style: .default) { [weak self] _ in
          self?.showLibrary()
        })
      alert.addAction(
        UIAlertAction(title: "Classic", style: .default) { [weak self, weak game] _ in
          game?.original = true
          self?.resume()
        })
      present(alert, animated: true)
    } else if time - (waitingSince ?? time) > 0.3 && !preparation.isAnimating {
      preparation.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
      preparation.autoresizingMask = [
        .flexibleTopMargin, .flexibleBottomMargin, .flexibleLeftMargin, .flexibleRightMargin,
      ]
      preparation.accessibilityLabel = "Preparing scene"
      view.addSubview(preparation)
      preparation.startAnimating()
    }
  }

  @objc func tick(_ sender: CADisplayLink) {
    guard let game, screen.bounds.width > 0 else { return }
    last = sender.timestamp
    let field = game.profile as? EmeraldProfile
    let due = audio.clock.ticks(at: sender.timestamp, rate: game.rate * playbackSpeed)
    let resumedFrame = waitingSince != nil
    if resumedFrame {
      if game.pending {
        holdScene(game, at: sender.timestamp)
        return
      }
      waitingSince = nil
      preparation.stopAnimating()
    }
    // Present the suspended tick before accepting another input. Keep the
    // display clock current while held so there is no burst of catch-up.
    let ticks = resumedFrame ? 0 : due
    let canMove = living && !covered && renderer?.transform.active != true
    let strike =
      !covered && (renderer?.movingBattle(game) != nil || renderer?.movingPair(game) == true)
    let walking = canMove && (field?.follow.walking ?? 0) != 0
    motion.update(
      sender, moving: !balancedGraphics && playbackSpeed == 1 && (walking || strike),
      display: view.window?.screen)
    let fast = !balancedGraphics && playbackSpeed == 1 && motion.fast && sender.targetTimestamp - sender.timestamp < 1 / 66.0
    let smooth = canMove && fast && !strike
    if !smooth { previousField = nil }
    for i in 0..<ticks {
      if roaming != living {
        letGo()
        living = roaming
        field?.follow.touch.enabled = living
      }
      if living, let field { game.pad = touch.pilot.frame(field, stage: stage) }
      #if targetEnvironment(macCatalyst)
        MacKeys.merge(&game.pad)
      #endif
      if smooth && i == ticks - 1 {
        previousField = game.presentation
        previousMap = field?.mapID
      }
      if unclaimedTicks > 0 { game.pad = Pad() }
      game.tick()
      if game.awaitingPresentation {
        if unclaimedTicks == 0 {
          previousField = nil
          letGo()
        }
        unclaimedTicks += 1
        // Do not send taps into an unseen screen. A short handoff can
        // complete on the next emulated tick. A persistent gap needs
        // an explicit choice, just like a failed shader or missing art.
        if unclaimedTicks >= 60 {
          holdScene(game, at: sender.timestamp)
          return
        }
      } else {
        unclaimedTicks = 0
      }
      tactile.update(game.original ? nil : (game.profile as? EmeraldProfile)?.encounter,
                     at: sender.targetTimestamp)
      audio.sample(game)
      if game.pending {
        holdScene(game, at: sender.timestamp)
        return
      }
    }
    // Keep the last complete panel and its drawable together on a handoff.
    if game.awaitingPresentation { return }
    // HUD timers and the cartridge advance together, even on a 120 Hz panel.
    if ticks > 0 || resumedFrame { refreshHUD(game) }
    if !living || previousMap != field?.mapID || covered || renderer?.transform.active == true {
      previousField = nil
    }
    subframe = (smooth || (fast && strike)) ? Float(audio.clock.fraction) : 1
    #if DEBUG && PERF_TRACE
      PhoneLog.shared.tick(walking: living && (field?.follow.walking ?? 0) != 0, interpolated: previousField != nil)
    #endif
    // A repeated 2D refresh would upload exactly the same cartridge framebuffer.
    if ticks == 0 && !resumedFrame && renderer?.transform.active != true {
      if !game.field || motion.fast && !canMove && !strike { return }
    }
    // MTKView retires its cached drawable at the end of draw().
    let opacity: CGFloat = game.field || renderer?.transform.active == true ? CGFloat(field?.sceneOpacity ?? 1) : 1
    let wave = game.field && !game.original ? field?.surfTransition : nil
    updateWave(wave)
    let alpha: CGFloat = wave == nil ? opacity : 1
    if screen.alpha != alpha { screen.alpha = alpha }
    if controls.plan != nil, !controls.isHidden {
      controls.shell.illuminate(gameVideo(), width: Int(gameWidth()), height: Int(gameHeight()))
    }
    fly()
    screen.draw()
    // The flip has just taken its step. The hardware takes the same one in the same frame.
    if native, controls.plan != nil, renderer?.transform.active == true { slide(seated) }
  }
  private var wasOpening = false
  private func refreshHUD(_ game: Session) {
    if wasOpening != game.playingOpening {
      wasOpening = game.playingOpening
      view.setNeedsLayout()
      view.layoutIfNeeded()
    }
    let emerald = game.profile as? EmeraldProfile
    if lastField != game.field || living != roaming || touch.isHidden == roaming && !plated {
      lastField = game.field
      living = roaming
      emerald?.follow.touch.enabled = living
      touch.serves = living ? .field : touch.serves
      touch.isHidden = !living && !plated
      view.setNeedsLayout()
      view.layoutIfNeeded()
    }
    openBag.isHidden = native || !game.field || emerald?.bagAvailable != true
    // Never the new battle display over the cartridge's own.
    if let emerald { ArcadeStage.approaching(emerald.mapID) }
    let plain = game.original
    pairHUD.update(plain ? nil : game.pair)
    encounterHUD.update(plain || game.pair.active || game.panels.replacesBattleHUD ? nil : emerald?.encounter)
    let showFieldHUD = !plain && game.field && encounterHUD.isHidden && !game.panels.visible
    locationHUD.update(showFieldHUD && !game.pair.active)
    hillWatch.update(showFieldHUD)
    dialogueHUD.update(game.field && encounterHUD.isHidden ? game.dialogue : nil)
    startHUD.update(game.field && encounterHUD.isHidden ? game.dialogue.startMenu : nil)
    // Closing a menu still cancels tracking and releases held buttons.
    // Skip only repeat clears in the same session, never an active page.
    let empty = !game.original && !game.hasMenuPage
    if !empty || clearedMenus !== game {
      partyHUD.update(game.original ? nil : game.dialogue.party)
      bagHUD.update(game.original ? nil : game.dialogue.bag)
      marketHUD.update(game.original ? nil : game.dialogue.market, field: game.field)
      bookHUD.update(game.original ? nil : game.dialogue.book)
      storageHUD.update(game.original ? nil : game.dialogue.storage)
      for hud in [marketHUD, bookHUD, storageHUD] as [UIView] { arrive(hud) }
      trainerCardHUD.update(game.original ? nil : game.dialogue.trainerCard)
      tacticsHUD.update(game.original ? nil : game.dialogue.tactics)
      summaryHUD.update(game.original ? nil : game.dialogue.summary)
      clearedMenus = empty ? game : nil
    }
    panels.update(game.original ? nil : game.panels, field: game.field)
    openingHUD.update(game.original || game.field || game.panels.visible ? nil : game.opening)
    clockHUD.update(game.original || game.field ? nil : game.clock)
    // One page follows another with a few empty frames between them.
    lapse = panelled ? 0 : lapse + 1
    let cover = panelled || covered && !living && !game.original && lapse < 14
    if cover != covered {
      covered = cover
      view.setNeedsLayout()
      view.layoutIfNeeded()
    }
    let plate = covered || fighting
    if plate != plated {
      plated = plate
      touch.serves = plated ? .panel : .field
      plated ? view.bringSubviewToFront(touch) : view.insertSubview(touch, aboveSubview: controls)
      if !living { touch.isHidden = !plated }
    }
    if view.subviews.last !== playbackButton { view.bringSubviewToFront(playbackButton) }
    if onward.isHidden == passive {
      onward.isHidden.toggle()
      if onward.isHidden { game.pad.keys &= ~1 }
    }
    revealKeys(
      !living && !covered && pairHUD.isHidden && encounterHUD.isHidden
        && (game.original || emerald?.encounter.departing != true))
    let poison = !plain && game.field && !game.pair.active ? emerald?.poisonWalk : nil
    poisonWash.update(poison?.pulse ?? 0, on: screen.layer)
    if renderer?.transform.active != true {
      dialogueHUD.alpha = 1 - CGFloat(poison?.dim ?? 0) / 16
    }
    if living {
      var around = TouchField()
      touch.update(touchFieldRead(&around) ? around : nil, stage: stage)
    }
    #if DEBUG
      if case .town(let p, _) = game.presentation {
        controls.stick.accessibilityValue =
          String(format: "town %.2f %.2f", p.x, p.y) + (renderer?.wide == true ? " wide" : "")
      } else {
        controls.stick.accessibilityValue = "original"
      }
      touch.pad.accessibilityValue = controls.stick.accessibilityValue
    #endif
  }
  // Doors, fades and battle cuts leave the live field for a few frames. Only a
  // screen that stays brings the keys back, and they arrive as it settles.
  private func revealKeys(_ wanted: Bool) {
    if game?.original == true { ArcadeSeat.cancel() }
    if let left = ArcadeSeat.keys() {
      // A machine of the Game Corner stands up out of the picture, under the keys.
      controls.isHidden = false
      controls.alpha = left
      controls.layer.zPosition = 5
      controls.isUserInteractionEnabled = false
      return
    }
    if controls.layer.zPosition != 0 {
      controls.layer.zPosition = 0
      controls.alpha = 1
      controls.isHidden = !wanted
    }
    if native, let change = renderer?.transform, change.active {
      // Between the two pictures the keys leave first and settle in last.
      if controls.plan != nil {
        controls.isHidden = seated <= 0
      } else {
        let t = CGFloat(max(0, min(1, 1 - change.presence / 0.4)))
        controls.alpha = t * t * (3 - 2 * t)
        controls.isHidden = t <= 0
      }
      controls.isUserInteractionEnabled = game?.original == true
      let u = CGFloat(max(0, min(1, (change.presence - 0.55) / 0.4)))
      let ease = max(0.02, u * u * (3 - 2 * u))  // Below that nothing would take a touch.
      for v in [touch, dialogueHUD, startHUD, encounterHUD, pairHUD] as [UIView] { v.alpha = ease }
      return
    }
    if !controls.isUserInteractionEnabled { controls.isUserInteractionEnabled = true }
    if touch.alpha < 1 {
      for v in [touch, dialogueHUD, startHUD, encounterHUD, pairHUD] as [UIView] { v.alpha = 1 }
    }
    away = living || covered ? 0 : away + 1
    let show =
      wanted && (!native || game?.original == true || game?.playingOpening == true || away > 26)
    guard controls.isHidden == show else {
      if show, controls.plan != nil, renderer?.framed == false { slide(1) }
      return
    }
    controls.isHidden = !show
    if controls.plan != nil {
      slide(show ? 1 : 0)
      guard native, show, !UIAccessibility.isReduceMotionEnabled else { return }
      let appear = CABasicAnimation(keyPath: "opacity")
      appear.fromValue = 0
      appear.duration = 0.22
      controls.layer.add(appear, forKey: "appear")
      return
    }
    guard native, show else { return }
    controls.alpha = 0
    UIView.animate(withDuration: 0.22, delay: 0, options: .allowUserInteraction) { self.controls.alpha = 1 }
  }
  func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
  func draw(in view: MTKView) {
    guard let game, waitingSince == nil, !game.awaitingPresentation, !ArcadeSeat.waiting else {
      return
    }
    renderer?.present(game, in: view, time: last, previous: previousField, fraction: subframe)
  }
}

extension GameController: ShelfCamera {
  var awaitsProjection: Bool {
    guard let game, !game.original else { return false }
    return renderer?.ready(game) != true
  }

  var shelfProjection: simd_float4x4? {
    guard let game, game.field, !game.pair.active, let profile = game.profile as? EmeraldProfile,
      profile.encounter.mode == 0, renderer?.ready(game) == true,
      let camera = renderer?.camera, camera != matrix_identity_float4x4,
      case .town(let origin, let poses) = game.presentation, profile.region?.indoor != true
    else { return nil }
    let at = poses[255]?.position ?? origin
    let ground = SIMD3<Float>(3.75, 0, 7.55), player = SIMD3<Float>(at.x, 0, at.y)
    let near = profile.mapID == Region.town && simd_length(player - ground) < 9
    var translation = matrix_identity_float4x4
    translation[3] = SIMD4(near ? ground : SIMD3(at.x, 0, at.y - 1), 1)
    let turn = simd_quatf(angle: 24 * .pi / 180, axis: [0, 1, 0])
    return camera * translation * simd_float4x4(turn)
  }
}


/// Request extra samples only while the camera moves. Keep menus, transitions,
/// and quiet scenes on their original cadence. Back off for a warm phone
/// or a renderer which cannot supply a meaningful number of extra pictures.
@MainActor private struct FieldCadence {
  private var target = 60
  var fast: Bool { target > 60 }
  private var until = 0.0, measureFrom = 0.0, retry = 0.0
  private var frames = 0

  mutating func update(_ link: CADisplayLink, moving: Bool, display: UIScreen?) {
    let now = link.timestamp
    if moving { until = now + 0.35 }
    if !fast, now >= until || now < retry { return }
    if fast, now < until {
      frames += 1
      if now - measureFrom < 1 { return }
    }
    let process = ProcessInfo.processInfo
    let maximum = min(120, display?.maximumFramesPerSecond ?? 60)
    let warm = process.thermalState != .nominal || process.isLowPowerModeEnabled
    var next = maximum
    if warm || maximum <= 60 {
      retry = now + 10
    } else if fast && now < until {
      let rate = Double(frames) / (now - measureFrom)
      // A single GPU stall can spoil one second of an otherwise smooth
      // walk. Give the display a step at 80 Hz before a long cooldown.
      // Recover at 76 fps, hold at 68–76, back off on sustained misses.
      if target <= 80 && rate < 68 || rate < 45 {
        retry = now + 10
      } else if rate < 76 {
        next = min(maximum, 80)
      }
    }
    (measureFrom, frames) = (now, 0)
    if now >= until || now < retry { next = 60 }
    if target != next {
      target = next
      link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: Float(next), preferred: Float(next))
    }
  }
}
