# LAena

내가 만든 앱들을 **하나로 합친 앱**입니다.
무료 Apple ID로는 iPad에 직접 빌드한 앱을 동시에 3개까지만 설치할 수 있고 7일마다 다시 설치해야 해서,
앱을 하나씩 따로 깔지 않고 LAena 하나에 모듈로 넣었습니다.

| 모듈 | 하는 일 | 원래 앱 |
|---|---|---|
| **PadDesk** | Mac·Windows PC 화면을 iPad에서 저지연으로 조작 (키보드·트랙패드·소리) | PadDesk |
| **Tiger** | Mac의 사진 폴더를 둘러보고 원본 그대로 iPad로 가져오기 | Tiger connect |

```
┌────────────────────────────┐   Bonjour: _paddesk._tcp, _tigerconnect._tcp   ┌────────────────────────┐
│ LAena Host (Mac, 메뉴 막대) │ ─────────────────────────────────────────────▶ │ LAena (iPad · iPhone)  │
│  · 원격 화면 서버 (PadDesk) │ ◀──── 화면·입력 (PadDesk) / 사진 HTTP (Tiger) ── │  홈 · PadDesk · Tiger  │
│  · 사진 공유 서버 (Tiger)   │                                                │  · 설정                │
└────────────────────────────┘                                                └────────────────────────┘
        Windows/PadDesk Host.exe ── 원격 화면만 ───────────────────────────────────────▲
```

## 앱 구성

**LAena (iPad · iPhone, iOS 18+)**
- **홈**: 같은 네트워크의 기기를 이름별로 묶어서 보여줍니다. 기기 카드에서 `원격 화면` / `사진`을 누르면 그 모듈로 넘어가 바로 연결합니다.
- **PadDesk / Tiger 탭**: 원래 앱 화면 그대로. iPad에서는 위쪽 탭 막대를 사이드바로 펼칠 수 있습니다.
- **Gallery 탭**: yande.re · Konachan(konachan.net) · Danbooru 그림을 추천·인기·최신·좋아요로 봅니다.
  ♥하면 태그·작가 점수가 오르고(별로예요는 내림), 추천은 점수 높은 태그로 검색해 태그 점수 합으로 순위를 매깁니다 (이 iPad에만 저장).
  등급을 고를 수 있습니다. 그림을 열면 Mac에 `AI 코멘트`를 부탁할 수 있습니다
  (Mac은 Tiger로 찾은 기기에 52791 포트로 붙음. 밖에서는 갤러리 설정에 Tailscale 주소).
  받은 코멘트는 그림과 함께 `분석함`(Application Support/Gallery/Analyzed)에 저장돼 오프라인으로 다시 볼 수 있습니다.
  `번역만`을 고르면 Mac의 영어 긴 설명을 iPad의 애플 번역(Translation 프레임워크)으로 한국어로 옮깁니다 (외부 AI 안 거침).
  `API 직접 분석`은 iPad에서 그림을 Gemini로 보내 한국어 설명을 받습니다. 갤러리 설정 › API 직접 분석에서 Gemini API 키와 모델, 페르소나를 설정합니다. AI 코멘트는 Markdown과 LaTeX 수식을 렌더링합니다.
  한국 통신망에서는 danbooru.donmai.us · konachan.com · gelbooru.com 접속이 막혀 있어 yande.re가 기본입니다.
- **AI 탭**에서 ‘AI 만들기’를 누르면 이 기기에 AI 계정을 만들고 바로 1:1 대화를 시작할 수 있습니다. 이름, @계정, 소개, 프로필 사진, 페르소나와 기억을 편집할 수 있습니다.
  - 친구를 눌러 개인 대화를 열거나 새 채팅에서 여러 명을 고릅니다. 방 상단의 사람 추가 버튼으로 기존 방에 초대할 수 있습니다.
  - 더하기 버튼에서 사진 보관함, 파일 또는 Tiger 공유 폴더의 사진을 선택합니다. 전송 전에 미리 보며 전송한 사진은 방 메뉴에서 모아 봅니다. 채팅 사진은 긴 변 최대 1600px, 프로필 사진은 최대 480px의 JPEG로 저장합니다.
  - AI 설정에서 Google Gemini API 키를 등록합니다. Gallery와 Python이 쓰는 키체인 항목을 공유하며 모델 선택은 AI 탭에만 적용됩니다. 지구본 버튼으로 방마다 Google 검색을 켜거나 끕니다. 검색을 활용한 답변 아래에서 출처를 확인할 수 있습니다.
  - 기기의 Application Support/AI에 계정, 대화, 사진을 저장합니다. Gemini에는 이 방의 최근 메시지 최대 32개와 그중 사진 최대 2장, 답변 후보의 프로필 및 기억을 전송합니다. 직접 적은 프로필 기억은 장기기억이 켜진 모든 방에서 참고합니다.
  - **기억**은 기본으로 켜집니다. 대화가 성공하면 같은 Gemini 응답에서 취향, 약속, 사건, 관계에 대한 짧은 메모를 받고, 메모가 없을 때는 기기에서 관련 문장을 선별합니다. 기억을 만들기 위한 추가 호출은 없습니다. 기존 기록은 방마다 마지막 장면의 최근 메시지 최대 600개에서 사용자가 쓴 일부 문장을 실제 답한 계정에만 한 번 연결합니다. 사진 첨부 메시지와 미응답 메시지는 자동 수집에서 제외합니다.
  - 자동 기억은 기기에서 캐릭터 ID별로 최대 160개 보관하고, 한 요청에 화자별 최대 8개, 전체 최대 24개를 골라 Gemini에 보냅니다. 한도에 도달하면 직접 편집하지 않은 가장 오래된 기억부터 교체합니다. 단체방에는 참여자 모두가 함께 들은 자동 기억만 전달합니다. 같은 캐릭터의 개인 대화는 해당 캐릭터가 들은 단체방의 기억을 참고할 수 있습니다. 역할극 호감도는 50에서 시작하며 관계 기록별 변화량은 -3~3입니다.
  - **기억 → 캐릭터**에서 출처를 확인하고 자동 기억을 수정·삭제합니다. 전체, 계정별, 방별로 사용을 끌 수 있습니다. 꺼진 동안에는 자동 저장과 기억 전송이 멈추며 현재 방의 최근 기록은 계속 사용합니다. 방을 끄면 거기서 생긴 자동 기억을 다른 방에서도 쓰지 않습니다. 장면 전환 이전의 자동 기억은 보관만 하고 방을 삭제하면 해당 방의 자동 기억도 삭제합니다. 기억 변경 시 관련 방에서 진행 중인 답장은 취소됩니다.
  - 한 번 보낼 때 Gemini에 한 번만 요청합니다. 대화 맥락에 맞게 최대 3명이 차례로 답하며 @계정으로 지정할 수 있습니다. AI 답장은 자동 요청을 만들지 않습니다. ‘다른 멤버에게 넘기기’를 누르면 직전 발화자를 제외한 멤버가 한 차례 더 진행합니다. 1:1은 AI 답장 이후 사용자 입력을 기다립니다. 새 방이나 전환된 장면에서는 첫마디를 요청할 수 있습니다. 검색과 API 사용에 비용이 들 수 있습니다.
  - 새 입력으로 이전 요청을 취소하거나 중지할 수 있습니다. ‘읽음’은 모델 응답이 도착해 첫 답장이 저장된 상태입니다. ‘작성 중’은 응답 대기와 답장이 순서대로 표시되는 동안 나옵니다.
  - **LAena AI** 메뉴에서 앱을 전환하거나 AI 화면 모드를 고릅니다. 대화 상단의 사이드바 버튼으로 목록을 접거나 펼칩니다. **전체 대화** 메뉴에서 1:1, 단체, 역할극을 골라 보고 채팅방 이름, 계정이나 메시지를 검색합니다. **친구**에서 연필로 프로필을 편집합니다. 대화 상단의 사람 아이콘으로 참여자 목록을 열면 넓은 창에서는 오른쪽에 표시됩니다.
  - **스토리**에서 직접 만든 성인 AI를 고르거나 새로 만듭니다. 빈 방에서 시작하며 첫 장면이나 관계를 입력할 필요가 없습니다. 내가 먼저 쓰거나 ‘AI가 먼저 말 걸기’를 누를 수 있습니다. 호칭과 말투 예시는 프로필에 적습니다. 친구 아이콘을 길게 누르면 ‘새 방에서 시작’을 고를 수 있습니다. 기존 여섯 이야기는 ‘시나리오로 시작하기’에 있습니다.
  - **개인 스토리**의 기본 문체는 ‘대사와 행동’입니다. Gemini에 캐릭터의 동작과 대사를 함께 요청하고 한 메시지 안에서 첫 줄에 (행동), 다음 줄에 대사를 표시합니다. 내 행동도 괄호로 적을 수 있습니다. 1.7.2까지 만든 1:1 자유 스토리에는 이 기본값을 한 번 적용합니다. 방 설정에서 ‘메신저’를 고르면 대사만 받습니다. 일반 1:1 대화는 메신저 방식입니다.
  - **단체 스토리**는 ‘스토리 → 단체 스토리 만들기’에서 AI를 두 명 이상 선택하거나 ‘대사와 행동’ 방식의 개인 스토리에 AI를 초대해서 시작합니다. 같은 공간에서 한 인물의 행동과 대사를 다음 인물이 이어받습니다. 중간에 합류한 인물의 계정과 합류 시점을 장면에 반영합니다. 한 명만 @로 불러도 같은 장면이 이어집니다. ‘다른 인물로 이어가기’는 직전 화자를 제외하고 한 차례만 진행합니다.
  - **온라인 채팅**은 일반 단체방의 기본 방식입니다. 기존 단체방도 업데이트 후 온라인으로 유지됩니다. ‘⋯ → 단체 스토리로 전환’에서 설정을 저장하거나 방 이름을 눌러 ‘대화 방식’을 바꿀 수 있습니다. 온라인에서는 메시지만 주고받으며 상단의 인원은 나와 활성화된 AI를 합친 수입니다.
  - **참여자 초대 및 방 설정**에서 AI를 추가하거나 제외하면 채팅에 이름과 함께 초대·퇴장 안내가 남습니다. 참여자 목록에서 AI를 길게 누르고 ‘이 방에서 내보내기’를 선택해도 됩니다. 프로필과 다른 방은 유지됩니다. 입퇴장 안내는 Gemini 요청과 장기기억에서 제외합니다.
  - **초대 전 로맨스로 돌아가기**는 초대 안내 아래 또는 방 상단의 ⋯ 메뉴에서 선택합니다. 초대 직전의 참여자, 대화, 관계, 문체와 수위를 복원합니다. 여러 차례 초대했다면 시점을 선택할 수 있습니다. 초대 전이 역할극이면 ‘초대 전 스토리로 돌아가기’로 표시합니다. 복원 시 작성 중인 답변은 중단됩니다.
  - 초대 후의 대화는 ‘초대 후’가 붙은 별도 방으로 보관합니다. 두 방의 자동 기억은 서로 섞이지 않습니다. 이미 삭제한 기억은 복원되지 않습니다. 1.7.5까지의 방은 초대 전 참여자를 식별할 수 있는 경우에만 복원이 가능하며, 별도로 기록되지 않은 관계와 수위 등은 현재 설정을 사용합니다.
  - 왼쪽 하단의 **기본 캐릭터 관리**에서 애니, 시나리오, 기본 친구를 켜고 끕니다. 꺼 둔 캐릭터는 초대와 응답에서 빠지며, 활성 멤버가 없는 방은 다시 켤 때까지 숨겨집니다. 휴지통으로 삭제하면 이 캐릭터의 계정과 혼자 남은 방 및 첨부 사진이 지워지고, 다른 AI가 남은 방은 대화가 유지됩니다. 기본 목록에서도 사라지며 다시 켤 수 없습니다. 같은 이름의 직접 만든 AI는 별도 계정이며 새 계정의 @이름이 겹치면 번호가 붙습니다.
  - **캐릭터**에서 작품, 이름, 별명으로 찾아 선택할 수 있습니다. 처음 선택할 때 내 AI로 복사하고, 다시 선택할 때는 내가 고친 프로필을 유지합니다. 애니 캐릭터 17명의 [기본 사진과 출처](Docs/AI-Portraits.md)는 앱에 포함되어 있어 인터넷 없이도 표시됩니다. 사진이나 아이콘으로 바꾼 후에는 프로필 편집에서 ‘기본 프사로 복원’을 누르세요.
  - 모든 캐릭터로 자유 대화와 역할극을 따로 열 수 있습니다. 미성년 캐릭터와 함께하는 역할극은 비성적인 장면으로 진행하며, 성인 로맨스의 수위 설정은 적용되지 않습니다. 성인 로맨스를 이어가던 방에 미성년 캐릭터를 초대하면 새 장면부터 시작합니다.
  - 비공식 프로필 17개의 배경 설정은 [유녀전기](https://youjo-senki.jp/character.html), [최애의 아이](https://ichigoproduction.com/Season3/chara/memcho.html) 및 [ABEMA 인물 소개](https://times.abema.tv/articles/-/10087543), [스파이 패밀리](https://spy-family.net/tvseries/), [주술회전](https://jujutsukaisen.jp/character/index_1st.php), [카우보이 비밥](https://www.cowboy-bebop.net/world/)을 참고했습니다.
  - 방별 표현 상한은 1 설렘, 2 플러팅, 3 입맞춤, 4 뜨거운 밤, 5 성인입니다. 기본값은 2입니다. 하트 메뉴에서 바꾸거나 방 설정에서 문체, 시작 관계, 내 역할과 경계를 편집하세요. 수위 변경 시 작성 중인 요청이 중지됩니다. 로맨스 방을 시작할 때는 Google 검색이 기본으로 꺼집니다.
  - 수위는 대화 지침이며 Gemini의 응답을 보장하지 않습니다. API가 차단 상태를 돌려주면 앱에서 장면을 전환하고 자동으로 다시 호출하지 않습니다. 하트 메뉴에서 직접 장면을 넘길 수도 있습니다. 이전 대화와 사진은 기기에 보존하며 이후 요청에는 새 장면부터 보냅니다. 캐릭터의 기억과 방에 적어 둔 관계 및 경계는 유지됩니다.
- **Python 탭**: iPad 안의 Python 3.12(BeeWare Python-Apple-support)로 스크립트를 쓰고 바로 실행합니다. 출력은 콘솔에, ■로 KeyboardInterrupt.
  프로젝트는 `Documents/Python/<이름>` 폴더 하나씩(파일 앱의 LAena › Python), 설정(id·시작 파일)은 그 안 `.laena.json`.
  ▶는 시작 파일을 프로젝트 폴더를 작업 폴더·import 위치로 해서 실행합니다. 폴더·zip·.py를 새 프로젝트로 가져올 수 있습니다.
  pip 패키지는 모든 프로젝트가 같이 쓰는 `Application Support/Python/site-packages`, 프로젝트의 `requirements.txt`로 한 번에 설치.
  pip는 순수 Python wheel만 받습니다 (기기에서는 내려받은 네이티브 확장을 읽을 수 없음). discord.py는 3.12에서 그대로 설치됩니다.
  `비밀 값`(키체인)은 실행하는 동안에만 환경 변수로 넘어갑니다. 모든 프로젝트용과 한 프로젝트용이 있고 이름이 겹치면 프로젝트 값이 이깁니다.
  iOS 백그라운드 제한 때문에 봇은 LAena가 떠 있는 동안만 돕니다.
  `AI 도우미`(✦): Gemini 또는 Claude API를 iPad에서 바로 불러, AI가 도구(list_files·read_file·write_file·edit_file)로
  프로젝트 안 파일만 읽고 씁니다. 대화는 `Application Support/Python/assistant/<프로젝트 id>.json`, 바꾼 파일은 답마다 되돌리기.
  Gemini 키는 Gallery와 같은 키체인 항목, Claude 키는 `python.ai.anthropic`. Claude는 `claude-opus-5-5`가 기본이고 `fallbacks: "default"`.
- **설정**: 테마(기본 다크), PadDesk 설정, Tiger 보관 설정.

**LAena Host (Mac, macOS 15+)**
- 메뉴 막대 아이콘 하나로 두 서비스를 같이 켭니다. 패널에 접속 비밀번호와 사진 공유 스위치가 있습니다.
- **이미지 분석 (Caption)**: iPad가 이미지 URL을 보내면 로컬 조이캡션 모델(llama.cpp)로 영어 설명을 돌려줍니다 (`GET :52791/caption`).
  모델은 요청이 올 때만 켜지고(약 7.5GB) 쉬면 1분 뒤 꺼집니다. 원격 화면이 연결되면 바로 끄고 쉽니다.
  필요: `brew install llama.cpp`, 모델 파일은 `/Volumes/outssd/models/joycaption-beta-one/` (창의 Caption에서 변경).
- **페르소나 코멘트**: `GET :52791/persona?url=…&rating=s|q|e&persona=<id>` — 영어 캡션을 Gemini(s 등급)·Grok(q·e 등급)이
  페르소나 말투의 한국어 2~4문장으로 다듬습니다. 한쪽이 거부하면 다른 쪽에 한 번, 둘 다 거부하면 영어 캡션을 돌려줍니다.
  API 키는 창의 Caption › 페르소나 · AI에서 입력 (키체인 저장). AI에는 이미지가 아니라 설명 글만 보냅니다.
- 창: `개요`(두 서비스 상태·주소·권한·로그인 시 실행) · `PadDesk` · `Tiger`.
- 예전 PadDesk Host / Tiger connect Host가 같이 켜져 있으면 개요에서 알려줍니다. 둘 다 끄고 LAena Host만 쓰면 됩니다.

통신 규약은 원래 앱과 같아서 **LAena ↔ 예전 호스트**, **예전 iPad 앱 ↔ LAena Host** 조합도 동작합니다.

## 빌드와 설치

1. 처음 한 번, iPad용 Python(118 MB, 저장소에 넣지 않음)을 받습니다. 없으면 LAena 빌드가 실패합니다.
   ```bash
   sh Tools/fetch-python.sh
   ```
   `LAena.xcodeproj`를 Xcode로 엽니다. 빌드 단계 `Install Python`이 표준 라이브러리를 앱에 넣고 확장 모듈을 framework로 바꿔 서명합니다.
2. **LAena Host (Mac)**: 터미널에서 아래 스크립트를 실행하면 서명해서 빌드하고 `응용 프로그램` 폴더에 설치한 뒤 실행합니다.
   ```bash
   Tools/install-host.sh
   ```
   - 처음 실행하면 **화면 기록**과 **손쉬운 사용** 권한을 요청합니다. 켠 뒤 앱을 종료하고 다시 실행하세요.
   - 개요에서 `로그인 시 자동 실행`을 켜 두면 편합니다. 예전 PadDesk Host·Tiger connect Host는 꺼 두세요.
   - 접속 비밀번호는 새로 만들어집니다(예전 PadDesk Host와 따로 저장). 메뉴 막대의 독수리 아이콘을 누르면 보입니다.
3. **LAena** 스킴 → iPad(또는 iPhone)로 실행
   - Signing & Capabilities의 Team은 본인 Apple ID(Personal Team)로. 번들 ID가 이미 쓰인다고 나오면 `com.mclusky0626.laena`의 가운데를 바꾸세요.
   - 무료 계정: iPad **설정 › 일반 › VPN 및 기기 관리**에서 개발자 앱 신뢰, 7일마다 다시 설치.
   - 처음 실행하면 로컬 네트워크 접근을 묻습니다. 허용해야 Mac이 보입니다.
4. 예전 PadDesk·Tiger connect iPad 앱은 지워도 됩니다. (PadDesk 비밀번호는 LAena에서 한 번 다시 입력)

이 Mac에 보관한 iPad용 빌드가 있으면 iPad를 연결하고 `Tools/install-ipad.command`를 실행합니다. `build/iPad/LAena.zip`의 서명과 설치 대상을 확인한 뒤 업데이트합니다. 개발 서명이 만료된 경우 연결한 iPad용으로 Xcode에서 다시 빌드합니다. 설치 없이 확인하려면 `Tools/install-ipad.command --check`를 사용합니다.

빌드만 확인하려면:

```bash
Tools/build-check.sh
```

Gemini 요청 구성, 발화자 제한, 취소, 재시도 및 저장을 Mac에서 오프라인으로 검사하려면 다음 명령을 실행합니다.

```bash
xcrun swiftc -parse-as-library LAena/Modules/AI/{AIModels,AIMemory,AICharacters,AIRomance,AIGemini,AIChatStore}.swift Tests/AIChatTests.swift -o /tmp/laena-ai-tests
/tmp/laena-ai-tests
```

## 디자인

- LAena 자체(홈·설정·로고)는 흑백 + 시스템 강조색. 그라데이션·네온 효과는 쓰지 않습니다.
- 안에 든 앱은 원래 아이콘과 고유 색을 그대로 씁니다 (PadDesk 파랑 `#1595D9`, Tiger 주황 `#FE9021`).
  아이콘, 그 앱으로 바로 가는 버튼, 그 앱의 스위치에 들어갑니다.
- 카드·아이콘 타일·버튼은 Liquid Glass(iOS·macOS 26+), 이전 버전은 시스템 머티리얼.
- 로고 원본은 `Branding/laena-logo-source.png`. `swift Tools/make-icons.swift`를 실행하면 배경을 지우고
  앱 아이콘(iPad 라이트·다크·틴트, Mac), 앱 안 로고, 메뉴 막대 아이콘, 투명 로고 PNG(`Branding/`)를 다시 만듭니다.

## 버전 규칙

`a.b.c.d` (끝의 0은 생략: 1.4.1 = 1.4.1.0). 두 타깃의 `MARKETING_VERSION`은 Apple 번들 버전인 `a.b.c`로 두고, 출시할 때마다 `CURRENT_PROJECT_VERSION`(+1)과 `LAenaChangelog`를 갱신합니다. 버그 수정의 `d`는 LAena 앱과 변경 기록에 표시합니다.
- **a**: 거의 전체가 바뀌는 큰 업데이트
- **b**: 새 앱(모듈) 추가 — Tiger, PadDesk, Discord Alt, Gallery 같은
- **c**: 기존 앱 안에 기능 하나 추가
- **d**: 자잘한 버그 수정

## 폴더 구조

```
LAena/                 iPad·iPhone 앱
  App/                 진입점, 탭(LAenaRootView), 모듈 목록(LAenaModule), 모듈 간 이동(LAenaRouter)
  Hub/                 홈(주변 기기·앱), 설정
  Design/              색·카드·아이콘 등 공통 디자인
  Modules/PadDesk/     원격 화면 클라이언트
  Modules/Tiger/       사진 브라우저
  Modules/AI/          AI 계정, 개인·단체 채팅, Gemini와 Google 검색, 사진 첨부
  Modules/Gallery/     일러스트 갤러리: booru API(BooruClient), 취향·추천(GalleryTaste·GalleryStore), Mac 코멘트
LAenaHost/             Mac 앱
  App/                 진입점, 창(개요), 메뉴 막대 패널
  Modules/PadDesk/     화면 캡처·인코딩·입력 주입·가상 디스플레이
  Modules/Tiger/       사진 HTTP 서버·썸네일
  Modules/Caption/     이미지 분석: 모델 켜고 끄기(CaptionEngine), HTTP, 결과 저장(SQLite)
Shared/                양쪽 앱이 같이 쓰는 통신 규약 (PadDesk, Tiger, Caption)
Config/                Info.plist, 브리징 헤더(Mac: 가상 디스플레이 비공개 API, iPad: Python C API)
ThirdParty/            Python.xcframework (Tools/fetch-python.sh로 받음, git에 안 올림)
Windows/               PadDesk Windows 호스트 (Rust, 별도 빌드 — Windows/README.md)
Branding/              로고 원본과 배경을 지운 로고 PNG
Tools/                 아이콘 생성기, 빌드 확인, Mac 호스트 설치, Python 받기·빌드 단계 스크립트
```

## 새 앱 합치기

1. 코드를 `LAena/Modules/<이름>/`에 넣습니다. (Mac 쪽이 있으면 `LAenaHost/Modules/<이름>/`, 공용은 `Shared/<이름>/`)
   폴더가 Xcode와 자동 동기화되므로 프로젝트 파일은 건드리지 않아도 됩니다.
2. 원래 앱의 `@main` 진입점은 지우고, 앱 수준 상태(`@State`/`@StateObject`)는 `LAenaApp`으로 옮깁니다.
3. 다른 모듈과 이름이 겹치는 타입은 접두어를 붙입니다. (예: `HostBrowser` → `PadDeskHostBrowser`, `TigerHostBrowser`)
4. `LAenaModule`에 항목을, `LAenaTab`에 case를, `LAenaRootView`에 탭을 추가합니다.
5. Info.plist 항목(Bonjour 서비스, 권한 문구 등)은 `Config/LAena-Info.plist` 또는 프로젝트의 `INFOPLIST_KEY_*`에 합칩니다.
6. UserDefaults 키가 다른 모듈과 겹치지 않는지 확인합니다.

## 한계

- 외부 서버 없음. 밖에서는 Tailscale (PadDesk만).
- AI 모델 파일(.gguf 등)은 저장소에 넣지 않습니다 (`.gitignore`). 외장 SSD의 `/Volumes/outssd/models/`에 둡니다.
- PadDesk의 가상 디스플레이는 macOS 비공개 API(CGVirtualDisplay)를 쓰므로 App Store 배포용이 아닙니다.
