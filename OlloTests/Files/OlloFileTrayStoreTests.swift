import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import Ollo

@MainActor
final class OlloFileTrayStoreTests: XCTestCase {
  private var tempDir: URL!
  private var defaultsSuiteName: String!
  private var defaults: UserDefaults!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("OlloFileTrayTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defaultsSuiteName = "OlloFileTrayTests.\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: defaultsSuiteName)!
  }

  override func tearDownWithError() throws {
    if let defaultsSuiteName {
      defaults?.removePersistentDomain(forName: defaultsSuiteName)
    }
    if let tempDir {
      try? FileManager.default.removeItem(at: tempDir)
    }
  }

  private func makeTempFile(named name: String, content: Data = Data("hello".utf8)) throws -> URL {
    let url = tempDir.appendingPathComponent(name)
    try content.write(to: url)
    return url
  }

  private func makeTempPNG(named name: String) throws -> URL {
    let url = tempDir.appendingPathComponent(name)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let context = CGContext(
      data: nil,
      width: 16,
      height: 16,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: colorSpace,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.95, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
    let cgImage = context.makeImage()!
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, cgImage, nil)
    XCTAssertTrue(CGImageDestinationFinalize(dest))
    return url
  }

  func testAddDeduplicateSelectRemoveAndRestoreHistory() throws {
    let fileA = try makeTempFile(named: "alpha.txt")
    let fileB = try makeTempFile(named: "beta.txt")
    let missing = tempDir.appendingPathComponent("missing.txt")

    let store = OlloFileTrayStore(userDefaults: defaults)
    XCTAssertEqual(store.addFiles([fileA, fileA, fileB, missing]), 2)
    XCTAssertEqual(store.items.map(\.displayName), ["alpha.txt", "beta.txt"])

    // Selection + select-all toggle
    let firstID = store.items[0].id
    let secondID = store.items[1].id
    store.toggleSelection(id: firstID)
    XCTAssertEqual(store.selectedIDs, [firstID])
    XCTAssertFalse(store.allSelected)

    store.toggleSelectAll()
    XCTAssertTrue(store.allSelected)
    XCTAssertEqual(store.targetURLs(for: store.items[0]).count, 2)

    // Remove selected moves items to history
    store.toggleSelection(id: secondID)  // keep only firstID selected
    store.removeSelectedOrAll()
    XCTAssertEqual(store.items.map(\.displayName), ["beta.txt"])
    XCTAssertEqual(store.history.map(\.displayName), ["alpha.txt"])

    // Restore from history brings it back
    store.restoreFromHistory(store.history[0])
    XCTAssertEqual(store.items.map(\.displayName), ["beta.txt", "alpha.txt"])
    XCTAssertTrue(store.history.isEmpty)

    // Remove with empty selection clears all
    XCTAssertTrue(store.selectedIDs.isEmpty)
    store.removeSelectedOrAll()
    XCTAssertTrue(store.items.isEmpty)
    XCTAssertEqual(store.history.count, 2)

    // Persisted reload preserves remaining tray/history cleanly
    let reloaded = OlloFileTrayStore(userDefaults: defaults)
    XCTAssertTrue(reloaded.items.isEmpty)
    XCTAssertEqual(reloaded.history.count, 2)
  }

  func testRenameValidatesAndRenamesFileOnDisk() throws {
    let fileA = try makeTempFile(named: "report.txt")
    let fileB = try makeTempFile(named: "existing.txt")

    let store = OlloFileTrayStore(userDefaults: defaults)
    store.addFiles([fileA, fileB])
    let reportID = store.items[0].id

    // Invalid names rejected
    XCTAssertFalse(store.renameItem(id: reportID, to: "   "))
    XCTAssertFalse(store.renameItem(id: reportID, to: "bad/name.txt"))
    XCTAssertFalse(store.renameItem(id: reportID, to: "existing.txt"))

    // Valid rename updates disk and tray URL
    XCTAssertTrue(store.renameItem(id: reportID, to: "summary.txt"))
    XCTAssertEqual(store.items[0].displayName, "summary.txt")
    XCTAssertFalse(FileManager.default.fileExists(atPath: fileA.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: store.items[0].url.path))
  }

  func testNativeFileConversionSupportsJPEGPDFAndZip() async throws {
    let pngURL = try makeTempPNG(named: "sample.png")
    let txtURL = try makeTempFile(named: "notes.txt")

    let imageFormats = OlloFileConverter.availableFormats(for: [pngURL])
    XCTAssertTrue(imageFormats.contains(.jpeg))
    XCTAssertTrue(imageFormats.contains(.pdf))
    XCTAssertTrue(imageFormats.contains(.zip))

    XCTAssertEqual(OlloFileConverter.availableFormats(for: [txtURL]), [.zip])

    let jpgOutputs = try await OlloFileConverter.convert(urls: [pngURL], to: .jpeg)
    XCTAssertEqual(jpgOutputs.count, 1)
    XCTAssertEqual(jpgOutputs[0].pathExtension.lowercased(), "jpg")
    XCTAssertTrue(FileManager.default.fileExists(atPath: jpgOutputs[0].path))

    let pdfOutputs = try await OlloFileConverter.convert(urls: [pngURL], to: .pdf)
    XCTAssertEqual(pdfOutputs.count, 1)
    XCTAssertEqual(pdfOutputs[0].pathExtension.lowercased(), "pdf")
    XCTAssertTrue(FileManager.default.fileExists(atPath: pdfOutputs[0].path))

    let zipOutputs = try await OlloFileConverter.convert(urls: [pngURL, txtURL], to: .zip)
    XCTAssertEqual(zipOutputs.count, 1)
    XCTAssertEqual(zipOutputs[0].pathExtension.lowercased(), "zip")
    XCTAssertTrue(FileManager.default.fileExists(atPath: zipOutputs[0].path))
  }

  func testExternalFileDragLifecycleInNotchModel() {
    let geometry = OlloNotchGeometry(
      screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
      safeAreaTop: 32,
      leftAuxiliaryArea: CGRect(x: 0, y: 950, width: 663, height: 32),
      rightAuxiliaryArea: CGRect(x: 849, y: 950, width: 663, height: 32),
      menuBarHeight: 32
    )
    let model = OlloNotchModel(geometry: geometry)
    let triggerPoint = CGPoint(x: 756, y: 960)
    XCTAssertTrue(geometry.containsExternalDragTrigger(triggerPoint))

    model.beginExternalFileDrag(at: triggerPoint)
    XCTAssertTrue(model.isExternalFileDrag)
    XCTAssertEqual(model.state, .expanded)
    XCTAssertTrue(model.acceptsMouseEvents)

    // Dropping on tray collapses notch cleanly
    model.completeExternalFileDrop(.addedToTray)
    XCTAssertFalse(model.isExternalFileDrag)
    XCTAssertEqual(model.state, .collapsed)

    // Dropping on converter keeps notch open on the Files tab
    model.beginExternalFileDrag(at: triggerPoint)
    model.completeExternalFileDrop(.openedConverter)
    XCTAssertFalse(model.isExternalFileDrag)
    XCTAssertEqual(model.state, .expanded)
    XCTAssertEqual(model.selectedFeature, .files)
    XCTAssertTrue(model.acceptsMouseEvents)

    // Dragging far away during external drag collapses immediately
    model.beginExternalFileDrag(at: triggerPoint)
    model.updateExternalFileDrag(at: CGPoint(x: 100, y: 100))
    XCTAssertFalse(model.isExternalFileDrag)
    XCTAssertEqual(model.state, .collapsed)
  }

  func testActionStylePersistenceActiveURLsAndFloatingPanelHitTesting() throws {
    let fileA = try makeTempFile(named: "first.txt")
    let fileB = try makeTempFile(named: "second.txt")

    let store = OlloFileTrayStore(userDefaults: defaults)
    // Default style is floatingPanel
    XCTAssertEqual(store.actionStyle, .floatingPanel)
    store.actionStyle = .classicInline

    let reloaded = OlloFileTrayStore(userDefaults: defaults)
    XCTAssertEqual(reloaded.actionStyle, .classicInline)

    // activeActionURLs resolves all staged files when none selected, and only selected when picked
    reloaded.addFiles([fileA, fileB])
    XCTAssertEqual(reloaded.activeActionURLs.count, 2)
    reloaded.toggleSelection(id: reloaded.items[1].id)
    XCTAssertEqual(reloaded.activeActionURLs.map(\.lastPathComponent), ["second.txt"])

    // Hit-test corridor below bottom dock is ONLY active on expanded Files tab with floating panel enabled
    let geometry = OlloNotchGeometry(
      screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
      safeAreaTop: 32,
      leftAuxiliaryArea: CGRect(x: 0, y: 950, width: 663, height: 32),
      rightAuxiliaryArea: CGRect(x: 849, y: 950, width: 663, height: 32),
      menuBarHeight: 32
    )
    let panelFrame = geometry.filesFloatingPanelFrame
    let panelCenter = CGPoint(x: panelFrame.midX, y: panelFrame.midY)
    let bridgeMid = CGPoint(
      x: panelFrame.midX,
      y: panelFrame.maxY + OlloNotchGeometry.filesFloatingPanelSpacing * 0.5
    )

    let model = OlloNotchModel(geometry: geometry)
    model.setFilesFloatingPanelEnabled(true)
    let topPoint = CGPoint(x: 756, y: 960)
    model.updatePointer(topPoint)
    model.handlePrimaryClick(at: topPoint)
    XCTAssertEqual(model.state, .expanded)

    // On Home tab, floating panel area is click-through (not inside)
    XCTAssertEqual(model.selectedFeature, .home)
    XCTAssertFalse(model.containsActivePointer(panelCenter, in: .expanded))

    // Switching to Files tab activates bridge corridor & floating panel hit region
    model.selectFeature(.files)
    XCTAssertTrue(model.hasActiveFilesFloatingPanel)
    XCTAssertTrue(model.containsActivePointer(bridgeMid, in: .expanded))
    XCTAssertTrue(model.containsActivePointer(panelCenter, in: .expanded))

    // Switching back to classicInline mode immediately disables floating panel hit region
    model.setFilesFloatingPanelEnabled(false)
    XCTAssertFalse(model.hasActiveFilesFloatingPanel)
    XCTAssertFalse(model.containsActivePointer(panelCenter, in: .expanded))
  }
}
