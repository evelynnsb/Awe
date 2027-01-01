// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import AweCore
import CoreTransferable
import PhotosUI
import UniformTypeIdentifiers
import SwiftUI

/// 评论和私信共用的输入条：图片、文字、表情、发送
struct Composer: View {
    let placeholder: String
    let draft: Draft
    var isSending = false
    /// 已经选好、等着一起发出去的图
    var attachment: Data?
    var removeAttachment: () -> Void = {}
    /// 选好图片，已转成 JPEG
    var onPhoto: ((Data) -> Void)?
    /// 选好视频（mp4 数据），给了就允许在相册里选视频
    var onVideo: ((Data, Data?) -> Void)?
    /// 录好的语音（m4a 数据），给了就显示麦克风按钮，按住录、松开发
    var onVoice: ((Data, Double) -> Void)?
    /// 能不能 @ 人：按 @ 键或自己打 @，列出关注的人
    var mentions = false
    /// 关注的人拿不到时，拿这些人顶上（评论区里说过话的）
    var others: [Author] = []
    /// 键盘没出来时离底边多远
    var bottom: CGFloat = 8
    /// 打开相册或表情之前问一声，没登录就拦下
    var allows: () -> Bool = { true }
    let send: () -> Void

    @State private var showsEmoticons = false
    @State private var picking = false
    /// 空的是还没拉
    @State private var friends: [Author]?
    @State private var picked: PhotosPickerItem?
    @State private var recorder: AVAudioRecorder?
    @State private var recordURL: URL?
    @State private var recording = false
    @State private var recordStart: Date?
    @State private var cancelRecord = false

    private var canSend: Bool { attachment != nil || !draft.trimmed.isEmpty }

    var body: some View {
        VStack(spacing: 8) {
            if recording {
                HStack(spacing: 12) {
                    Circle().fill(.red).frame(width: 10, height: 10)
                    TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                        Text(String(format: "%.1f″", recordStart.map { Date.now.timeIntervalSince($0) } ?? 0))
                            .font(.headline.monospacedDigit())
                    }
                    Text(cancelRecord ? "松开取消" : "松开发送 · 上滑取消")
                        .foregroundStyle(cancelRecord ? .red : .secondary)
                }
                .padding(.horizontal, 18).padding(.vertical, 12)
                .glassEffect(.regular, in: .capsule)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if draft.mention != nil, mentions, friends == nil || !suggested.isEmpty { people.transition(.move(edge: .bottom).combined(with: .opacity)) }
            if let attachment, let image = UIImage(data: attachment) {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: 72, height: 72).clipShape(.rect(cornerRadius: 14))
                    .overlay(alignment: .topTrailing) {
                        Button("移除图片", systemImage: "xmark", action: removeAttachment)
                            .labelStyle(.iconOnly).font(.caption2.bold()).buttonStyle(.plain).foregroundStyle(.white)
                            .frame(width: 22, height: 22).background(.black.opacity(0.6), in: .circle).padding(4)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            GlassEffectContainer {
                HStack(alignment: .bottom, spacing: 8) {
                    if onPhoto != nil {
                        Button("图片", systemImage: "photo") { if allows() { picking = true } }
                            .labelStyle(.iconOnly).font(.system(size: 17, weight: .medium)).buttonStyle(.plain)
                            .frame(width: 44, height: 44).contentShape(.circle)
                            .glassEffect(.regular, in: .circle)
                    }
                    HStack(alignment: .bottom, spacing: 0) {
                        EmoticonField(draft: draft, placeholder: placeholder) { if canSend, !isSending { send() } }
                            .padding(.leading, 16).padding(.vertical, 11)
                        if mentions {
                            Button("提到某人", systemImage: "at") { if allows() { draft.focus(); if draft.mention == nil { draft.insert("@") } } }
                                .labelStyle(.iconOnly).font(.system(size: 18)).foregroundStyle(.secondary).buttonStyle(.plain)
                                .frame(width: 36, height: 44).contentShape(.rect)
                        }
                        Button(showsEmoticons ? "键盘" : "表情", systemImage: showsEmoticons ? "keyboard" : "face.smiling") { toggleEmoticons() }
                            .labelStyle(.iconOnly).font(.system(size: 19)).foregroundStyle(.secondary).buttonStyle(.plain)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 44, height: 44).contentShape(.rect)
                    }
                    .frame(minHeight: 44)
                    .glassEffect(.regular, in: .rect(cornerRadius: 22))
                    if onVoice != nil, !canSend {
                        Image(systemName: recording ? "mic.fill" : "mic")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(recording ? .red : .primary)
                            .frame(width: 44, height: 44).contentShape(.circle)
                            .glassEffect(.regular, in: .circle)
                            .gesture(DragGesture(minimumDistance: 0)
                                .onChanged { v in if !recording { startRecording() }; cancelRecord = v.translation.height < -60 }
                                .onEnded { _ in stopRecording() })
                            .accessibilityLabel("按住说话")
                    }
                    if canSend {
                        Button(action: send) {
                            Group { if isSending { ProgressView() } else { Image(systemName: "arrow.up").fontWeight(.semibold).foregroundStyle(.page) } }
                                .frame(width: 30, height: 30)
                        }
                        .buttonStyle(.glassProminent).buttonBorderShape(.circle)
                        .disabled(isSending)
                        .accessibilityLabel("发送")
                        .transition(.scale.combined(with: .opacity))
                    }
                }
            }
            if showsEmoticons { EmoticonGrid { draft.insert($0) } delete: { draft.deleteBackward() }.transition(.move(edge: .bottom).combined(with: .opacity))
                // 翻表情翻到顶再往下拉，别把整个面板关掉
                .interactiveDismissDisabled() }
        }
        .avoidsCamera()
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, draft.isFocused ? 8 : bottom)
        .animation(.snappy(duration: 0.22), value: canSend)
        .animation(.smooth(duration: 0.28), value: showsEmoticons)
        .animation(.smooth(duration: 0.22), value: suggested.map(\.id))
        .task(id: draft.mention != nil) { if mentions, draft.mention != nil, friends?.isEmpty != false { friends = await AweClient.shared.friends() } }
        .onChange(of: draft.isFocused) { _, on in if on { showsEmoticons = false } }
        .photosPicker(isPresented: $picking, selection: $picked, matching: onVideo != nil ? .any(of: [.images, .videos]) : .images)
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            Task {
                if onVideo != nil, item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                    if let movie = try? await item.loadTransferable(type: PickedMovie.self),
                       let data = try? Data(contentsOf: movie.url) {
                        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: movie.url))
                        gen.appliesPreferredTrackTransform = true
                        let cover = (try? await gen.image(at: .zero).image).flatMap { UIImage(cgImage: $0).jpegData(compressionQuality: 0.8) }
                        onVideo?(data, cover)
                    }
                    return
                }
                guard let raw = try? await item.loadTransferable(type: Data.self) else { return }
                let data = await Task.detached { ImageStore.jpeg(raw) }.value
                if let data { onPhoto?(data) }
            }
        }
    }

    private var suggested: [Author] {
        guard mentions, let q = draft.mention else { return [] }
        let all = friends.flatMap { $0.isEmpty ? others : $0 } ?? []
        return q.isEmpty ? all : all.filter { $0.name.localizedStandardContains(q) }
    }

    private var people: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 14) {
                if friends == nil { ProgressView().frame(height: 62).padding(.horizontal, 8) }
                ForEach(suggested) { f in
                    Button { draft.complete(mention: f.name) } label: {
                        VStack(spacing: 5) {
                            Avatar(url: f.avatar, size: 44)
                            Text(f.name).font(.caption2).lineLimit(1).frame(width: 56)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .scrollIndicators(.hidden)
        .clipShape(.rect(cornerRadius: 24))
        .background(.page.opacity(0.4), in: .rect(cornerRadius: 24))
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }

    private func startRecording() {
        guard allows() else { return }
        AVAudioApplication.requestRecordPermission { granted in
            guard granted else { return }
            DispatchQueue.main.async {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
                let settings: [String: Any] = [AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue]
                do {
                    try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default)
                    try AVAudioSession.sharedInstance().setActive(true)
                    recorder = try AVAudioRecorder(url: url, settings: settings)
                    recordURL = url
                    recording = recorder?.record() == true
                    recordStart = .now; cancelRecord = false
                } catch { recording = false }
            }
        }
    }

    private func stopRecording() {
        guard recording else { return }
        recording = false
        let duration = recorder?.currentTime ?? 0
        recorder?.stop()
        recorder = nil
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        guard !cancelRecord, duration >= 0.5, let url = recordURL, let data = try? Data(contentsOf: url) else { return }
        onVoice?(data, duration)
    }

    private func toggleEmoticons() {
        guard allows() else { return }
        if showsEmoticons { showsEmoticons = false; draft.focus() } else { draft.blur(); showsEmoticons = true }
    }
}

struct EmoticonGrid: View {
    let insert: (String) -> Void
    let delete: () -> Void
    var body: some View {
        let items = Emoticons.shared.items
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 4)], spacing: 6) {
                ForEach(items) { e in
                    Button { insert(e.code) } label: { EmoticonImage(url: e.url).frame(width: 32, height: 32).frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(e.code)
                }
            }
            .padding(.bottom, 52)
        }
        .scrollIndicators(.hidden)
        .contentMargins(.horizontal, 8).contentMargins(.top, 10)
        .frame(height: 246)
        .overlay { if items.isEmpty { ProgressView() } }
        .overlay(alignment: .bottomTrailing) {
            Button("删除", systemImage: "delete.left", action: delete)
                .labelStyle(.iconOnly).buttonStyle(.glass).buttonBorderShape(.capsule).buttonRepeatBehavior(.enabled)
                .padding(10)
        }
        .clipShape(.rect(cornerRadius: 28))
        .background(.page.opacity(0.4), in: .rect(cornerRadius: 28))
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .onAppear { Emoticons.shared.loadIfNeeded() }
    }
}

/// 表情是透明底的小图，不垫灰底
private struct EmoticonImage: View {
    let url: URL
    @State private var image: UIImage?
    var body: some View {
        Group { if let i = image ?? ImageStore.shared.cached(url, pixels: 96) { Image(uiImage: i).resizable().scaledToFit() } else { Color.clear } }
            .task(id: url) { image = await ImageStore.shared.image(url, pixels: 96) }
    }
}


/// 相册里选的视频文件
private struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedMovie(url: copy)
        }
    }
}
