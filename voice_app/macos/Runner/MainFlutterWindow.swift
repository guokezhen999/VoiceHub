import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    self.isRestorable = false
    self.minSize = NSSize(width: 400, height: 520)

    let targetFrame = Self.defaultWindowFrame(for: self.screen ?? NSScreen.main)
    self.setFrame(targetFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }

  /// Computes a centered landscape window frame matching the display's aspect ratio.
  static func defaultWindowFrame(for screen: NSScreen?) -> NSRect {
    guard let screen = screen else {
      return NSRect(x: 100, y: 100, width: 1120, height: 700)
    }

    let screenFrame = screen.frame
    let visibleFrame = screen.visibleFrame
    let rawAspect = screenFrame.height > 0
      ? (screenFrame.width / screenFrame.height)
      : (16.0 / 10.0)
    // Always guarantee width > height even if the active monitor is rotated portrait.
    let aspectRatio = rawAspect > 1.0 ? rawAspect : (16.0 / 10.0)

    var height = floor(visibleFrame.height * 0.78)
    var width = floor(height * aspectRatio)

    let maxWidth = floor(visibleFrame.width * 0.88)
    if width > maxWidth {
      width = maxWidth
      height = floor(width / aspectRatio)
    }

    let originX = visibleFrame.origin.x + floor((visibleFrame.width - width) / 2.0)
    let originY = visibleFrame.origin.y + floor((visibleFrame.height - height) / 2.0)
    return NSRect(x: originX, y: originY, width: width, height: height)
  }
}
