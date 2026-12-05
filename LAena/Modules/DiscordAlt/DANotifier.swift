import Foundation
import UserNotifications

/// 멘션·DM 알림 (앱이 켜져 있는 동안만: iOS가 백그라운드 연결을 끊기 때문)
final class DANotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = DANotifier()

    /// 알림을 누르면 그 채팅을 엶 (메인 스레드에서 부름)
    var onOpen: ((String) -> Void)?

    private let center = UNUserNotificationCenter.current()
    private static let categoryPrefix = "discordAlt."

    override private init() {
        super.init()
        center.delegate = self
    }

    func requestPermission() {
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func post(message m: DAMessage, channelTitle: String, guildName: String?) {
        let content = UNMutableNotificationContent()
        let author = m.author?.displayName ?? "알 수 없음"
        if let guildName {
            content.title = "\(author) (\(channelTitle), \(guildName))"
        } else {
            content.title = author
        }
        var body = DAMarkup.plain(m.content ?? "")
        if body.isEmpty, let n = m.attachments?.count, n > 0 { body = "파일 \(n)개를 보냈습니다." }
        if body.isEmpty, m.stickerItems?.isEmpty == false { body = "스티커를 보냈습니다." }
        content.body = body
        content.sound = .default
        content.threadIdentifier = Self.categoryPrefix + m.channelId
        content.userInfo = ["channelId": m.channelId]

        let request = UNNotificationRequest(identifier: Self.categoryPrefix + m.id, content: content, trigger: nil)
        center.add(request)
    }

    /// 채팅을 읽으면 그 채팅의 알림을 알림 센터에서 지움
    func clear(channel id: String) {
        let thread = Self.categoryPrefix + id
        center.getDeliveredNotifications { list in
            let ids = list.filter { $0.request.content.threadIdentifier == thread }.map(\.request.identifier)
            if !ids.isEmpty { self.center.removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }

    /// 계정을 바꾸면 이전 계정의 알림을 모두 지움 (눌러도 열 수 없으므로)
    func clearAll() {
        center.getDeliveredNotifications { list in
            let ids = list.filter { $0.request.content.threadIdentifier.hasPrefix(Self.categoryPrefix) }.map(\.request.identifier)
            if !ids.isEmpty { self.center.removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }

    // MARK: UNUserNotificationCenterDelegate

    /// 앱이 앞에 있어도 배너로 보여 줌 (보고 있는 채팅이면 애초에 알림을 만들지 않음)
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if let id = response.notification.request.content.userInfo["channelId"] as? String {
            DispatchQueue.main.async { self.onOpen?(id) }
        }
        completionHandler()
    }
}
