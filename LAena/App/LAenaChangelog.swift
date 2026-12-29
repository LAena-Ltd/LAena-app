import SwiftUI

/// 버전별로 달라진 점.
/// 새 버전을 낼 때 `releases` 맨 앞에 항목을 추가하세요. 업데이트 뒤 처음 켜면 자동으로 한 번 보여 줍니다.
struct LAenaRelease: Identifiable {
    struct Change: Identifiable {
        enum Kind { case new, improved, fixed }
        let id = UUID()
        let kind: Kind
        /// 어느 앱의 변경인지 (nil이면 LAena 전체)
        let module: LAenaModule?
        let text: String
    }

    let version: String
    let date: String
    let changes: [Change]

    var id: String { version }
}

enum LAenaChangelog {
    static let releases: [LAenaRelease] = [
        LAenaRelease(version: "1.9.0", date: "2026년 12월 29일", changes: [
            .init(kind: .new, module: .ai, text: "스토리 노트에서 인물을 눌러 생활 패턴과 장소, 신뢰·질투·서운함·애착·화남을 조절할 수 있어요. 떨어져 있던 동안의 대화와 사진은 그 인물에게 전달하지 않아요."),
            .init(kind: .new, module: .ai, text: "‘내일 오후 3시에 만나자’ 같은 약속을 극중 날짜에 기록해요. 해당 시각부터 다음 답장이나 켜 둔 선톡에서 인물이 먼저 언급할 수 있어요."),
            .init(kind: .improved, module: .ai, text: "중요한 일과 취향을 오래 기억하고, 이야기와 관련 있는 기억만 골라 보내요. 일과와 감정, 일정은 추가 API 호출 없이 기기에서 계산해요."),
        ]),
        LAenaRelease(version: "1.8.5", date: "2026년 12월 29일", changes: [
            .init(kind: .fixed, module: .ai, text: "개인·단체 스토리에서도 이름 옆에 프로필 사진을 표시해요. 사진을 누르면 해당 AI의 프로필을 열 수 있어요."),
        ]),
        LAenaRelease(version: "1.8.4", date: "2026년 12월 29일", changes: [
            .init(kind: .fixed, module: .ai, text: "다른 답변을 고를 때 극중 날짜가 전날로 돌아가는 문제를 고쳤어요. 기존 대화에서 잘못된 답변 시각과 장소를 복구해요."),
            .init(kind: .improved, module: .ai, text: "스토리에서 오른쪽 노트로 시간과 장소, 호감도, 약속을 확인해요. 노트를 접으면 시간 변경과 되돌리기가 입력창 옆으로 옮겨져요."),
            .init(kind: .improved, module: .ai, text: "‘하루 뒤’나 ‘(하루 지나고)’로 같은 시각의 다음 날로 이동해요. ‘내 답장 추천’은 쓰던 말 뒤에 붙이거나 바꿀 수 있어요."),
        ]),
        LAenaRelease(version: "1.8.3", date: "2026년 12월 28일", changes: [
            .init(kind: .fixed, module: .ai, text: "극중 날짜와 요일을 달력으로 계산해요. 날짜를 직접 바꾸거나 자정을 넘겨도 이전 장면과 현재 대화를 구분해요."),
            .init(kind: .improved, module: .ai, text: "장면 설정에 ‘다음 날’을 추가했어요. 지난 대사와 약속에는 기록한 날을 표시하고 새 장소에 도착하면 이전 동작을 정리해요."),
            .init(kind: .new, module: .ai, text: "휴지통에서 AI 계정과 채팅방을 복구할 수 있어요. 삭제 직후에는 채팅 목록의 ‘실행 취소’를 눌러 보세요."),
            .init(kind: .new, module: .ai, text: "장면을 넘기면 지난 이야기를 요약해 이어 가요. ‘내 대답 추천’으로 세 가지 답장 후보를 받아 볼 수 있어요."),
        ]),
        LAenaRelease(version: "1.8.2", date: "2026년 12월 22일", changes: [
            .init(kind: .fixed, module: .ai, text: "짧은 대화 뒤 극중 시간이 갑자기 뛰던 문제를 고쳤어요. AI 답장과 리롤은 시계를 바꾸지 않아요."),
            .init(kind: .improved, module: .ai, text: "대화 첫머리에 (5분 뒤)처럼 적거나 장면 설정에서 시간을 조절하세요. ‘이전 시각으로 되돌리기’로 대화와 관계는 유지한 채 시계만 돌릴 수 있어요."),
        ]),
        LAenaRelease(version: "1.8.1", date: "2026년 12월 22일", changes: [
            .init(kind: .fixed, module: .ai, text: "장면을 넘기거나 일반 기억이 오래돼도 호감도를 유지해요. 상단 장면을 누르면 이 방에서 나에게 느끼는 호감도를 확인할 수 있어요."),
            .init(kind: .improved, module: .ai, text: "스토리에서는 극중 시간만 따라가요. 앱을 오래 닫아 두거나 선톡을 받아도 같은 순간부터 이어집니다."),
            .init(kind: .new, module: .ai, text: "채팅방 상단의 ‘기록’에서 장면과 관계가 바뀐 순간을 찾아보세요. ‘대화 보기’를 누르면 해당 메시지로 이동해요."),
        ]),
        LAenaRelease(version: "1.8.0", date: "2026년 12월 21일", changes: [
            .init(kind: .new, module: .ai, text: "책갈피로 대화를 저장하고 새 방에서 불러오세요. 마지막 AI 답변 아래 ‘다른 답변’을 누르면 새 후보를 받아 좌우로 비교할 수 있어요."),
            .init(kind: .new, module: .ai, text: "스토리는 시간과 장소, 복장, 소지품과 동작을 기억해요. 단체방에서는 인물마다 상대에게 느끼는 감정과 친밀도가 달라져요. 방 상단에서 확인하고 수정하세요."),
            .init(kind: .new, module: .ai, text: "프로필에서 답변 길이와 적극성을 고르세요. 방 설정에서 선톡을 켜면 앱을 사용하는 동안 AI가 먼저 말을 걸어요."),
        ]),
        LAenaRelease(version: "1.7.6", date: "2026년 12월 20일", changes: [
            .init(kind: .new, module: .ai, text: "채팅방의 ⋯ 메뉴나 초대 안내 아래에서 ‘초대 전 로맨스로 돌아가기’를 누르세요. 이전 참여자와 장면으로 돌아가고 초대 후 대화는 별도 방에 남아요."),
            .init(kind: .improved, module: .ai, text: "이제 AI를 초대할 때 관계와 수위, 문체를 저장해요. 이전 버전의 대화는 참여자를 확인할 수 있는 초대 기록에서 현재 설정으로 돌아갈 수 있어요."),
        ]),
        LAenaRelease(version: "1.7.5", date: "2026년 12월 20일", changes: [
            .init(kind: .new, module: .ai, text: "‘스토리’에서 단체 스토리를 만들거나 개인 스토리에 AI를 초대해 보세요. 같은 공간에서 각자 행동하고 앞사람의 말과 움직임에 반응해요."),
            .init(kind: .improved, module: .ai, text: "기존 단체방은 온라인 채팅으로 유지돼요. 방 설정에서 ‘단체 스토리’로 바꿀 수 있고, @로 한 명을 지목해도 같은 장면이 이어져요."),
        ]),
        LAenaRelease(version: "1.7.4", date: "2026년 12월 20일", changes: [
            .init(kind: .new, module: .ai, text: "AI를 초대하거나 내보내면 채팅에 이름과 함께 안내가 남아요. 참여자 목록에서 AI를 길게 눌러 이 방에서만 내보낼 수 있어요."),
        ]),
        LAenaRelease(version: "1.7.3", date: "2026년 12월 19일", changes: [
            .init(kind: .new, module: .ai, text: "개인 스토리에서 캐릭터의 행동이 대사 위에 괄호로 표시돼요. 방 설정에서 ‘메신저’와 ‘대사와 행동’을 선택할 수 있어요."),
            .init(kind: .improved, module: .ai, text: "단체 채팅에서는 각자 온라인으로 접속해 메시지만 주고받아요. 한 명만 불러도 단체방 설정이 유지돼요."),
        ]),
        LAenaRelease(version: "1.7.2", date: "2026년 12월 19일", changes: [
            .init(kind: .fixed, module: .ai, text: "1:1에서 AI는 답한 뒤 내 메시지를 기다려요. 단체 대화를 이어갈 때는 직전 화자를 제외해요."),
            .init(kind: .improved, module: .ai, text: "대화 목록을 하나로 합치고 메시지는 시간순으로 왼쪽에 정렬했어요. 왼쪽 위 ‘LAena AI’에서 다른 앱으로 이동하거나 화면 모드를 바꿀 수 있어요."),
        ]),
        LAenaRelease(version: "1.7.1", date: "2026년 12월 19일", changes: [
            .init(kind: .new, module: .ai, text: "캐릭터별 장기기억이 기본으로 켜졌어요. 캐릭터가 다른 방에서도 약속과 취향, 함께한 일, 관계 변화를 떠올려요. 단체방에는 모두가 함께 들은 자동 기억만 가져와요."),
            .init(kind: .new, module: .ai, text: "‘기억’에서 호감도를 확인하고 기억을 수정하거나 지우세요. 전체, AI별, 방별로 장기기억을 끌 수 있어요. 켜 두면 관련 기억이 Gemini 요청에 포함돼요."),
        ]),
        LAenaRelease(version: "1.7.0", date: "2026년 12월 19일", changes: [
            .init(kind: .improved, module: .ai, text: "AI 탭에 세로 메뉴와 채팅 필터가 생겼어요. 친구를 길게 눌러 새 대화를 열고, ‘관리’에서 기본 캐릭터를 켜고 끌 수 있어요."),
            .init(kind: .new, module: .ai, text: "채팅방 위의 사람 아이콘으로 멤버를 확인하세요. 넓은 창에서는 대화 옆에 참여자 목록을 펼쳐 둘 수 있어요."),
        ]),
        LAenaRelease(version: "1.6.4", date: "2026년 12월 19일", changes: [
            .init(kind: .new, module: .ai, text: "AI 탭의 ‘기본 캐릭터 관리’에서 기본 AI를 개별 또는 한꺼번에 켜고 끌 수 있어요. 휴지통을 누르면 영구 삭제할 수 있어요."),
            .init(kind: .improved, module: .ai, text: "같은 이름으로 새 AI를 만들어도 각자의 기억과 대화를 따로 저장해요. 계정 이름이 겹치면 자동으로 번호를 붙입니다."),
        ]),
        LAenaRelease(version: "1.6.3", date: "2026년 12월 19일", changes: [
            .init(kind: .new, module: .ai, text: "애니 캐릭터 17명에게 기본 프사가 생겼어요. 직접 지정한 사진은 유지되고, 프로필 편집에서 기본 프사로 복원할 수 있어요."),
            .init(kind: .improved, module: .ai, text: "모든 캐릭터를 1:1과 단체 역할극에 초대하고, 방마다 관계와 첫 장면을 직접 정할 수 있어요."),
        ]),
        LAenaRelease(version: "1.6.2", date: "2026년 12월 19일", changes: [
            .init(kind: .improved, module: .ai, text: "‘로맨스 시작’에서 내 AI를 바로 고르세요. 미리 정한 장면이나 관계 없이 대화하고, 원할 때만 AI에게 첫마디를 부탁할 수 있어요."),
            .init(kind: .new, module: .ai, text: "‘애니 캐릭터’에서 5개 작품의 프로필 17개를 검색해 내 AI로 추가하세요. 일반 대화와 단체방에서도 초대할 수 있어요."),
            .init(kind: .new, module: .ai, text: "내 AI 프로필에 호칭과 말투 예시를 적을 수 있어요. 새 방에서 시작하려면 친구 아이콘을 길게 누르세요."),
        ]),
        LAenaRelease(version: "1.6.1", date: "2026년 12월 19일", changes: [
            .init(kind: .new, module: .ai, text: "AI 탭의 ‘로맨스 시작’에서 여섯 가지 이야기 중 하나를 고르세요. 두 사람의 첫 장면과 캐릭터의 첫 대사가 준비돼 있어요."),
            .init(kind: .new, module: .ai, text: "채팅방의 하트로 수위를 1~5단계로 조절하세요. 방 설정에서 내 역할, 관계, 문체와 지켜 줬으면 하는 선을 정할 수 있어요. 직접 만든 AI도 지원해요."),
            .init(kind: .improved, module: .ai, text: "Gemini가 장면을 차단하면 자동으로 다시 요청하지 않고 다음 장면으로 넘어가요. 이전 대화와 사진은 방에 그대로 남아요."),
        ]),
        LAenaRelease(version: "1.6.0", date: "2026년 12월 19일", changes: [
            .init(kind: .new, module: .ai, text: "AI 탭에서 이름, 계정, 사진과 페르소나를 정해 AI 친구를 만드세요. 일대일로 이야기하거나 여러 명을 한 방에 초대할 수 있어요. 메시지를 길게 눌러 AI의 기억에 추가하세요."),
            .init(kind: .new, module: .ai, text: "사진 앱, 파일, Tiger에서 고른 사진을 보내고 Google 검색 출처도 확인하세요. Gallery와 Python에 저장한 Gemini 키를 함께 씁니다."),
            .init(kind: .new, module: .ai, text: "단체방에서는 대화에 어울리는 친구가 최대 3명까지 답해요. @계정으로 콕 집어 부르거나 ‘대화 이어가기’로 한 차례 더 수다를 들을 수 있어요."),
        ]),
        LAenaRelease(version: "1.5.2", date: "2026년 12월 12일", changes: [
            .init(kind: .new, module: .python, text: "AI 도우미: 위쪽 ✦를 누르면 편집기 옆에 AI 대화가 열립니다. 만들고 싶은 걸 말하면 AI가 프로젝트 파일을 읽고, 새 파일을 만들고, 코드를 고쳐 줘요."),
            .init(kind: .new, module: .python, text: "Gemini와 Claude 중에 고르고 내 API 키를 씁니다. Gemini 키는 Gallery의 API 직접 분석과 같이 쓰고, Claude 키는 키체인에 저장돼요."),
            .init(kind: .new, module: .python, text: "AI가 바꾼 파일은 답마다 보이고 눌러서 바로 열 수 있습니다. 마음에 안 들면 '이 답의 변경 되돌리기'로 원래대로 돌려요."),
            .init(kind: .new, module: .python, text: "대화는 프로젝트마다 저장되고 AI가 앞의 대화를 기억합니다. 입력창 왼쪽 터미널 버튼을 켜면 콘솔 출력(에러)을 같이 보내 고쳐 달라고 할 수 있어요."),
        ]),
        LAenaRelease(version: "1.5.1", date: "2026년 12월 12일", changes: [
            .init(kind: .new, module: .python, text: "프로젝트: 폴더 하나가 프로젝트 하나입니다. 왼쪽 위 프로젝트 버튼에서 여러 프로젝트를 만들고 바꿔 열 수 있고, 마지막에 보던 파일로 다시 열어요."),
            .init(kind: .new, module: .python, text: "프로젝트 안에 파일과 폴더를 여러 개 두고 서로 import할 수 있습니다. ▶는 시작 파일(main.py)부터 실행하고, 길게 누르면 지금 연 파일만 실행해요."),
            .init(kind: .new, module: .python, text: "불러오기: 파일 앱의 폴더, GitHub에서 받은 zip, .py 파일을 새 프로젝트로 가져옵니다. 이름 바꾸기·복제·지우기도 됩니다."),
            .init(kind: .new, module: .python, text: "비밀 값을 프로젝트마다 따로 둘 수 있어 봇 프로젝트마다 다른 DISCORD_TOKEN을 씁니다. requirements.txt가 있으면 패키지 화면에서 한 번에 설치해요."),
            .init(kind: .improved, module: .python, text: "1.5에서 만든 스크립트는 '내 스크립트' 프로젝트로 옮겨 둡니다."),
        ]),
        LAenaRelease(version: "1.5", date: "2026년 12월 11일", changes: [
            .init(kind: .new, module: .python, text: "새 앱 Python: iPad 안에서 Python 3.12 스크립트를 쓰고 ▶로 바로 실행합니다. 출력은 아래 콘솔에 나오고, ■로 멈출 수 있어요."),
            .init(kind: .new, module: .python, text: "pip로 순수 Python 패키지를 설치합니다 (discord.py, requests 등). C 확장만 있는 패키지는 iPad에서 실행할 수 없어 설치되지 않습니다."),
            .init(kind: .new, module: .python, text: "디스코드 봇 예제가 들어 있습니다. 봇 토큰은 '비밀 값'에 넣으면 키체인에 저장되고 실행할 때만 넘어갑니다. LAena가 화면에 떠 있는 동안만 봇이 돌아요."),
            .init(kind: .new, module: .python, text: "스크립트는 파일 앱의 LAena › Python 폴더에 있어서 Mac에서 쓴 .py 파일도 넣어 쓸 수 있습니다."),
        ]),
        LAenaRelease(version: "1.4.13", date: "2026년 12월 9일", changes: [
            .init(kind: .new, module: .gallery, text: "답이 바로바로: API 직접 분석과 그림 대화에서 Gemini가 쓰는 대로 글이 이어서 보입니다. 다 쓸 때까지 기다리지 않아도 돼요."),
            .init(kind: .new, module: .gallery, text: "내 사진: 갤러리 위쪽 '내 사진'에서 사진 앱의 사진을 가져와 Gemini로 분석하고 이어서 대화할 수 있습니다. 가져온 사진은 위치 정보 없이 이 iPad에 보관돼요."),
            .init(kind: .new, module: .tiger, text: "Mac 사진을 열고 위쪽 ✦ 버튼을 누르면 Gallery의 '내 사진'으로 보내 바로 분석하고 대화할 수 있습니다."),
        ]),
        LAenaRelease(version: "1.4.12.3", date: "2026년 12월 7일", changes: [
            .init(kind: .fixed, module: .gallery, text: "같은 사진의 이어 묻기 대화도 페르소나별로 따로 열고 저장합니다."),
        ]),
        LAenaRelease(version: "1.4.12.2", date: "2026년 12월 7일", changes: [
            .init(kind: .fixed, module: .gallery, text: "API 직접 분석 결과를 페르소나별로 보관합니다. 사진에서 페르소나를 바꾸면 그 페르소나로 저장한 결과를 다시 볼 수 있어요."),
        ]),
        LAenaRelease(version: "1.4.12.1", date: "2026년 12월 7일", changes: [
            .init(kind: .fixed, module: .gallery, text: "그림과 대화에서 질문과 답의 LaTeX 수식을 표시하고, 한글 조사가 붙은 굵은 글씨가 풀리던 문제를 수정했습니다."),
        ]),
        LAenaRelease(version: "1.4.12", date: "2026년 12월 6일", changes: [
            .init(kind: .new, module: .gallery, text: "그림과 대화: API 직접 분석 결과 밑의 '이 그림에 대해 더 물어보기'로 Gemini와 이어서 대화합니다. 보낼 때마다 그림과 지난 대화를 함께 보내서 앞의 맥락을 기억해요."),
            .init(kind: .new, module: .gallery, text: "대화는 그림과 함께 분석함에 저장되고, 다시 열면 이어서 할 수 있습니다. 대화가 있는 그림은 목록에 말풍선 표시가 붙어요."),
            .init(kind: .new, module: .gallery, text: "페르소나 여러 개: 갤러리 설정 › 페르소나 관리에서 말투와 역할을 여러 개 만들어 두고 골라 씁니다. 분석 화면과 대화 중에 바로 바꿀 수 있고, 답을 길게 눌러 다른 페르소나로 다시 받을 수도 있어요."),
        ]),
        LAenaRelease(version: "1.4.11", date: "2026년 12월 6일", changes: [
            .init(kind: .fixed, module: .gallery, text: "분석함에서 그림을 열면 해당 그림에 저장된 코멘트의 탭이 선택됩니다. 저장된 결과를 볼 때 번역이 자동으로 다시 시작되던 문제를 고쳤습니다."),
        ]),
        LAenaRelease(version: "1.4.10", date: "2026년 12월 6일", changes: [
            .init(kind: .improved, module: .gallery, text: "API 직접 분석에서 Gemini 모델과 페르소나를 고를 수 있습니다. 직접 말투를 입력하거나, 설정을 바꿔 기존 그림을 다시 분석할 수 있어요."),
            .init(kind: .fixed, module: .gallery, text: "AI 코멘트의 굵게, 기울임, 제목, 목록과 LaTeX 수식을 서식에 맞춰 표시합니다."),
        ]),
        LAenaRelease(version: "1.4.9", date: "2026년 12월 6일", changes: [
            .init(kind: .new, module: .gallery, text: "API 직접 분석: 갤러리 설정에서 Gemini API 키를 등록하면 iPad가 그림을 Gemini로 바로 보내 한국어 설명을 받습니다. 대기열과 분석함에서도 쓸 수 있어요."),
        ]),
        LAenaRelease(version: "1.4.8", date: "2026년 12월 6일", changes: [
            .init(kind: .new, module: .gallery, text: "JoyReactor: 갤러리 위쪽 사이트에서 JoyReactor를 고르면 애니 그림을 추천·인기·최신 순으로 봅니다. 글 하나에 그림이 여러 장이면 한 장씩 따로 보여요."),
            .init(kind: .new, module: .gallery, text: "움짤도 봅니다: 재생 표시가 붙은 칸을 열면 받아서 소리 끈 채 반복 재생합니다. 한 번 받은 움짤은 다시 볼 때 바로 나와요. (설정 › 보기에서 지울 수 있음)"),
            .init(kind: .improved, module: .gallery, text: "JoyReactor 태그는 영어·러시아어라 검색창 자동 완성으로 찾으면 편합니다. 띄어쓰기는 _로 씁니다 (예: anime_ero). 움짤도 첫 장면으로 AI 코멘트를 받을 수 있어요."),
        ]),
        LAenaRelease(version: "1.4.7", date: "2026년 12월 6일", changes: [
            .init(kind: .new, module: .padDesk, text: "USB 유선 연결: iPad를 케이블로 Mac에 꽂으면 Wi‑Fi보다 유선을 먼저 씁니다. 보는 중에 꽂으면 유선으로 바뀌고, 빼면 Wi‑Fi로 돌아갑니다. (Mac의 LAena Host도 이 버전이어야 합니다)"),
            .init(kind: .improved, module: .padDesk, text: "Mac 목록에 케이블로 이어진 Mac이 맨 위에 케이블 표시와 함께 보이고, Mac의 LAena Host에도 유선 연결 상태가 나옵니다."),
            .init(kind: .new, module: .tiger, text: "여러 폴더 공유: Mac의 LAena Host › 사진 공유에서 폴더를 여러 개 추가할 수 있습니다. 폴더마다 하위 폴더까지 모두 공유됩니다."),
            .init(kind: .improved, module: .tiger, text: "왼쪽 목록이 공유 폴더별로 묶여 보이고 묶음마다 접고 펼 수 있습니다. 하위 폴더는 화살표로 펼쳐 바로 들어가고, 위쪽 버튼으로 한 번에 모두 접을 수 있어요."),
            .init(kind: .improved, module: .tiger, text: "폴더 화면 위쪽의 '폴더' 카드도 접어 두고 사진만 볼 수 있습니다."),
            .init(kind: .fixed, module: .discordAlt, text: "서버 채널 목록에 볼 권한이 없는 숨은 채널까지 보이던 문제를 고쳤습니다. 이제 공식 앱처럼 볼 수 있는 채널만 보입니다."),
        ]),
        LAenaRelease(version: "1.4.6", date: "2026년 12월 5일", changes: [
            .init(kind: .new, module: .discordAlt, text: "여러 계정: 왼쪽 아래 계정 버튼에서 계정을 추가하고 바꿀 수 있습니다. 한 번에 한 계정으로 접속하고, 바꾸면 그 계정으로 다시 연결합니다."),
            .init(kind: .improved, module: .discordAlt, text: "열어 둔 채팅 탭과 내 상태는 계정마다 따로 기억합니다. 로그아웃하면 그 계정만 빠지고 다른 계정으로 바뀝니다."),
            .init(kind: .fixed, module: .discordAlt, text: "채팅에 다시 들어오거나 앱으로 돌아왔을 때, 자리를 비운 사이 온 대화가 안 보이던 문제를 고쳤습니다. 들어올 때마다 최신 대화를 다시 받아 합칩니다."),
            .init(kind: .fixed, module: .discordAlt, text: "메시지 하나를 읽지 못하면 대화 전체가 비어 보이던 문제를 고쳤습니다. 불러오기에 실패하면 '다시 불러오기' 버튼이 나옵니다."),
        ]),
        LAenaRelease(version: "1.4.5", date: "2026년 12월 5일", changes: [
            .init(kind: .new, module: .gallery, text: "갤러리 잠금: 갤러리 설정 › 잠금을 켜면 갤러리에 들어갈 때 Face ID(Touch ID)를 묻고, 안 되면 기기 암호로 엽니다."),
            .init(kind: .new, module: .gallery, text: "LAena를 나가거나 다른 탭으로 옮기면 다시 잠기고, 앱 전환 화면에서도 그림을 가립니다. 잠겨 있어도 분석 대기열은 계속 돌아갑니다."),
        ]),
        LAenaRelease(version: "1.4.4", date: "2026년 12월 5일", changes: [
            .init(kind: .new, module: .gallery, text: "분석 대기열: 그림을 길게 누르거나 그림 화면에서 '대기열에 넣고 다른 그림 보기'를 누르면, 다른 그림을 보는 동안 Mac이 차례로 분석해 분석함에 저장합니다."),
            .init(kind: .new, module: .gallery, text: "위쪽 트레이 버튼에서 대기열 상태(기다림·분석 중·저장됨·실패)를 보고 빼거나 다시 시도할 수 있어요. Mac이 쉬는 중이면 기다렸다가 알아서 다시 합니다."),
        ]),
        LAenaRelease(version: "1.4.3", date: "2026년 12월 5일", changes: [
            .init(kind: .new, module: .gallery, text: "번역만: AI 코멘트에서 '번역만'을 고르면 Mac이 만든 영어 설명을 이 iPad가 그대로 한국어로 번역합니다. 외부 AI를 거치지 않아 거절이나 순화가 없고 비용도 들지 않아요."),
            .init(kind: .new, module: .gallery, text: "번역도 분석함에 그림과 함께 저장됩니다. 처음 한 번은 번역 언어(영어·한국어)를 내려받을지 묻습니다."),
        ]),
        LAenaRelease(version: "1.4.2", date: "2026년 12월 5일", changes: [
            .init(kind: .new, module: .gallery, text: "등급을 Safe · Questionable · Explicit 각각 켜고 끌 수 있습니다. 갤러리 위쪽에 바로 보입니다. (Explicit만 보기도 가능)"),
            .init(kind: .improved, module: .gallery, text: "사이트 고르기도 위쪽으로 옮겼습니다. 처음 기본값은 Safe만이라 성인 그림이 안 보였어요. Questionable·Explicit을 켜면 보입니다."),
        ]),
        LAenaRelease(version: "1.4.1", date: "2026년 12월 5일", changes: [
            .init(kind: .new, module: .gallery, text: "분석함: AI 코멘트를 받은 그림을 코멘트와 함께 이 iPad에 저장합니다. 갤러리 위쪽 '분석함'에서 인터넷이나 Mac 없이 다시 볼 수 있어요."),
            .init(kind: .new, module: .gallery, text: "코멘트를 받으면 자동으로 저장하고(끌 수 있음), 페르소나마다 코멘트를 따로 보관합니다. 원본 화질 저장도 고를 수 있어요."),
            .init(kind: .new, module: .gallery, text: "분석함에 있는 그림은 목록에 보라색 표시가 붙고, 길게 누르거나 그림 화면의 휴지통으로 지울 수 있습니다."),
        ]),
        LAenaRelease(version: "1.4", date: "2026년 12월 5일", changes: [
            .init(kind: .new, module: .gallery, text: "일러스트 갤러리를 추가했습니다. yande.re·Konachan·Danbooru 그림을 추천·인기·최신 순으로 봅니다."),
            .init(kind: .new, module: .gallery, text: "♥를 누르면 그 그림의 태그·작가가 취향 점수에 쌓이고, 추천 탭이 점수 높은 태그로 그림을 찾아 순위를 매깁니다. '별로예요'는 숨기고 점수를 내립니다."),
            .init(kind: .new, module: .gallery, text: "태그 검색과 자동 완성, 태그를 눌러 바로 검색, 등급(안전만·수위 조금·전부) 고르기, 수위 있는 그림 흐리게."),
            .init(kind: .new, module: .gallery, text: "AI 코멘트: Mac의 LAena Host가 로컬 모델(조이캡션)로 그림을 설명하고, Gemini·Grok이 페르소나 말투의 한국어로 다듬습니다. 한 번 만든 코멘트는 바로 다시 보여 줍니다."),
        ]),
        LAenaRelease(version: "1.3", date: "2026년 12월 5일", changes: [
            .init(kind: .new, module: .discordAlt, text: "답장: 메시지를 길게 눌러 답장하고, 답장한 원래 메시지를 위에 보여 줍니다. 누르면 그 메시지로 이동합니다."),
            .init(kind: .new, module: .discordAlt, text: "메시지를 길게 누르면 반응 달기·답장·복사·수정·삭제를 할 수 있습니다."),
            .init(kind: .new, module: .discordAlt, text: "반응(리액션)을 보고 눌러서 달거나 뗄 수 있습니다. 서버 커스텀 이모지도 고를 수 있어요."),
            .init(kind: .new, module: .discordAlt, text: "커스텀 이모지가 글자 대신 그림으로 보이고, 이모지만 보낸 메시지는 크게 보입니다. GIF·움직이는 프사·Tenor GIF도 움직입니다."),
            .init(kind: .new, module: .discordAlt, text: "이미지를 누르면 전체 화면으로 크게 보고, 확대하고, 사진 앱에 저장하거나 공유할 수 있습니다."),
            .init(kind: .new, module: .discordAlt, text: "\"OO님이 입력 중…\"이 보입니다."),
            .init(kind: .new, module: .discordAlt, text: "안 읽은 서버·채널·DM은 굵게, 멘션은 빨간 숫자로 표시합니다. LAena 탭에도 멘션 수가 뜹니다."),
            .init(kind: .new, module: .discordAlt, text: "나를 부르거나 DM이 오면 알림을 보냅니다. 누르면 그 채팅이 열립니다. (LAena가 켜져 있을 때만)"),
            .init(kind: .new, module: .discordAlt, text: "왼쪽 아래 내 프로필을 눌러 상태(온라인·자리 비움·방해 금지·오프라인 표시)와 사용자 지정 상태를 바꿀 수 있습니다."),
            .init(kind: .improved, module: .discordAlt, text: "이미지를 한 번 받으면 기억해 두어 스크롤이 더 부드럽습니다."),
        ]),
        LAenaRelease(version: "1.2", date: "2026년 12월 5일", changes: [
            .init(kind: .new, module: nil, text: "업데이트하면 무엇이 달라졌는지 이 화면에서 볼 수 있습니다. 설정 › 새로운 기능에서도 다시 볼 수 있어요."),
            .init(kind: .new, module: .discordAlt, text: "사진·동영상·파일을 보낼 수 있습니다. 입력창 왼쪽 ＋ 버튼을 누르세요. (파일당 10MB, 한 번에 10개)"),
            .init(kind: .new, module: .discordAlt, text: "열어 본 채팅이 위쪽에 탭으로 남습니다. 탭을 눌러 오가고, ✕로 닫습니다. (⌘W로 지금 탭 닫기)"),
            .init(kind: .new, module: .discordAlt, text: "오른쪽 위 확대 버튼으로 서버·채널 목록과 탭 막대를 숨기고 채팅만 크게 볼 수 있습니다. (⇧⌘F)"),
            .init(kind: .fixed, module: .discordAlt, text: "친구와 다른 사람의 프로필 사진·서버 아이콘·배너가 안 보이던 문제를 고쳤습니다."),
        ]),
        LAenaRelease(version: "1.1", date: "2026년 12월 5일", changes: [
            .init(kind: .new, module: .discordAlt, text: "디스코드 부계정 앱을 추가했습니다. 공식 앱에는 본계정, 여기에는 부계정으로 동시에 로그인해 둡니다."),
            .init(kind: .new, module: .discordAlt, text: "서버(아이콘·배너)·채널, DM, 친구(온라인·전체·대기 중·차단), 프로필, 실시간 채팅을 지원합니다."),
        ]),
        LAenaRelease(version: "1.0", date: "2026년 12월 4일", changes: [
            .init(kind: .new, module: nil, text: "PadDesk와 Tiger를 LAena 하나로 합쳤습니다. 설치 자리를 하나만 씁니다."),
            .init(kind: .new, module: nil, text: "새 독수리 로고와 미니멀 + Liquid Glass 디자인."),
            .init(kind: .new, module: nil, text: "Mac에서는 LAena Host 하나로 원격 화면과 사진 공유를 모두 씁니다."),
        ]),
    ]

    static var currentVersion: String {
        let bundleVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        if let latest = releases.first?.version, latest.hasPrefix(bundleVersion + ".") { return latest }
        return bundleVersion
    }

    /// 마지막으로 "새로운 기능"을 본 버전
    static let seenKey = "laena.changelogSeenVersion"

    /// 이번 버전의 변경 기록이 있고 아직 안 봤으면 보여 줌
    static func shouldShow(seen: String) -> Bool {
        seen != currentVersion && releases.contains { $0.version == currentVersion }
    }
}

/// 새로운 기능 화면
struct LAenaWhatsNewView: View {
    /// 업데이트 직후 자동으로 띄운 경우 (닫기 버튼과 큰 제목)
    var asSheet = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let list = List {
            ForEach(LAenaChangelog.releases) { release in
                Section {
                    ForEach(release.changes) { change in
                        row(change)
                    }
                } header: {
                    HStack(alignment: .firstTextBaseline) {
                        Text("버전 \(release.version)")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        if release.version == LAenaChangelog.currentVersion {
                            Text("지금 버전")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                        }
                        Spacer()
                        Text(release.date).font(.caption)
                    }
                    .textCase(nil)
                }
            }
        }
        .navigationTitle("새로운 기능")

        if asSheet {
            NavigationStack {
                list
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("확인") { dismiss() }
                        }
                    }
            }
        } else {
            list
        }
    }

    private func row(_ change: LAenaRelease.Change) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if let module = change.module {
                    ModuleIcon(module: module, size: 28)
                } else {
                    LAenaMark(height: 18)
                        .frame(width: 28, height: 28)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    badge(change.kind)
                    Text(change.module?.name ?? "LAena")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(change.text)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }

    private func badge(_ kind: LAenaRelease.Change.Kind) -> some View {
        let (text, color): (String, Color) = switch kind {
        case .new: ("새 기능", .blue)
        case .improved: ("개선", .purple)
        case .fixed: ("고침", .green)
        }
        return Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }
}
