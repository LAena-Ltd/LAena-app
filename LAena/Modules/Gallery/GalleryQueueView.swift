import SwiftUI

/// 분석 대기열 목록
struct GalleryQueueView: View {
    @Environment(GalleryQueue.self) private var queue
    @Environment(GalleryCaptionClient.self) private var caption
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if queue.jobs.isEmpty {
                    ContentUnavailableView {
                        Label("대기열이 비었어요", systemImage: "tray")
                    } description: {
                        Text("그림을 길게 누르거나 그림 화면에서 '대기열에 넣기'를 누르면, 차례로 분석해 분석함에 저장합니다.")
                    }
                } else {
                    Section {
                        ForEach(queue.jobs) { job in
                            row(job)
                                .swipeActions {
                                    Button(job.isActive ? "빼기" : "지우기", role: .destructive) {
                                        queue.remove(job.id)
                                    }
                                }
                        }
                    } footer: {
                        Text("끝난 그림은 위쪽 '분석함'에서 볼 수 있어요. Mac이 쉬는 중이면 기다렸다가 알아서 다시 시도합니다.")
                    }
                }
            }
            .navigationTitle("분석 대기열")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("끝난 것 지우기") { queue.clearFinished() }
                        .disabled(!queue.jobs.contains { !$0.isActive })
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("완료") { dismiss() }
                }
            }
        }
    }

    private func row(_ job: GalleryQueue.Job) -> some View {
        HStack(spacing: 12) {
            GalleryRemoteImage(url: job.post.previewURL)
                .frame(width: 48, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text("\(job.post.source.title) #\(job.post.postID)")
                    .font(.subheadline.weight(.medium))
                Text(kindText(job))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                stateView(job)
                    .font(.caption)
            }
            Spacer()
            if case .failed = job.state {
                Button("다시") { queue.retry(job.id) }
                    .buttonStyle(.bordered)
            }
        }
    }

    private func kindText(_ job: GalleryQueue.Job) -> String {
        switch job.kind {
        case .translate:
            return "번역만"
        case .direct(let options):
            return "\(options.model.title) · \(options.persona.title)"
        case .persona(let id):
            let name = caption.personas.first { $0.id == id }?.name ?? id
            return "페르소나 · \(name)"
        }
    }

    @ViewBuilder
    private func stateView(_ job: GalleryQueue.Job) -> some View {
        switch job.state {
        case .waiting:
            Label("기다리는 중", systemImage: "clock")
                .foregroundStyle(.secondary)
        case .working:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(job.isDirect ? "Gemini가 분석하는 중…" : "Mac이 분석하는 중…")
            }
            .foregroundStyle(LAenaModule.gallery.color)
        case .resting(let until):
            Label {
                Text("Mac이 쉬는 중 · \(until, style: .relative) 뒤 다시")
            } icon: {
                Image(systemName: "moon.zzz")
            }
            .foregroundStyle(.orange)
        case .done:
            Label("분석함에 저장됨", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
                .lineLimit(3)
        }
    }
}
