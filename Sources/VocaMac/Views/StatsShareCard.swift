// StatsShareCard.swift
// VocaMac
//
// Branded stats card rendered to an image, copied to the clipboard,
// posted to a social composer, or handed to the system share picker.
// Forced dark appearance so clipboard shares match the in-app Stats look.

import AppKit
import SwiftUI

/// Snapshot of stats used when rendering a shareable card.
struct StatsShareSnapshot: Equatable {
    var totalWords: Int
    var totalTranscriptions: Int
    var totalAudioDurationSeconds: Double
    var averageWPM: Double
    var currentStreak: Int
    var bestStreak: Int

    static func from(_ stats: UserStats) -> StatsShareSnapshot {
        StatsShareSnapshot(
            totalWords: stats.totalWords,
            totalTranscriptions: stats.totalTranscriptions,
            totalAudioDurationSeconds: stats.totalAudioDurationSeconds,
            averageWPM: stats.averageWPM,
            currentStreak: stats.currentStreak,
            bestStreak: stats.bestStreak
        )
    }
}

struct StatsShareCard: View {
    let snapshot: StatsShareSnapshot

    private let cardBackground = Color(red: 0.11, green: 0.12, blue: 0.14)
    private let chipBackground = Color.white.opacity(0.06)
    private let brandColor = Color(nsColor: BrandAssets.brandColor)

    private static let durationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute]
        formatter.unitsStyle = .abbreviated
        formatter.zeroFormattingBehavior = .dropAll
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        formatter.calendar = calendar
        return formatter
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 12) {
                BrandLogoView(size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text("VocaMac")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                    Text("My usage")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.55))
                }
                Spacer()
            }

            HStack(spacing: 10) {
                shareMetric(
                    title: "Words",
                    value: StatsShareComposer.formatCount(snapshot.totalWords),
                    accent: brandColor
                )
                shareMetric(
                    title: "Sessions",
                    value: StatsShareComposer.formatCount(snapshot.totalTranscriptions),
                    accent: brandColor
                )
                shareMetric(
                    title: "Time",
                    value: Self.durationFormatter.string(from: snapshot.totalAudioDurationSeconds) ?? "0m",
                    accent: .orange
                )
            }

            HStack(spacing: 10) {
                shareMetric(title: "Speed", value: String(format: "%.0f WPM", snapshot.averageWPM), accent: brandColor)
                shareMetric(title: "Streak", value: "\(snapshot.currentStreak)d", accent: .orange)
                shareMetric(title: "Best", value: "\(snapshot.bestStreak)d", accent: Color(red: 1.0, green: 0.45, blue: 0.2))
            }

            HStack {
                Capsule()
                    .fill(brandColor.opacity(0.85))
                    .frame(width: 28, height: 4)
                Spacer()
                Text("vocamac.com")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.4))
            }
        }
        .padding(28)
        .frame(width: 560)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(cardBackground)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(
                    brandColor.opacity(0.4),
                    lineWidth: 1.2
                )
        }
        .environment(\.colorScheme, .dark)
    }

    private func shareMetric(title: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white.opacity(0.45))
            Text(value)
                .font(.title3.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(.white)
            Capsule()
                .fill(accent)
                .frame(width: 18, height: 3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(chipBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// What `StatsShareExporter.share` managed to do, so the UI can tell the user
/// whether the card is actually on the clipboard.
enum StatsShareOutcome: Equatable {
    /// Composer opened and the card image is on the clipboard.
    case shared
    /// Composer opened, but the card image could not be copied.
    case sharedWithoutCard
    /// Nothing opened.
    case failed
}

enum StatsShareExporter {
    /// Renders the branded card and copies a PNG to the general pasteboard.
    @MainActor
    static func copyImage(toClipboard snapshot: StatsShareSnapshot) -> Bool {
        guard let png = renderPNG(snapshot) else { return false }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setData(png, forType: .png)
    }

    /// Opens the system share picker (Messages, Mail, AirDrop, Notes, …) with
    /// the card and post text, anchored to `view`.
    @MainActor
    static func showSharePicker(for snapshot: StatsShareSnapshot, relativeTo view: NSView) {
        let picker = NSSharingServicePicker(items: sharingItems(for: snapshot))
        picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    /// The card as a PNG file, then the post text. A file rather than an
    /// `NSImage` so Mail and AirDrop send a named PNG instead of a TIFF. If the
    /// card cannot be written, the text still goes on its own.
    ///
    /// Each share gets its own directory. A service can still be reading an
    /// earlier share's file (a Mail draft, a pending AirDrop) when the next one
    /// starts, and a shared path would swap that card for the newer one.
    @MainActor
    static func sharingItems(
        for snapshot: StatsShareSnapshot, in parent: URL = FileManager.default.temporaryDirectory
    ) -> [Any] {
        var items: [Any] = []
        removeOldShareFolders(in: parent)
        if let png = renderPNG(snapshot) {
            let directory = parent
                .appendingPathComponent("\(shareFolderPrefix)\(UUID().uuidString)", isDirectory: true)
            let url = directory.appendingPathComponent("VocaMac Stats.png")
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try png.write(to: url, options: .atomic)
                items.append(url)
            } catch {
                VocaLogger.warning(.general, "Stats share: could not write the card image: \(error.localizedDescription)")
            }
        }
        items.append(StatsShareComposer.message(for: snapshot))
        return items
    }

    private static let shareFolderPrefix = "VocaMac Share "

    /// How long a card's file is kept for the service it was handed to.
    static let shareFolderLifetime: TimeInterval = 24 * 60 * 60

    /// Delete cards shared over a day ago. Nothing reports when a service has
    /// finished with its file, so the next share clears the old ones.
    static func removeOldShareFolders(
        in parent: URL = FileManager.default.temporaryDirectory, now: Date = Date()
    ) {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: parent, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey]
        )) ?? []
        for folder in folders {
            // Only folders named exactly as `sharingItems` names them.
            let name = folder.lastPathComponent
            guard name.hasPrefix(shareFolderPrefix),
                  UUID(uuidString: String(name.dropFirst(shareFolderPrefix.count))) != nil,
                  let values = try? folder.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey]),
                  values.isDirectory == true, let modified = values.contentModificationDate,
                  now.timeIntervalSince(modified) > shareFolderLifetime else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    @MainActor
    private static func renderPNG(_ snapshot: StatsShareSnapshot) -> Data? {
        let renderer = ImageRenderer(content: StatsShareCard(snapshot: snapshot))
        renderer.scale = 2
        guard let nsImage = renderer.nsImage,
              let tiff = nsImage.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else {
            return nil
        }
        return rep.representation(using: .png, properties: [:])
    }

    /// Opens the destination's composer with prefilled text, then copies the
    /// card image so the user can paste it in.
    ///
    /// Web share intents cannot carry an attachment, so the clipboard copy is
    /// how the image gets there. A failed copy is reported separately rather
    /// than folded into success: telling the user to paste when the clipboard
    /// still holds their previous content would put that content in a public
    /// post.
    @MainActor
    static func share(
        _ snapshot: StatsShareSnapshot,
        to destination: StatsShareDestination
    ) -> StatsShareOutcome {
        share(
            snapshot,
            to: destination,
            openURL: { NSWorkspace.shared.open($0) },
            copyCard: { copyImage(toClipboard: $0) }
        )
    }

    @MainActor
    static func share(
        _ snapshot: StatsShareSnapshot,
        to destination: StatsShareDestination,
        openURL: (URL) -> Bool,
        copyCard: (StatsShareSnapshot) -> Bool
    ) -> StatsShareOutcome {
        guard let url = StatsShareComposer.composerURL(for: snapshot, destination: destination) else {
            VocaLogger.error(.general, "Stats share: could not build a \(destination.displayName) composer URL")
            return .failed
        }

        // Do not overwrite the clipboard when the destination cannot open.
        // Copy immediately after a successful open request, before the user can
        // reach the composer and paste.
        guard openURL(url) else {
            VocaLogger.error(.general, "Stats share: could not open the \(destination.displayName) composer")
            return .failed
        }

        let copiedImage = copyCard(snapshot)
        if !copiedImage {
            VocaLogger.warning(.general, "Stats share: card image could not be copied")
        }

        return copiedImage ? .shared : .sharedWithoutCard
    }
}
