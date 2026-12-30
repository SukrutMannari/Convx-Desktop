import SwiftUI

// MARK: - Home Screen (Apple Music macOS 26 × Convx Hero & Mood Chips)

public struct HomeView: View {
    @EnvironmentObject private var appState: AppState

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                // Header Row
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Home")
                            .font(appState.appFont(size: 32, weight: .bold))
                    }
                    Spacer()
                    Button {
                        Task { await appState.loadHome(chip: appState.selectedHomeChip, force: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                    .convxGlass(in: Circle(), style: appState.library.preferences.glassStyle, interactive: true)
                    .help("Refresh Home Feed")
                }
                .padding(.horizontal, 28)
                .padding(.top, 16)

                // Convx Mood Filter Chips Row (All, Energize, Relax, Workout, Focus...)
                if let chips = appState.homeFeed?.chips, !chips.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            MoodFilterPill(
                                title: "All",
                                isSelected: appState.selectedHomeChip == nil
                            ) {
                                Task { await appState.loadHome(chip: nil, force: true) }
                            }
                            ForEach(chips) { chip in
                                MoodFilterPill(
                                    title: chip.title,
                                    isSelected: appState.selectedHomeChip?.id == chip.id || chip.isSelected
                                ) {
                                    let next = appState.selectedHomeChip?.id == chip.id ? nil : chip
                                    Task { await appState.loadHome(chip: next, force: true) }
                                }
                            }
                        }
                        .padding(.horizontal, 28)
                    }
                }

                // Listen Again Shelf (from user's real listening history, matching Convx banner!)
                let recentHistory = Array(appState.library.historyTracks.reduce(into: [Track]()) { acc, pair in
                    if !acc.contains(where: { $0.id == pair.track.id }) { acc.append(pair.track) }
                }.prefix(16))
                if !recentHistory.isEmpty && appState.selectedHomeChip == nil {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeaderView(
                            title: "Listen Again",
                            strapline: appState.library.account?.name ?? "CONVX",
                            showChevron: true
                        ) {
                            appState.selectSidebar(.history)
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 16) {
                                ForEach(recentHistory) { track in
                                    MusicCardView(item: .song(track), size: 158)
                                }
                            }
                            .padding(.horizontal, 28)
                        }
                    }
                }

                if appState.isLoadingHome && appState.homeFeed == nil {
                    HomeSkeletonPlaceholder()
                } else if let err = appState.homeError, appState.homeFeed == nil {
                    VStack(spacing: 12) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.system(size: 36))
                            .foregroundStyle(.secondary)
                        Text("Could not load YouTube Music feed")
                            .font(.headline)
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Try Again") {
                            Task { await appState.loadHome(force: true) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(appState.effectiveAccentColor)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 64)
                } else if let feed = appState.homeFeed {
                    ForEach(Array(feed.sections.enumerated()), id: \.element.id) { idx, section in
                        if idx == 0 && !section.isQuickPicks {
                            // First Shelf uses Convx Hero Top Picks Presentation!
                            VStack(alignment: .leading, spacing: 14) {
                                SectionHeaderView(
                                    title: section.title.isEmpty ? "Top Picks for You" : section.title,
                                    strapline: section.strapline ?? "MADE FOR YOU"
                                )
                                ScrollView(.horizontal, showsIndicators: false) {
                                    LazyHStack(spacing: 18) {
                                        ForEach(section.items) { item in
                                            ConvxHeroCardView(item: item)
                                        }
                                    }
                                    .padding(.horizontal, 28)
                                    .padding(.vertical, 4)
                                }
                            }
                        } else if section.isQuickPicks {
                            QuickPicksSectionView(section: section)
                        } else {
                            HorizontalShelfView(section: section)
                        }
                    }

                    if feed.continuation != nil {
                        HStack {
                            Spacer()
                            Button {
                                Task { await appState.loadMoreHome() }
                            } label: {
                                if appState.isLoadingHome {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text("Load More Recommendations")
                                        .font(appState.appFont(size: 13, weight: .semibold))
                                        .padding(.horizontal, 18)
                                        .padding(.vertical, 8)
                                }
                            }
                            .buttonStyle(.plain)
                            .convxGlass(in: Capsule(), style: appState.library.preferences.glassStyle, interactive: true)
                            Spacer()
                        }
                        .padding(.top, 8)
                    }
                }
            }
            .padding(.bottom, 120)
        }
        .task {
            await appState.loadHome()
        }
    }
}

private struct MoodFilterPill: View {
    @EnvironmentObject private var appState: AppState
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(appState.appFont(size: 13, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? .white : .primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background {
                    if isSelected {
                        Capsule().fill(appState.effectiveAccentColor)
                    } else {
                        Capsule().fill(.ultraThinMaterial)
                    }
                }
                .overlay(
                    Capsule()
                        .strokeBorder(
                            isSelected ? Color.white.opacity(0.22) : Color.primary.opacity(0.12),
                            lineWidth: 0.75
                        )
                )
        }
        .buttonStyle(.plain)
    }
}

public struct HorizontalShelfView: View {
    let section: HomeSection

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeaderView(title: section.title, strapline: section.strapline)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(section.items) { item in
                        MusicCardView(item: item, size: 168)
                    }
                }
                .padding(.horizontal, 28)
            }
        }
    }
}

public struct QuickPicksSectionView: View {
    @EnvironmentObject private var appState: AppState
    let section: HomeSection

    private var songs: [Track] {
        section.items.compactMap { if case .song(let t) = $0 { return t }; return nil }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionHeaderView(title: section.title, strapline: section.strapline)
                if !songs.isEmpty {
                    Button {
                        appState.player.playQueue(songs)
                    } label: {
                        Text("Play All")
                            .font(appState.appFont(size: 12.5, weight: .semibold))
                            .foregroundStyle(appState.effectiveAccentColor)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.plain)
                    .convxGlass(in: Capsule(), style: appState.library.preferences.glassStyle, interactive: true)
                    .padding(.trailing, 28)
                }
            }

            let columns = stride(from: 0, to: songs.count, by: 4).map { idx in
                Array(songs[idx..<min(idx + 4, songs.count)])
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(Array(columns.enumerated()), id: \.offset) { _, colTracks in
                        VStack(spacing: 4) {
                            ForEach(colTracks) { track in
                                QuickPickCompactRow(track: track) {
                                    appState.player.play(track: track, in: songs)
                                }
                            }
                        }
                        .frame(width: 340)
                    }
                }
                .padding(.horizontal, 28)
            }
        }
    }
}

private struct QuickPickCompactRow: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var player = AudioPlayerManager.shared
    let track: Track
    let onPlay: () -> Void
    @State private var isHovered = false

    private var isCurrent: Bool { player.currentTrack?.id == track.id }

    var body: some View {
        HStack(spacing: 11) {
            ZStack {
                CachedArtworkView(url: track.thumbnailSmallURL, cornerRadius: 7)
                    .frame(width: 48, height: 48)
                if isHovered || isCurrent {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(.black.opacity(0.42))
                        .frame(width: 48, height: 48)
                    if isCurrent && player.isPlaying && !isHovered {
                        AnimatedNowPlayingBars(color: .white)
                    } else {
                        Image(systemName: isCurrent && player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(track.title)
                        .font(appState.appFont(size: 13.5, weight: .semibold))
                        .foregroundStyle(isCurrent ? appState.effectiveAccentColor : .primary)
                        .lineLimit(1)
                    if track.isExplicit { ExplicitBadge() }
                }
                Text(track.artistDisplay)
                    .font(appState.appFont(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if isHovered {
                Button {
                    appState.library.toggleLike(track)
                } label: {
                    let liked = appState.library.isLiked(track.id)
                    Image(systemName: liked ? "heart.fill" : "heart")
                        .font(.system(size: 13))
                        .foregroundStyle(liked ? appState.effectiveAccentColor : .secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isHovered ? Color.primary.opacity(0.07) : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture {
            if isCurrent { player.togglePlayPause() } else { onPlay() }
        }
        .contextMenu { TrackContextMenu(track: track) }
    }
}

// MARK: - Explore / New Screen (Apple Music "New" Tab)

public struct ExploreNewView: View {
    @EnvironmentObject private var appState: AppState

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                HStack {
                    Text("New")
                        .font(appState.appFont(size: 32, weight: .bold))
                    Spacer()
                    Button {
                        Task { await appState.loadExplore(force: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                    .convxGlass(in: Circle(), style: appState.library.preferences.glassStyle, interactive: true)
                }
                .padding(.horizontal, 28)
                .padding(.top, 16)

                if appState.isLoadingExplore && appState.exploreFeed == nil {
                    HomeSkeletonPlaceholder()
                } else if let feed = appState.exploreFeed {
                    ForEach(feed.sections) { section in
                        if section.isQuickPicks {
                            QuickPicksSectionView(section: section)
                        } else {
                            HorizontalShelfView(section: section)
                        }
                    }

                    if !feed.moodsAndGenres.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            SectionHeaderView(title: "Moods & Genres", strapline: "BROWSE BY VIBE")
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 165, maximum: 220), spacing: 12)], spacing: 12) {
                                ForEach(feed.moodsAndGenres) { mood in
                                    MoodTileButton(mood: mood) {
                                        appState.openMood(mood)
                                    }
                                }
                            }
                            .padding(.horizontal, 28)
                        }
                    }
                }
            }
            .padding(.bottom, 120)
        }
        .task { await appState.loadExplore() }
    }
}

private struct MoodTileButton: View {
    @EnvironmentObject private var appState: AppState
    let mood: MoodCategory
    let action: () -> Void
    @State private var isHovered = false

    private var stripeColor: Color {
        let r = Double((mood.stripeColorHex >> 16) & 0xFF) / 255.0
        let g = Double((mood.stripeColorHex >> 8) & 0xFF) / 255.0
        let b = Double(mood.stripeColorHex & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Capsule()
                    .fill(stripeColor)
                    .frame(width: 4, height: 24)
                Text(mood.title)
                    .font(appState.appFont(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(stripeColor.opacity(isHovered ? 0.22 : 0.11))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(stripeColor.opacity(0.28), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Charts Screen

public struct ChartsView: View {
    @EnvironmentObject private var appState: AppState

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                HStack {
                    Text("Charts")
                        .font(appState.appFont(size: 32, weight: .bold))
                    Spacer()
                    Button {
                        Task { await appState.loadCharts(force: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                    .convxGlass(in: Circle(), style: appState.library.preferences.glassStyle, interactive: true)
                }
                .padding(.horizontal, 28)
                .padding(.top, 16)

                if appState.isLoadingCharts && appState.chartsSections.isEmpty {
                    HomeSkeletonPlaceholder()
                } else {
                    ForEach(appState.chartsSections) { section in
                        if section.isQuickPicks {
                            QuickPicksSectionView(section: section)
                        } else {
                            HorizontalShelfView(section: section)
                        }
                    }
                }
            }
            .padding(.bottom, 120)
        }
        .task { await appState.loadCharts() }
    }
}

// MARK: - Radio Screen (Ad-Free Infinite Stations)

public struct RadioView: View {
    @EnvironmentObject private var appState: AppState

    private let curatedStations: [(title: String, subtitle: String, query: String, colors: [Color], icon: String)] = [
        ("Convx Chill", "Lo-Fi, Ambient & Smooth Beats", "chill lofi beats ambient music", [.indigo, .purple], "moon.stars.fill"),
        ("Apple-Style Hits", "Today's Biggest Pop & Chart Toppers", "top pop hits 2026", [Color(red: 0.98, green: 0.18, blue: 0.28), .orange], "flame.fill"),
        ("Late Night Drive", "Synthwave, R&B & Midnight Vibes", "late night drive synthwave r&b", [.blue, .teal], "car.fill"),
        ("Deep Focus", "Instrumental, Piano & Study Flow", "deep focus instrumental study piano", [.mint, .cyan], "brain.head.profile"),
        ("Workout Energy", "High-BPM Electronic & Hip-Hop", "workout gym hype electronic hip hop", [.red, .pink], "bolt.fill"),
        ("Indie & Alt", "Fresh Independent & Dream Pop", "indie alternative dream pop", [.orange, .yellow], "guitars.fill")
    ]

    @State private var loadingStation: String?

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Radio")
                        .font(appState.appFont(size: 32, weight: .bold))
                    Text("Ad-free endless mixes powered by YouTube Music")
                        .font(appState.appFont(size: 13.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 28)
                .padding(.top, 16)

                // Featured Stations Grid
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 340), spacing: 18)], spacing: 18) {
                    ForEach(curatedStations, id: \.title) { station in
                        Button {
                            startStation(title: station.title, query: station.query)
                        } label: {
                            ZStack(alignment: .bottomLeading) {
                                LinearGradient(colors: station.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Image(systemName: station.icon)
                                            .font(.system(size: 26, weight: .semibold))
                                            .foregroundStyle(.white.opacity(0.92))
                                        Spacer()
                                        if loadingStation == station.title {
                                            ProgressView().controlSize(.small).tint(.white)
                                        } else {
                                            Image(systemName: "play.circle.fill")
                                                .font(.system(size: 30))
                                                .foregroundStyle(.white.opacity(0.9))
                                        }
                                    }
                                    Spacer()
                                    Text("LIVE MIX")
                                        .font(.system(size: 10, weight: .bold))
                                        .tracking(1.1)
                                        .foregroundStyle(.white.opacity(0.78))
                                    Text(station.title)
                                        .font(appState.appFont(size: 20, weight: .bold))
                                        .foregroundStyle(.white)
                                    Text(station.subtitle)
                                        .font(appState.appFont(size: 12.5))
                                        .foregroundStyle(.white.opacity(0.84))
                                        .lineLimit(1)
                                }
                                .padding(18)
                            }
                            .frame(height: 164)
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .shadow(color: station.colors.first?.opacity(0.28) ?? .clear, radius: 14, y: 6)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 28)

                // Personal Station from Favorites
                if !appState.library.likedTracks.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeaderView(title: "Start Radio from Your Favorites")
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 14) {
                                ForEach(appState.library.likedTracks.prefix(12)) { track in
                                    Button {
                                        appState.player.play(track: track, startRadioIfSingle: true)
                                        appState.showToast("Started \(track.title) Radio")
                                    } label: {
                                        VStack(alignment: .leading, spacing: 6) {
                                            CachedArtworkView(url: track.highResArtworkURL, cornerRadius: 12)
                                                .frame(width: 148, height: 148)
                                            Text("\(track.title) Radio")
                                                .font(appState.appFont(size: 13, weight: .semibold))
                                                .lineLimit(1)
                                            Text(track.artistDisplay)
                                                .font(appState.appFont(size: 11.5))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        .frame(width: 148)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 28)
                        }
                    }
                }
            }
            .padding(.bottom, 120)
        }
    }

    private func startStation(title: String, query: String) {
        loadingStation = title
        Task {
            defer { Task { @MainActor in loadingStation = nil } }
            if let results = try? await InnerTubeClient.shared.search(query: query, scope: .songs) {
                let songs = results.sections.flatMap(\.items).compactMap { item -> Track? in
                    if case .song(let t) = item { return t }
                    return nil
                }
                if let first = songs.first {
                    appState.player.playQueue(songs, startingAt: 0, shuffled: true)
                    appState.player.appendRadioTracks(seedTrack: first)
                    appState.showToast("Playing \(title) Radio")
                }
            }
        }
    }
}

// MARK: - Search Screen

public struct SearchView: View {
    @EnvironmentObject private var appState: AppState

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                // Header & Scope Filter Pills
                VStack(alignment: .leading, spacing: 12) {
                    Text(appState.searchQuery.isEmpty ? "Search" : "Results for \"\(appState.searchQuery)\"")
                        .font(appState.appFont(size: 30, weight: .bold))

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(SearchScopeFilter.allCases) { scope in
                                MoodFilterPill(
                                    title: scope.rawValue,
                                    isSelected: appState.searchScope == scope
                                ) {
                                    appState.searchScope = scope
                                    if !appState.searchQuery.isEmpty {
                                        Task { await appState.executeSearch(query: appState.searchQuery, scope: scope) }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 16)

                // Live Suggestions Dropdown if typing
                if !appState.searchSuggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(appState.searchSuggestions.prefix(6), id: \.self) { sug in
                            Button {
                                appState.submitSearch(sug)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "magnifyingglass")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                    Text(sug)
                                        .font(appState.appFont(size: 13.5))
                                    Spacer()
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(6)
                    .convxGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous), style: appState.library.preferences.glassStyle)
                    .padding(.horizontal, 28)
                }

                if appState.isSearching {
                    ProgressView("Searching YouTube Music...")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 50)
                } else if let bundle = appState.searchResults {
                    // Top Result Hero (Apple Music Search Split Card)
                    if let top = bundle.topResult {
                        VStack(alignment: .leading, spacing: 12) {
                            SectionHeaderView(title: "Top Result")
                            HStack(alignment: .top, spacing: 18) {
                                HStack(spacing: 16) {
                                    CachedArtworkView(url: top.artworkURL, cornerRadius: 12, isCircular: top.isCircular)
                                        .frame(width: 96, height: 96)
                                        .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(top.title)
                                            .font(appState.appFont(size: 20, weight: .bold))
                                            .lineLimit(2)
                                        Text(top.subtitle)
                                            .font(appState.appFont(size: 13.5))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        Button {
                                            appState.open(top)
                                        } label: {
                                            Label("Play", systemImage: "play.fill")
                                                .font(appState.appFont(size: 12.5, weight: .semibold))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 14)
                                                .padding(.vertical, 6)
                                                .background(appState.effectiveAccentColor, in: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                        .padding(.top, 4)
                                    }
                                    Spacer()
                                }
                                .padding(16)
                                .frame(maxWidth: 420)
                                .convxGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous), style: appState.library.preferences.glassStyle, interactive: true)
                                .onTapGesture { appState.open(top) }

                                if !bundle.topSubItems.isEmpty {
                                    VStack(spacing: 4) {
                                        ForEach(bundle.topSubItems.prefix(3)) { sub in
                                            if case .song(let track) = sub {
                                                TrackRowView(track: track, showArtwork: true, showAlbumColumn: false) {
                                                    appState.player.play(track: track)
                                                }
                                            }
                                        }
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                            }
                            .padding(.horizontal, 28)
                        }
                    }

                    ForEach(bundle.sections) { section in
                        let songs = section.items.compactMap { if case .song(let t) = $0 { return t }; return nil }
                        if !songs.isEmpty && songs.count == section.items.count {
                            VStack(alignment: .leading, spacing: 10) {
                                SectionHeaderView(title: section.title)
                                LazyVStack(spacing: 2) {
                                    ForEach(Array(songs.enumerated()), id: \.element.id) { idx, track in
                                        TrackRowView(
                                            track: track,
                                            showArtwork: true,
                                            showAlbumColumn: true,
                                            isStriped: idx % 2 == 1
                                        ) {
                                            appState.player.play(track: track, in: songs)
                                        }
                                    }
                                }
                                .padding(.horizontal, 20)
                            }
                        } else {
                            HorizontalShelfView(section: section)
                        }
                    }
                } else {
                    // Empty Search State -> Recent Searches + Quick Mood Suggestions
                    if !appState.library.recentSearches.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                SectionHeaderView(title: "Recent Searches")
                                Button("Clear") {
                                    appState.library.clearRecentSearches()
                                }
                                .buttonStyle(.plain)
                                .font(.caption)
                                .foregroundStyle(appState.effectiveAccentColor)
                                .padding(.trailing, 28)
                            }
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(appState.library.recentSearches, id: \.self) { recent in
                                    Button {
                                        appState.submitSearch(recent)
                                    } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: "clock.arrow.circlepath")
                                                .foregroundStyle(.secondary)
                                            Text(recent)
                                                .font(appState.appFont(size: 14))
                                            Spacer()
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 20)
                        }
                    } else {
                        ContentUnavailableView(
                            "Search YouTube Music",
                            systemImage: "magnifyingglass",
                            description: Text("Find any song, album, artist, or playlist — ad-free. Press ⌘F anytime.")
                        )
                        .padding(.top, 48)
                    }
                }
            }
            .padding(.bottom, 120)
        }
    }
}

private struct HomeSkeletonPlaceholder: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 16) {
                ForEach(0..<4, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.secondary.opacity(0.14))
                        .frame(width: 248, height: 290)
                }
            }
            .padding(.horizontal, 28)
            HStack(spacing: 16) {
                ForEach(0..<5, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.secondary.opacity(0.12))
                        .frame(width: 168, height: 168)
                }
            }
            .padding(.horizontal, 28)
        }
        .redacted(reason: .placeholder)
    }
}
