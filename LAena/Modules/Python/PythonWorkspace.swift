import Foundation
import Observation

/// 스크립트 파일들 (Documents/Python, 파일 앱의 'LAena › Python'에서도 보이고 넣을 수 있음)
@MainActor
@Observable
final class PythonWorkspace {
    static let shared = PythonWorkspace()

    private(set) var files: [URL] = []

    var folder: URL { PythonRuntime.scriptsFolder }

    func refresh() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        files = urls
            .filter { ["py", "txt", "json", "md"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// 처음 열 때 예제 두 개를 넣어 둠
    func addSamplesIfEmpty() {
        refresh()
        guard files.isEmpty else { return }
        for (name, text) in Self.samples {
            try? text.write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
        }
        refresh()
    }

    func read(_ url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    func write(_ text: String, to url: URL) {
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// 새 파일 (.py가 없으면 붙이고, 같은 이름이 있으면 번호를 붙임)
    func create(named raw: String) -> URL? {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        guard !name.isEmpty else { return nil }
        if (name as NSString).pathExtension.isEmpty { name += ".py" }
        var url = folder.appending(path: name)
        var number = 2
        while FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            let base = (name as NSString).deletingPathExtension
            url = folder.appending(path: "\(base) \(number).\((name as NSString).pathExtension)")
            number += 1
        }
        write("", to: url)
        refresh()
        return url
    }

    func delete(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        refresh()
    }

    static let samples: [(String, String)] = [
        ("hello.py", """
        # LAena Python 예제: 위쪽 ▶를 누르면 아래 콘솔에 결과가 나옵니다.
        import platform
        import sys
        import time

        print("안녕하세요, iPad의 Python입니다!")
        print("Python", sys.version.split()[0], "·", platform.platform())

        for i in range(5, 0, -1):
            print(f"{i}…")
            time.sleep(0.5)

        print("끝! 실행 중에 ■를 누르면 스크립트를 멈춥니다.")

        """),
        ("discord_bot.py", """
        # 디스코드 봇 예제 (discord.py)
        #
        # 1. 왼쪽 '패키지'에서 discord.py를 설치합니다.
        # 2. 왼쪽 '비밀 값'에 DISCORD_TOKEN을 넣습니다.
        #    (디스코드 개발자 포털 › 내 앱 › Bot › Reset Token)
        # 3. 같은 Bot 화면에서 'Message Content Intent'를 켭니다.
        # 4. ▶로 실행하고, 봇이 있는 채널에 !ping 을 보내 봅니다.
        #
        # iPad에서는 LAena가 화면에 떠 있는 동안만 봇이 돕니다.
        # 다른 앱으로 가면 iOS가 잠시 뒤 멈추고, 돌아오면 다시 이어서 연결합니다.

        import os

        import discord

        intents = discord.Intents.default()
        intents.message_content = True
        client = discord.Client(intents=intents)


        @client.event
        async def on_ready():
            print(f"로그인했습니다: {client.user} · 서버 {len(client.guilds)}개")


        @client.event
        async def on_message(message):
            if message.author.bot:
                return
            if message.content == "!ping":
                await message.channel.send(f"pong! {client.latency * 1000:.0f}ms · iPad의 LAena에서 실행 중")


        token = os.environ.get("DISCORD_TOKEN")
        if not token:
            raise SystemExit("왼쪽 '비밀 값'에 DISCORD_TOKEN을 먼저 넣어 주세요.")

        client.run(token)

        """),
    ]
}
