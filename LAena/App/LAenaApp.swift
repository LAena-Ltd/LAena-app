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

    @State private var chats = AIChatStore(readKey: { KeychainStore.load(account: GalleryCaptionClient.geminiKeyAccount) })

    // Gallery
    @State private var galleryTaste: GalleryTaste
    @State private var galleryStore: GalleryStore
    @State private var galleryArchive: GalleryArchive
    @State private var galleryCaption: GalleryCaptionClient
    @State private var galleryQueue: GalleryQueue
    @State private var galleryLock = GalleryLock()
    @State private var galleryMine = GalleryMine()

    init() {
        let taste = GalleryTaste()
        let archive = GalleryArchive()
        let caption = GalleryCaptionClient()
        _galleryTaste = State(initialValue: taste)
        _galleryArchive = State(initialValue: archive)
        _galleryStore = State(initialValue: GalleryStore(taste: taste, archive: archive))
        _galleryCaption = State(initialValue: caption)
        _galleryQueue = State(initialValue: GalleryQueue(caption: caption, archive: archive))
        // PadDesk: USB 케이블로 Mac에 꽂으면 바로 유선 대기 연결을 받을 수 있게
        PadDeskWiredLink.shared.start()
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
                .environment(chats)
                .environment(galleryTaste)
                .environment(galleryStore)
                .environment(galleryCaption)
                .environment(galleryArchive)
                .environment(galleryQueue)
                .environment(galleryLock)
                .environment(galleryMine)
                .preferredColorScheme(appearance.colorScheme)
        }
    }
}
