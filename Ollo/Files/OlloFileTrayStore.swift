import AppKit
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

enum OlloFileTrayActionStyle: String, CaseIterable, Identifiable {
  case classicInline
  case floatingPanel

  var id: String { rawValue }

  var title: String {
    switch self {
    case .classicInline: "经典内联模式"
    case .floatingPanel: "底部悬浮操作窗"
    }
  }
}

struct OlloFileTrayItem: Identifiable, Equatable {
  let id: UUID
  var url: URL
  let addedAt: Date

  init(id: UUID = UUID(), url: URL, addedAt: Date = Date()) {
    self.id = id
    self.url = url.standardizedFileURL
    self.addedAt = addedAt
  }

  var displayName: String {
    url.lastPathComponent
  }

  var fileExtension: String {
    url.pathExtension.lowercased()
  }

  var isDirectory: Bool {
    (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
  }
}

enum OlloFileConversionFormat: String, CaseIterable, Identifiable {
  case png
  case jpeg
  case heic
  case tiff
  case pdf
  case zip

  var id: String { rawValue }

  var title: String {
    switch self {
    case .png: "PNG"
    case .jpeg: "JPG"
    case .heic: "HEIC"
    case .tiff: "TIFF"
    case .pdf: "PDF"
    case .zip: "ZIP"
    }
  }

  var fileExtension: String {
    switch self {
    case .png: "png"
    case .jpeg: "jpg"
    case .heic: "heic"
    case .tiff: "tiff"
    case .pdf: "pdf"
    case .zip: "zip"
    }
  }

  var utType: UTType? {
    switch self {
    case .png: .png
    case .jpeg: .jpeg
    case .heic: .heic
    case .tiff: .tiff
    case .pdf: .pdf
    case .zip: .zip
    }
  }

  var isImageTarget: Bool {
    switch self {
    case .png, .jpeg, .heic, .tiff: true
    case .pdf, .zip: false
    }
  }
}

enum OlloFileConverter {
  static func isImageFile(_ url: URL) -> Bool {
    guard
      let type = UTType(filenameExtension: url.pathExtension.lowercased())
    else {
      return false
    }
    return type.conforms(to: .image) && !type.conforms(to: .svg)
  }

  static func availableFormats(for urls: [URL]) -> [OlloFileConversionFormat] {
    guard !urls.isEmpty else { return [] }
    let allImages = urls.allSatisfy(isImageFile)
    if allImages {
      let supportedDestinations = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
      var formats: [OlloFileConversionFormat] = [.png, .jpeg]
      if supportedDestinations.contains(UTType.heic.identifier) {
        formats.append(.heic)
      }
      formats.append(contentsOf: [.tiff, .pdf, .zip])
      return formats
    }
    return [.zip]
  }

  static func convert(urls: [URL], to format: OlloFileConversionFormat) async throws -> [URL] {
    try await Task.detached(priority: .userInitiated) {
      if format == .zip {
        return [try createZipArchive(from: urls)]
      }

      var outputs: [URL] = []
      for url in urls {
        let outputURL = uniqueOutputURL(
          in: url.deletingLastPathComponent(),
          baseName: url.deletingPathExtension().lastPathComponent,
          extension: format.fileExtension
        )
        if format == .pdf {
          try convertImageToPDF(sourceURL: url, destinationURL: outputURL)
        } else {
          try convertImage(sourceURL: url, destinationURL: outputURL, format: format)
        }
        outputs.append(outputURL)
      }
      return outputs
    }.value
  }

  private static func convertImage(
    sourceURL: URL,
    destinationURL: URL,
    format: OlloFileConversionFormat
  ) throws {
    guard
      let utType = format.utType,
      let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
      let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil),
      let destination = CGImageDestinationCreateWithURL(
        destinationURL as CFURL,
        utType.identifier as CFString,
        1,
        nil
      )
    else {
      throw CocoaError(.fileWriteUnknown)
    }

    var options: [CFString: Any] = [:]
    if format == .jpeg || format == .heic {
      options[kCGImageDestinationLossyCompressionQuality] = 0.90
    }
    CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
      throw CocoaError(.fileWriteUnknown)
    }
  }

  private static func convertImageToPDF(sourceURL: URL, destinationURL: URL) throws {
    guard
      let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
      let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else {
      throw CocoaError(.fileReadCorruptFile)
    }

    var mediaBox = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
    guard let context = CGContext(destinationURL as CFURL, mediaBox: &mediaBox, nil) else {
      throw CocoaError(.fileWriteUnknown)
    }
    context.beginPDFPage(nil)
    context.draw(cgImage, in: mediaBox)
    context.endPDFPage()
    context.closePDF()
  }

  private static func createZipArchive(from urls: [URL]) throws -> URL {
    guard let first = urls.first else {
      throw CocoaError(.fileNoSuchFile)
    }
    let directory = first.deletingLastPathComponent()
    let baseName =
      urls.count == 1
      ? first.deletingPathExtension().lastPathComponent
      : "Ollo 归档"
    let destinationURL = uniqueOutputURL(in: directory, baseName: baseName, extension: "zip")

    if urls.count == 1 {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
      process.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", first.path, destinationURL.path]
      try process.run()
      process.waitUntilExit()
      guard process.terminationStatus == 0 else {
        throw CocoaError(.fileWriteUnknown)
      }
      return destinationURL
    }

    // Multi-file archive: stage hard links or copies into a temporary folder so ditto packs them cleanly.
    let stagingDir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "OlloArchive-\(UUID().uuidString)",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: stagingDir) }

    for url in urls {
      let target = uniqueOutputURL(
        in: stagingDir,
        baseName: url.deletingPathExtension().lastPathComponent,
        extension: url.pathExtension
      )
      do {
        try FileManager.default.linkItem(at: url, to: target)
      } catch {
        try FileManager.default.copyItem(at: url, to: target)
      }
    }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    process.arguments = ["-c", "-k", "--sequesterRsrc", stagingDir.path, destinationURL.path]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw CocoaError(.fileWriteUnknown)
    }
    return destinationURL
  }

  static func uniqueOutputURL(
    in directory: URL,
    baseName: String,
    extension ext: String
  ) -> URL {
    let fm = FileManager.default
    let suffix = ext.isEmpty ? "" : ".\(ext)"
    var candidate = directory.appendingPathComponent("\(baseName)\(suffix)")
    var counter = 2
    while fm.fileExists(atPath: candidate.path) {
      candidate = directory.appendingPathComponent("\(baseName) \(counter)\(suffix)")
      counter += 1
    }
    return candidate
  }
}

@MainActor
final class OlloFileTrayStore: ObservableObject {
  static let shared = OlloFileTrayStore()

  private enum Keys {
    static let trayPaths = "OlloFileTray.itemPaths"
    static let historyPaths = "OlloFileTray.historyPaths"
    static let actionStyle = "OlloFileTray.actionStyle"
  }

  static let maxHistoryCount = 20

  @Published var actionStyle: OlloFileTrayActionStyle {
    didSet {
      guard oldValue != actionStyle else { return }
      userDefaults.set(actionStyle.rawValue, forKey: Keys.actionStyle)
    }
  }
  @Published private(set) var items: [OlloFileTrayItem] = []
  @Published private(set) var history: [OlloFileTrayItem] = []
  @Published private(set) var thumbnails: [URL: NSImage] = [:]
  @Published var selectedIDs: Set<UUID> = []
  @Published var isDraggingOut = false
  @Published var isPresentingModalUI = false
  @Published var renamingItemID: UUID? = nil
  @Published var showsHistory = false
  @Published var convertingURLs: [URL] = []
  @Published var isConverting = false
  @Published var lastStatusNotice: String? = nil

  var onWillPresentSystemSheet: (() -> Void)?

  private let userDefaults: UserDefaults
  private let fileManager: FileManager
  private var fallbackIcons: [URL: NSImage] = [:]
  private var inFlightThumbnailURLs: Set<URL> = []
  private var noticeTask: Task<Void, Never>?

  init(
    userDefaults: UserDefaults = .standard,
    fileManager: FileManager = .default
  ) {
    self.userDefaults = userDefaults
    self.fileManager = fileManager
    if let raw = userDefaults.string(forKey: Keys.actionStyle),
      let parsed = OlloFileTrayActionStyle(rawValue: raw)
    {
      self.actionStyle = parsed
    } else {
      self.actionStyle = .floatingPanel
    }
    loadPersistedState()
  }

  deinit {
    noticeTask?.cancel()
  }

  var allSelected: Bool {
    !items.isEmpty && items.allSatisfy { selectedIDs.contains($0.id) }
  }

  var shouldPreventAutoCollapse: Bool {
    isPresentingModalUI
      || isDraggingOut
      || renamingItemID != nil
      || showsHistory
      || !convertingURLs.isEmpty
      || isConverting
  }

  @discardableResult
  func addFiles(_ urls: [URL]) -> Int {
    var existingPaths = Set(items.map { $0.url.standardizedFileURL.path })
    var addedItems: [OlloFileTrayItem] = []

    for rawURL in urls {
      guard rawURL.isFileURL else { continue }
      let normalized = rawURL.standardizedFileURL
      guard fileManager.fileExists(atPath: normalized.path) else { continue }
      guard existingPaths.insert(normalized.path).inserted else { continue }
      addedItems.append(OlloFileTrayItem(url: normalized))
    }

    guard !addedItems.isEmpty else { return 0 }
    items.append(contentsOf: addedItems)
    let addedPaths = Set(addedItems.map(\.url.path))
    history.removeAll { addedPaths.contains($0.url.path) }
    persistState()

    for item in addedItems {
      loadThumbnailIfNeeded(for: item.url)
    }
    return addedItems.count
  }

  func removeItem(id: UUID) {
    guard let index = items.firstIndex(where: { $0.id == id }) else { return }
    let removed = items.remove(at: index)
    selectedIDs.remove(id)
    if renamingItemID == id {
      renamingItemID = nil
    }
    recordHistory([removed])
    persistState()
    pruneUnusedThumbnails()
  }

  func removeSelectedOrAll() {
    guard !items.isEmpty else { return }
    if selectedIDs.isEmpty {
      let removed = items
      items.removeAll()
      renamingItemID = nil
      recordHistory(removed)
    } else {
      let removed = items.filter { selectedIDs.contains($0.id) }
      items.removeAll { selectedIDs.contains($0.id) }
      if let renamingID = renamingItemID, selectedIDs.contains(renamingID) {
        renamingItemID = nil
      }
      selectedIDs.removeAll()
      recordHistory(removed)
    }
    persistState()
    pruneUnusedThumbnails()
  }

  func toggleSelection(id: UUID) {
    guard items.contains(where: { $0.id == id }) else { return }
    if selectedIDs.contains(id) {
      selectedIDs.remove(id)
    } else {
      selectedIDs.insert(id)
    }
  }

  func toggleSelectAll() {
    guard !items.isEmpty else {
      selectedIDs.removeAll()
      return
    }
    if allSelected {
      selectedIDs.removeAll()
    } else {
      selectedIDs = Set(items.map(\.id))
    }
  }

  func restoreFromHistory(_ item: OlloFileTrayItem) {
    guard fileManager.fileExists(atPath: item.url.path) else {
      history.removeAll { $0.id == item.id }
      persistState()
      showNotice("原文件已不存在")
      return
    }
    history.removeAll { $0.url.path == item.url.path }
    _ = addFiles([item.url])
    if history.isEmpty {
      showsHistory = false
    }
  }

  func clearHistory() {
    history.removeAll()
    showsHistory = false
    persistState()
    pruneUnusedThumbnails()
  }

  /// Target URLs for post-staging quick actions in the floating panel:
  /// uses explicitly selected items when present, otherwise operates on all staged items.
  var activeActionURLs: [URL] {
    guard !items.isEmpty else { return [] }
    if !selectedIDs.isEmpty {
      let selected = items.filter { selectedIDs.contains($0.id) }.map(\.url)
      if !selected.isEmpty { return selected }
    }
    return items.map(\.url)
  }

  func copyURLsToPasteboard(_ urls: [URL]) {
    let valid = urls.filter { $0.isFileURL && fileManager.fileExists(atPath: $0.path) }
    guard !valid.isEmpty else {
      showNotice("暂无可拷贝文件")
      return
    }
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.writeObjects(valid as [NSURL])
    showNotice(valid.count > 1 ? "已拷贝 \(valid.count) 个文件" : "已拷贝文件")
  }

  func revealURLsInFinder(_ urls: [URL]) {
    let valid = urls.filter { $0.isFileURL && fileManager.fileExists(atPath: $0.path) }
    guard !valid.isEmpty else {
      showNotice("暂无可定位文件")
      return
    }
    NSWorkspace.shared.activateFileViewerSelecting(valid)
  }

  func targetURLs(for item: OlloFileTrayItem) -> [URL] {
    if selectedIDs.contains(item.id) && selectedIDs.count > 1 {
      let selected = items.filter { selectedIDs.contains($0.id) }.map(\.url)
      if !selected.isEmpty { return selected }
    }
    return [item.url]
  }

  func copyToPasteboard(for item: OlloFileTrayItem) {
    copyURLsToPasteboard(targetURLs(for: item))
  }

  func openFile(_ item: OlloFileTrayItem) {
    NSWorkspace.shared.open(item.url)
  }

  func revealInFinder(_ item: OlloFileTrayItem) {
    NSWorkspace.shared.activateFileViewerSelecting(targetURLs(for: item))
  }

  func beginRename(id: UUID) {
    guard items.contains(where: { $0.id == id }) else { return }
    showsHistory = false
    convertingURLs = []
    renamingItemID = id
  }

  func cancelRename() {
    renamingItemID = nil
  }

  @discardableResult
  func renameItem(id: UUID, to rawNewName: String) -> Bool {
    guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
    let trimmed = rawNewName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.contains(":") else {
      showNotice("文件名无效")
      return false
    }

    let oldURL = items[index].url
    let newURL = oldURL.deletingLastPathComponent().appendingPathComponent(trimmed).standardizedFileURL
    if oldURL.path == newURL.path {
      renamingItemID = nil
      return true
    }
    guard !fileManager.fileExists(atPath: newURL.path) else {
      showNotice("同名文件已存在")
      return false
    }

    do {
      try fileManager.moveItem(at: oldURL, to: newURL)
      items[index].url = newURL
      if let thumb = thumbnails.removeValue(forKey: oldURL) {
        thumbnails[newURL] = thumb
      } else {
        loadThumbnailIfNeeded(for: newURL)
      }
      renamingItemID = nil
      persistState()
      showNotice("已重命名")
      return true
    } catch {
      showNotice("重命名失败")
      return false
    }
  }

  func sendViaAirDrop(urls: [URL]) {
    let validURLs = urls.filter { $0.isFileURL && fileManager.fileExists(atPath: $0.path) }
    guard !validURLs.isEmpty else { return }
    guard let service = NSSharingService(named: .sendViaAirDrop) else {
      showNotice("当前设备不支持隔空投送")
      return
    }
    if service.canPerform(withItems: validURLs) {
      onWillPresentSystemSheet?()
      NSApp.activate(ignoringOtherApps: true)
      service.perform(withItems: validURLs)
    } else {
      showNotice("所选项目暂不支持隔空投送")
    }
  }

  func beginConversion(for urls: [URL]) {
    let valid = urls.compactMap { url -> URL? in
      guard url.isFileURL else { return nil }
      let normalized = url.standardizedFileURL
      return fileManager.fileExists(atPath: normalized.path) ? normalized : nil
    }
    guard !valid.isEmpty else { return }
    renamingItemID = nil
    showsHistory = false
    convertingURLs = valid
  }

  func cancelConversion() {
    convertingURLs = []
  }

  func performConversion(to format: OlloFileConversionFormat) {
    let sources = convertingURLs
    guard !sources.isEmpty, !isConverting else { return }
    isConverting = true

    Task { @MainActor in
      defer {
        self.isConverting = false
        self.convertingURLs = []
      }
      do {
        let outputs = try await OlloFileConverter.convert(urls: sources, to: format)
        _ = self.addFiles(outputs)
        self.showNotice("已转换为 \(format.title) 并加入托盘")
      } catch {
        self.showNotice("转换失败")
      }
    }
  }

  func noteNotchCollapsed() {
    renamingItemID = nil
    showsHistory = false
    isPresentingModalUI = false
    if !isConverting {
      convertingURLs = []
    }
  }

  func previewImage(for url: URL) -> NSImage {
    if let cached = thumbnails[url] {
      return cached
    }
    loadThumbnailIfNeeded(for: url)
    if let cachedIcon = fallbackIcons[url] {
      return cachedIcon
    }
    let icon = NSWorkspace.shared.icon(forFile: url.path)
    fallbackIcons[url] = icon
    return icon
  }

  func showNotice(_ message: String) {
    noticeTask?.cancel()
    lastStatusNotice = message
    noticeTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(2.0))
      guard !Task.isCancelled, let self else { return }
      if self.lastStatusNotice == message {
        self.lastStatusNotice = nil
      }
    }
  }

  func loadThumbnailIfNeeded(for url: URL) {
    guard thumbnails[url] == nil, !inFlightThumbnailURLs.contains(url) else { return }
    guard NSClassFromString("XCTestCase") == nil else { return }
    inFlightThumbnailURLs.insert(url)

    let request = QLThumbnailGenerator.Request(
      fileAt: url,
      size: CGSize(width: 128, height: 96),
      scale: NSScreen.main?.backingScaleFactor ?? 2,
      representationTypes: .thumbnail
    )

    QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
      [weak self] representation, _ in
      let image = representation?.nsImage
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.inFlightThumbnailURLs.remove(url)
        if let image {
          self.thumbnails[url] = image
        }
      }
    }
  }

  private func recordHistory(_ removed: [OlloFileTrayItem]) {
    guard !removed.isEmpty else { return }
    let removedPaths = Set(removed.map(\.url.path))
    history.removeAll { removedPaths.contains($0.url.path) }
    history.insert(contentsOf: removed.reversed(), at: 0)
    if history.count > Self.maxHistoryCount {
      history.removeLast(history.count - Self.maxHistoryCount)
    }
  }

  private func pruneUnusedThumbnails() {
    let activeURLs = Set(items.map(\.url)).union(history.map(\.url))
    thumbnails = thumbnails.filter { activeURLs.contains($0.key) }
    fallbackIcons = fallbackIcons.filter { activeURLs.contains($0.key) }
  }

  private func loadPersistedState() {
    let savedPaths = userDefaults.stringArray(forKey: Keys.trayPaths) ?? []
    var seen = Set<String>()
    items = savedPaths.compactMap { path in
      let url = URL(fileURLWithPath: path).standardizedFileURL
      guard fileManager.fileExists(atPath: url.path), seen.insert(url.path).inserted else {
        return nil
      }
      return OlloFileTrayItem(url: url)
    }

    let savedHistory = userDefaults.stringArray(forKey: Keys.historyPaths) ?? []
    var seenHistory = Set(items.map(\.url.path))
    history = savedHistory.compactMap { path in
      let url = URL(fileURLWithPath: path).standardizedFileURL
      guard fileManager.fileExists(atPath: url.path), seenHistory.insert(url.path).inserted else {
        return nil
      }
      return OlloFileTrayItem(url: url)
    }

    for item in items {
      loadThumbnailIfNeeded(for: item.url)
    }
  }

  private func persistState() {
    userDefaults.set(items.map(\.url.path), forKey: Keys.trayPaths)
    userDefaults.set(history.map(\.url.path), forKey: Keys.historyPaths)
  }
}

/// Extracts file URLs cleanly from SwiftUI `NSItemProvider` drop payloads.
enum OlloDroppedFileLoader {
  static func loadFileURLs(from providers: [NSItemProvider]) async -> [URL] {
    var urls: [URL] = []
    for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
      if let url = await loadURL(from: provider) {
        urls.append(url)
      }
    }
    return urls
  }

  private static func loadURL(from provider: NSItemProvider) async -> URL? {
    await withCheckedContinuation { continuation in
      provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
        let resolved: URL?
        if let data = item as? Data {
          resolved = URL(dataRepresentation: data, relativeTo: nil)
        } else if let url = item as? URL {
          resolved = url
        } else if let string = item as? String {
          resolved = URL(string: string)
        } else {
          resolved = nil
        }
        continuation.resume(returning: resolved)
      }
    }
  }
}
