@_implementationOnly import CartridgeCore
import CryptoKit
import Foundation
import simd

public protocol Enhancement: AnyObject {
  static var contract: Contract { get }
  init(_ snapshot: Snapshot, cartridge: Data)
  var cue: StageCue? { get }
  var panel: StagePanel? { get }
  func field() -> FieldView?
  func frame() -> [Instance]
  func controllerIntent(physical: Int32) -> Int32
}

public extension Enhancement {
  var cue: StageCue? { nil }
  var panel: StagePanel? { nil }
  func field() -> FieldView? { nil }
  func controllerIntent(physical: Int32) -> Int32 { physical }
}

public struct Instance {
  public let id: Int
  public let model: Model
  public let transform: simd_float4x4
  public let palette: [simd_float4x4]
  public let offsets: [Int: SIMD2<Float>]
  public let flash: Float
  public init(_ id: Int, model: Model, transform: simd_float4x4, palette: [simd_float4x4],
              offsets: [Int: SIMD2<Float>] = [:], flash: Float = 0) {
    self.offsets = offsets
    self.flash = flash
    self.id = id
    self.model = model
    self.transform = transform
    self.palette = palette
  }
}

public struct Cartridge: Identifiable {
  public let id: String, url: URL, title: String
  public let adapter: Enhancement.Type?
}

private func identity(_ file: URL) throws -> String {
  let info = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
  guard info.isRegularFile == true, (192...33_554_432).contains(info.fileSize ?? 0) else {
    throw ImportError.unsupported
  }
  let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
  return Insecure.SHA1.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}

@MainActor public struct Library {
  public let root: URL
  let adapters: [String: Enhancement.Type]
  let fm = FileManager.default
  private var games: URL { root.appendingPathComponent("Games") }
  private let formats = ["gb", "gbc", "gba"]
  public init(directory: URL, adapters: [Enhancement.Type]) {
    root = directory
    self.adapters = Dictionary(uniqueKeysWithValues: adapters.map { ($0.contract.revision, $0) })
  }
  public func entries() throws -> [Cartridge] {
    try fm.createDirectory(at: games, withIntermediateDirectories: true)
    let files = try fm.contentsOfDirectory(at: games, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
    return files.sorted { $0.path < $1.path }.compactMap { file in
      let key = file.deletingPathExtension().lastPathComponent
      guard formats.contains(file.pathExtension), key.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil else { return nil }
      let title = (try? String(contentsOf: file.appendingPathExtension("title"), encoding: .utf8)) ?? String(key.prefix(10))
      return Cartridge(id: key, url: file, title: title, adapter: adapters[key])
    }
  }
  public func add(_ url: URL) throws -> Cartridge {
    let ext = url.pathExtension.lowercased()
    guard formats.contains(ext) else { throw ImportError.unsupported }
    let existing = try entries()
    let temp = games.appendingPathComponent("." + UUID().uuidString + "." + ext)
    guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
      (192...33_554_432).contains(size) else { throw ImportError.unsupported }
    try Data(contentsOf: url).write(to: temp, options: .atomic)
    defer { try? fm.removeItem(at: temp) }
    guard gameRecognizes(temp.path) else { throw ImportError.unsupported }
    let key = try identity(temp)
    if let item = existing.first(where: { $0.id == key }) { return item }
    let file = games.appendingPathComponent(key + "." + ext)
    let title = url.deletingPathExtension().lastPathComponent
    try title.write(to: file.appendingPathExtension("title"), atomically: true, encoding: .utf8)
    try fm.moveItem(at: temp, to: file)
    return Cartridge(id: key, url: file, title: title, adapter: adapters[key])
  }
  public func store(for item: Cartridge) -> PackStore? {
    adapters[item.id].map { PackStore(directory: root, contract: $0.contract) }
  }
  public func open(_ item: Cartridge, classic: Bool = false) throws -> Session {
    guard try identity(item.url) == item.id else { throw ImportError.unsupported }
    return try Session(item, directory: root, store: classic ? nil : store(for: item))
  }
}

@MainActor public final class Session {
  private static weak var owner: Session?
  private let resume: URL, size: Int
  private var view: Enhancement?
  public private(set) var warnings: [String] = []
  public private(set) var field: FieldView?
  public private(set) var instances: [Instance] = []
  public var cue: StageCue? { view?.cue }
  public private(set) var panel: StagePanel?
  private var selection: GridSelection?
  public func select(_ choice: Int) {
    guard let panel, selection == nil else { return }
    selection = GridSelection(choice, panel: panel)
  }
  public let rate: Double, width: Int, height: Int
  public let cartridgeID: String
  public func setCheats(_ lines: String, format: Int32) -> Bool {
    precondition(Self.owner === self)
    return lines.withCString { gameSetCheats($0, format) }
  }
  public func clearAudio() {
    if Self.owner === self { gameClearAudio() }
  }
  public var display: Data {
    precondition(Self.owner === self)
    return Data(bytes: gameVideo(), count: width * height * 4)
  }
  public nonisolated static func drain(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, _ count: UInt32) {
    gameAudio(left, right, count)
  }
  fileprivate init(_ item: Cartridge, directory: URL, store: PackStore?) throws {
    guard Self.owner == nil else { throw ImportError.occupied }
    cartridgeID = item.id
    resume = directory.appendingPathComponent(item.id + "-v1.state")
    size = Int(gameBoot(item.url.path, directory.appendingPathComponent(item.id + ".sav").path))
    guard size > 0 else { throw ImportError.unsupported }
    rate = gameRate()
    width = Int(gameWidth())
    height = Int(gameHeight())
    do {
      if FileManager.default.fileExists(atPath: resume.path) {
        let data = try Data(contentsOf: resume)
        guard data.count == size, data.withUnsafeBytes({ gameRestore($0.baseAddress, $0.count) })
        else { throw ImportError.snapshot }
      }
    } catch {
      gameClose()
      throw error
    }
    do {
      if let adapter = item.adapter, let pack = try store?.snapshot() {
        warnings = pack.warnings
        view = try adapter.init(pack, cartridge: Data(contentsOf: item.url, options: .mappedIfSafe))
      }
    } catch { warnings = ["Using original video. " + error.localizedDescription] }
    Self.owner = self
  }
  public func step(_ keys: Int32) {
    precondition(Self.owner === self)
    if keys != 0 { selection = nil }
    let mask = selection?.next(panel) ?? keys
    if selection?.done == true { selection = nil }
    gameStep(view?.controllerIntent(physical: mask) ?? mask)
    instances = view?.frame() ?? []
    field = instances.isEmpty ? view?.field() : nil
    panel = instances.isEmpty && field == nil ? nil : view?.panel
  }
  public func save() throws {
    precondition(Self.owner === self)
    var data = Data(count: size)
    guard data.withUnsafeMutableBytes({ gameSave($0.baseAddress) }) else { throw ImportError.snapshot }
    try data.write(to: resume, options: .atomic)
  }
  public func close() throws {
    guard Self.owner === self else { return }
    try save()
    gameClose()
    Self.owner = nil
  }
}

public struct StageCue {
  public let actor, target, kind: Int
  public let phase, contact: Float
  public init(actor: Int, target: Int, kind: Int, phase: Float, contact: Float) {
    self.actor = actor
    self.target = target
    self.kind = kind
    self.phase = phase
    self.contact = contact
  }
}

public struct StagePanel: Equatable {
  public struct Meter: Equatable {
    public let title: String
    public let level, value, maximum, side: Int
    public init(title: String, level: Int, value: Int, maximum: Int, side: Int) {
      self.title = title
      self.level = level
      self.value = value
      self.maximum = maximum
      self.side = side
    }
  }
  public let fighters: [Meter], text: String, choices: [String], cursor: Int
  public init(fighters: [Meter], text: String, choices: [String], cursor: Int) {
    self.fighters = fighters
    self.text = text
    self.choices = choices
    self.cursor = cursor
  }
}

// Taps request a destination. Wait for an observed move and release before
// sending another direction. Discard stale requests when the owner changes.
struct GridSelection {
  let goal: Int, choices: [String], names: [String]
  var ticks = 0, last = -1, released = true, done = false
  init?(_ index: Int, panel: StagePanel) {
    guard panel.choices.count == 4, (0..<4).contains(index), !panel.choices[index].isEmpty,
          (0..<4).contains(panel.cursor) else { return nil }
    choices = panel.choices
    goal = index
    names = panel.fighters.map { $0.title }
  }
  mutating func next(_ panel: StagePanel?) -> Int32 {
    ticks += 1
    guard ticks <= 36, let panel, panel.choices == choices, names == panel.fighters.map({ $0.title }),
          (0..<4).contains(panel.cursor) else { done = true; return 0 }
    if !released { released = true; return 0 }
    let pos = panel.cursor
    guard pos != last else { return 0 }
    if pos == goal { done = true; return 1 }
    last = pos
    released = false
    if (pos ^ goal) & 1 != 0 && !choices[pos ^ 1].isEmpty { return pos & 1 == 0 ? 16 : 32 }
    if (pos ^ goal) & 2 != 0 && !choices[pos ^ 2].isEmpty { return pos < 2 ? 128 : 64 }
    done = true
    return 0
  }
}
