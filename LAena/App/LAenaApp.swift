import SwiftUI

@main
struct LAenaApp: App {
    // 공용
    @State private var router = LAenaRouter()
    @AppStorage(LAenaAppearance.storageKey) private var appearance: LAenaAppearance = .dark

    // PadDesk
    @StateObject private var padDeskBrowser = PadDeskHostBrowser()

    // Tiger
    @State private var tigerBrowser = TigerHostBrowser()
    @State private var tigerSavedStore = SavedStore()
    @State private var tigerSaver = SaveCoordinator()

    // Discord Alt
    @State private var discordAlt = DiscordAltClient()

    // Gallery
    @State private var galleryTaste: GalleryTaste
    @State private var galleryStore: GalleryStore
    @State private var galleryCaption = GalleryCaptionClient()

    init() {
        let taste = GalleryTaste()
        _galleryTaste = State(initialValue: taste)
        _galleryStore = State(initialValue: GalleryStore(taste: taste))
    }

    var body: some Scene {
        WindowGroup {
            LAenaRootView()
                .environment(router)
                .environmentObject(padDeskBrowser)
                .environment(tigerBrowser)
                .environment(tigerSavedStore)
                .environment(tigerSaver)
                .environment(discordAlt)
                .environment(galleryTaste)
                .environment(galleryStore)
                .environment(galleryCaption)
                .preferredColorScheme(appearance.colorScheme)
        }
    }
}
