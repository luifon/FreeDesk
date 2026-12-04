import Combine
import Foundation
import SwiftUI

/// What the screenshots widget did with the macOS screenshot settings, for
/// Settings › Widgets › Screenshots. Settings shows it also when no Dock
/// shows the widget's tile (for example after the last tile was removed and
/// the restore failed).
@MainActor
final class ScreenshotSettingsStatus: ObservableObject {
    static let shared = ScreenshotSettingsStatus()

    /// A short description of the current state, for example "macOS saves
    /// screenshots to ~/Pictures/Screenshots; floating preview off".
    @Published var summary = ""
    /// An unresolved failure; FreeDesk retries it (`retryInterval`).
    @Published var problem: String?
}

/// The state line under Settings › Widgets › Screenshots: what FreeDesk did
/// with the macOS screenshot settings, and an unresolved failure in red.
struct ScreenshotStatusRow: View {
    @ObservedObject var status = ScreenshotSettingsStatus.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !status.summary.isEmpty {
                Text(status.summary)
                    .font(SettingsStyle.mono(10.5))
                    .foregroundStyle(SettingsStyle.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let problem = status.problem {
                FieldMessage(text: problem)
            }
        }
    }
}
