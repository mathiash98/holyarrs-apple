import SwiftUI

/// Audio and subtitle languages of a movie's file or a show's episodes, as Jellyfin lists them.
nonisolated struct TrackSummary: Equatable {
    nonisolated struct Track: Hashable, Identifiable {
        var name: String
        /// How many of the episodes have it, only when some do not.
        var partly: Int?
        var id: String { name }
    }
    var audio: [Track] = []
    var subtitles: [Track] = []
    /// The files read: 1 for a movie, the episodes of a show.
    var files = 0

    init(_ items: [JFItem]) {
        let known = items.filter { $0.MediaStreams?.isEmpty == false }
        files = known.count
        audio = Self.tracks(known, type: "Audio")
        subtitles = Self.tracks(known, type: "Subtitle")
    }

    private static func tracks(_ items: [JFItem], type: String) -> [Track] {
        var count: [String: Int] = [:]
        for it in items {
            for n in Set((it.MediaStreams ?? []).filter { $0.Type == type }.map { label($0) }) { count[n, default: 0] += 1 }
        }
        let mine = Locale.preferredLanguages.compactMap { name(Locale(identifier: $0).language.languageCode?.identifier) } 
            // The device's country too: a Norwegian household with the TV set to English.
            + [Locale.current.region.flatMap { name(Locale.Language(identifier: Locale.Language(identifier: "und-\($0.identifier)").maximalIdentifier).languageCode?.identifier) }, "English"].compactMap { $0 }
        func rank(_ n: String) -> Int { mine.firstIndex { n.hasPrefix($0) } ?? mine.count }
        return count.keys.sorted { (rank($0), $0) < (rank($1), $1) }.map { Track(name: $0, partly: count[$0] == items.count ? nil : count[$0]) }
    }

    static func label(_ s: JFItem.Track) -> String {
        var n = name(s.Language) ?? "Unknown language"
        if s.IsForced == true { n += " (forced)" }
        if s.IsHearingImpaired == true { n += " (SDH)" }
        return n
    }

    /// "eng", "en", "ger" → "English", "German" in the device's language.
    static func name(_ code: String?) -> String? {
        guard var c = code?.lowercased(), !c.isEmpty, c != "und" else { return nil }
        // Files often use the older three-letter codes, which the system does not know.
        let old = ["nob": "no", "nb": "no", "ger": "de", "fre": "fr", "dut": "nl", "chi": "zh", "cze": "cs", "gre": "el", "ice": "is", "rum": "ro", "slo": "sk",
                   "per": "fa", "may": "ms", "alb": "sq", "arm": "hy", "baq": "eu", "bur": "my", "geo": "ka", "mac": "mk", "wel": "cy", "tib": "bo", "mao": "mi"]
        c = old[c] ?? c
        return Locale.current.localizedString(forLanguageCode: c)?.capitalized(with: .current) ?? c.uppercased()
    }

    /// "English, Norwegian +12" for the header.
    var short: String? {
        guard files > 0 else { return nil }
        guard !subtitles.isEmpty else { return "No subtitles" }
        // Languages only: "English (SDH)" next to "English" would push another language out.
        var names: [String] = []
        for t in subtitles {
            let n = t.name.replacingOccurrences(of: " (forced)", with: "").replacingOccurrences(of: " (SDH)", with: "")
            if !names.contains(n) { names.append(n) }
        }
        let more = names.count - 2
        return "Subtitles: " + names.prefix(2).joined(separator: ", ") + (more > 0 ? " +\(more)" : "")
    }
}

/// Every audio and subtitle language on the title page.
struct TracksSection: View {
    let tracks: TrackSummary

    var body: some View {
        if tracks.files > 0 {
            VStack(alignment: .leading, spacing: 16) {
                SectionTitle(text: "Audio & subtitles")
                VStack(alignment: .leading, spacing: 18) {
                    row("Audio", "speaker.wave.2", tracks.audio)
                    row("Subtitles", "captions.bubble", tracks.subtitles)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .panel(corner: 18, padding: 20)
                #if os(tvOS)
                .focusable() // so the page can scroll to it
                #endif
                .padding(.horizontal, Metrics.gutter)
            }
        }
    }

    private func row(_ title: String, _ icon: String, _ items: [TrackSummary.Track]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon).font(.xHeadline)
            if items.isEmpty {
                Text("None").font(.xCallout).foregroundStyle(.secondary)
            } else {
                FlowLayout(spacing: 8, lineSpacing: 8) {
                    ForEach(items) { t in
                        Text(t.partly.map { "\(t.name) · \($0) of \(tracks.files) episodes" } ?? t.name)
                            .font(.xCaption)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(.white.opacity(0.12), in: Capsule())
                    }
                }
            }
        }
    }
}
