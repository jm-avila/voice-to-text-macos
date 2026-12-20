import AppKit
import SwiftUI

/// Colors for views. Everything else is Apple's look, following the Mac's accent and mode.
enum Palette {
    /// Under glass that holds text: plain glass over a dark app turns mid-gray
    /// in light mode, and text drops to about 3.7:1 contrast.
    static var glassTint: Color { Color(nsColor: .windowBackgroundColor).opacity(0.72) }
    /// The microphone is live.
    static let recording = Color(nsColor: .systemRed)
}
