// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import AVKit
import AweCore
import SwiftUI

/// 一段聊天。自己的话是白底黑字，对方的是浅灰
struct ChatScreen: View {
    @State private var chat: Chat
    @State private var draft = Draft()
    @State private var picture: Picture?
    @State private var clipURL: URL?
    @State private var voicePlayer: AVAudioPlayer?
    @State private var playingVoice: String?
    @State private var voiceProgress: Double = 0
    @State private var voiceTimer: Timer?
    @Environment(AweClient.self) private var client
    @Environment(Router.self) private var router
    @State private var tries = 0

    private struct Picture: Identifiable { let id: String; let url: URL?; let key: String; let data: Data? }

    init(_ c: Conversation) { _chat = State(initialValue: Chat(c)) }

    var body: some View {
        let list = chat.messages
        ScrollView {
            LazyVStack(spacing: 0) {
                if chat.hasMore {
                    if chat.olderLoadFailed {
                        Button("加载历史消息失败，点击重试") { Task { await chat.loadOlder() } }
                            .font(.footnote).padding(16)
                    } else {
                        ProgressView().padding(16).onAppear { Task { await chat.loadOlder() } }
                    }
                }
                ForEach(Array(list.enumerated()), id: \.element.id) { i, m in
                    let before = i > 0 ? list[i - 1] : nil
                    let breaks = before.map { m.date.timeIntervalSince($0.date) > 300 } ?? true
                    if breaks { Text(m.date.moment).font(.caption).foregroundStyle(.secondary).padding(.top, i == 0 ? 8 : 20).padding(.bottom, 10) }
                    // 同一个人连着说的挨在一起
                    let follows = !breaks && before?.isMine == m.isMine && before?.sender == m.sender && before?.isSystem == false
                    row(m, showsSender: chat.conversation.isGroup && !m.isMine && !follows, leads: !follows)
                        .padding(.top, breaks ? 0 : follows ? 3 : 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 8)
            .animation(.smooth(duration: 0.28), value: list.last?.id)
        }
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        .scrollDismissesKeyboard(.interactively)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .overlay {
            if list.isEmpty {
                if let e = chat.error {
                    ContentUnavailableView { Label("无法加载", systemImage: "wifi.exclamationmark") } description: { Text(e) } actions: {
                        Button(chat.needsLogin ? "登录" : "重试") { if chat.needsLogin { router.showsLogin = true } else { tries += 1 } }.buttonStyle(.glass)
                    }
                }
                else if chat.isLoading { ProgressView() }
            }
        }
        .safeAreaBar(edge: .bottom) {
            Composer(placeholder: "发消息", draft: draft, onPhoto: { data in
                guard Features.sendingEnabled else { router.say(Features.sendingNote); return }
                chat.send(image: data)
            }, onVideo: { data, cover in
                guard Features.sendingEnabled else { router.say(Features.sendingNote); return }
                chat.send(video: data, cover: cover)
            }, onVoice: { data, duration in
                guard Features.sendingEnabled else { router.say(Features.sendingNote); return }
                chat.send(voice: data, duration: duration)
            }) {
                guard Features.sendingEnabled else { router.say(Features.sendingNote); return }
                chat.send(draft.text)
                draft.clear()
            }
        }
        .navigationTitle(chat.conversation.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // 名字旁边带着火花，和列表里一样
            ToolbarItem(placement: .title) {
                HStack(spacing: 6) {
                    Text(chat.conversation.name).font(.headline).lineLimit(1)
                    if let s = chat.conversation.streak { StreakBadge(streak: s) }
                }
            }
            if let peer = chat.conversation.peer {
                ToolbarItem(placement: .topBarTrailing) { Button("主页", systemImage: "person") { router.open(.author(peer)) } }
            }
        }
        .onChange(of: draft.isFocused) { _, on in if on { chat.composeBegan() } }
        .task(id: "\(tries)|\(client.generation)") { await chat.run() }
        .fullScreenCover(item: $picture) { PictureViewer(url: $0.url, key: $0.key, data: $0.data) }
        .fullScreenCover(isPresented: Binding(get: { clipURL != nil }, set: { if !$0 { clipURL = nil } })) {
            if let clipURL { ClipPlayer(url: clipURL) { self.clipURL = nil } }
        }
    }

    @ViewBuilder private func row(_ m: ChatMessage, showsSender: Bool, leads: Bool) -> some View {
        if case .system(let text) = m.body {
            Text(text).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.vertical, 6).padding(.horizontal, 24)
        } else {
            HStack(alignment: .bottom, spacing: 8) {
                if m.isMine { Spacer(minLength: 56); status(m) }
                // 对方的消息带头像；同一个人连着说，只有第一条有，后面留空位对齐
                else { avatar(m, show: leads) }
                VStack(alignment: .leading, spacing: 3) {
                    if showsSender, let s = m.sender { Text(s.name).font(.caption).foregroundStyle(.secondary).padding(.leading, 2) }
                    bubble(m)
                        .contextMenu {
                            if case .text(let t) = m.body { Button("拷贝", systemImage: "doc.on.doc") { UIPasteboard.general.string = t } }
                            Button("删除", systemImage: "trash", role: .destructive) {
                                Task { do { try await chat.delete(m) } catch { router.handle(error) } }
                            }
                        }
                }
                if !m.isMine { Spacer(minLength: 56) }
            }
        }
    }

    /// 对方头像，36pt。成组时只有第一条画，后面留等宽空位让气泡对齐。点开进主页
    @ViewBuilder private func avatar(_ m: ChatMessage, show: Bool) -> some View {
        if show {
            Button {
                if let peer = m.sender ?? chat.conversation.peer { router.open(.author(peer)) }
            } label: {
                RemoteImage(url: m.sender?.avatar ?? chat.conversation.avatar, pixels: 108)
                    .frame(width: 36, height: 36).clipShape(.circle)
                    .overlay { Circle().strokeBorder(.primary.opacity(0.08), lineWidth: 0.5) }
            }
            .buttonStyle(.plain)
        } else {
            Color.clear.frame(width: 36, height: 36)
        }
    }

    @ViewBuilder private func status(_ m: ChatMessage) -> some View {
        switch m.state {
        case .sending: ProgressView().controlSize(.small).padding(.bottom, 10)
        case .failed:
            Button("重新发送", systemImage: "exclamationmark.circle.fill") { if Features.sendingEnabled { chat.retry(m) } else { router.say(Features.sendingNote) } }
                .labelStyle(.iconOnly).foregroundStyle(.red).buttonStyle(.plain).frame(width: 32, height: 40)
        case .unconfirmed: Text("未确认").font(.caption2).foregroundStyle(.secondary).padding(.bottom, 12)
        case .sent: EmptyView()
        }
    }

    @ViewBuilder private func bubble(_ m: ChatMessage) -> some View {
        switch m.body {
        case .text(let t): words(t, m.isMine)
        case .unsupported(let code, let keys): words("暂不支持显示这条消息（类型 \(code)）\n\(keys)", m.isMine).opacity(0.6)
        case .system: EmptyView()
        case .sticker(let url, let aspect):
            RemoteImage(url: url, pixels: 400).frame(width: 110 * min(aspect, 1.4), height: 110).clipShape(.rect(cornerRadius: 14))
        case .image(let url, let key, let aspect):
            let w = aspect >= 1 ? 220 : max(220 * aspect, 110), h = min(w / aspect, 280)
            let mine = chat.localImage(m)
            Button { picture = Picture(id: m.id, url: url, key: key, data: mine) } label: {
                Group {
                    if let mine, let i = UIImage(data: mine) { Image(uiImage: i).resizable().scaledToFill() } else { RemoteImage(url: url, pixels: 800, key: key) }
                }
                .frame(width: w, height: h).clipShape(.rect(cornerRadius: 20)).contentShape(.rect(cornerRadius: 20))
            }
            .buttonStyle(.plain)
        case .clip(let urls, let keys, let cover, let aspect, let duration):
            let w: CGFloat = aspect > 1 ? 230 : 180
            Button { Task { clipURL = await Self.localVideo(urls, keys: keys) } } label: {
                Group {
                    if let mine = chat.localImage(m), let i = UIImage(data: mine) { Image(uiImage: i).resizable().scaledToFill() }
                    else { RemoteImage(url: cover, pixels: 700, key: keys.first ?? "") }
                }
                    .frame(width: w, height: min(w / min(max(aspect, 0.4), 2), 320))
                    .overlay {
                        Image(systemName: "play.circle.fill").font(.system(size: 44)).foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.4), radius: 6)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if duration > 0 { Text(Self.clock(duration)).font(.caption2).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(.black.opacity(0.45), in: .capsule).padding(8) }
                    }
                    .clipShape(.rect(cornerRadius: 20))
            }
            .buttonStyle(.plain)
        case .voice(let url, let key, let duration, let text):
            // 小胶囊：宽按时长在屏幕 20%~45% 之间，我蓝底白图形，对方灰底黑图形
            let screenW = UIScreen.main.bounds.width
            let steps = min(max(Int(duration / 5), 0), 12)
            let frac = 0.40 + Double(steps) / 12 * 0.30
            let width = screenW * frac
            let bars = max(Int((width - 96) / 6), 4)
            let heights: [CGFloat] = [7, 13, 18, 10, 15, 20, 11, 16, 8, 14, 19, 10, 15, 8, 13, 18, 9, 14, 20, 12, 17, 8, 13, 18, 10, 15, 11, 16]
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Button { Task { await toggleVoice(m.id, url: url, key: key) } } label: {
                        Image(systemName: playingVoice == m.id && voicePlayer?.isPlaying == true ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 24))
                            .foregroundStyle(m.isMine ? .white : .black)
                    }
                    .buttonStyle(.plain)
                    HStack(alignment: .center, spacing: 3) {
                        ForEach(0..<bars, id: \.self) { i in
                            Capsule()
                                .fill((m.isMine ? Color.white : Color.black)
                                    .opacity(playingVoice == m.id && Double(i) / Double(bars) <= voiceProgress ? 1 : 0.4))
                                .frame(width: 3, height: heights[i % heights.count])
                        }
                    }
                    .contentShape(.rect)
                    .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                        let w = CGFloat(bars) * 6
                        let f = min(max(v.location.x / w, 0), 1)
                        Task { await seekVoice(m.id, url: url, key: key, fraction: f) }
                    })
                    Spacer(minLength: 0)
                    Text(duration > 0 ? "\(Int(duration.rounded()))″" : "").font(.footnote)
                        .foregroundStyle(m.isMine ? .white : .black)
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .frame(width: width)
                .background(m.isMine ? Color.blue : Color.primary.opacity(0.1), in: .capsule)
                if !text.isEmpty { Text(text).font(.footnote).foregroundStyle(.secondary).padding(.leading, 6) }
            }
        case .post(let id, let cover, let title, let author, let aspect):
            let w: CGFloat = aspect > 1 ? 230 : 160
            Button { if !id.isEmpty { router.open(.post(id)) } } label: {
                VStack(alignment: .leading, spacing: 6) {
                    RemoteImage(url: cover, pixels: 700)
                        .frame(width: w, height: min(w / min(max(aspect, 0.5625), 2), 250))
                        .overlay { Image(systemName: "play.fill").font(.title2).foregroundStyle(.white).shadow(color: .black.opacity(0.4), radius: 6) }
                        .clipShape(.rect(cornerRadius: 20))
                    if !title.isEmpty { Text(title).font(.footnote).foregroundStyle(.secondary).lineLimit(2).padding(.horizontal, 6).frame(width: w, alignment: .leading) }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(author)的作品：\(title)")
        }
    }

    private static func clock(_ d: Double) -> String { String(format: "%d:%02d", Int(d) / 60, Int(d) % 60) }

    /// 视频地址和密钥都可能有多个，逐个试，认准 mp4 头
    private static func localVideo(_ urls: [URL], keys: [String]) async -> URL? {
        for url in urls {
            guard let (data, _) = try? await URLSession.shared.data(from: url), data.count > 1000 else { continue }
            var candidates = [data]
            for k in keys { if let d = ImageStore.decrypt(data, k) { candidates.append(d) } }
            for d in candidates where d.count > 8 && String(decoding: d[4..<8], as: UTF8.self) == "ftyp" {
                let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
                try? d.write(to: file)
                return file
            }
        }
        return nil
    }

    /// 下载私信媒体（可能加密）到临时文件再播
    private static func localFile(_ url: URL?, key: String, ext: String) async -> URL? {
        guard let url else { return nil }
        guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        let plain = key.isEmpty ? data : (ImageStore.decrypt(data, key) ?? data)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
        try? plain.write(to: file)
        return file
    }

    private func toggleVoice(_ id: String, url: URL?, key: String) async {
        if playingVoice == id {
            if voicePlayer?.isPlaying == true { voicePlayer?.pause() } else { voicePlayer?.play() }
            return
        }
        guard await loadVoice(id, url: url, key: key) else { return }
        voicePlayer?.play()
    }

    private func loadVoice(_ id: String, url: URL?, key: String) async -> Bool {
        guard let file = await Self.localFile(url, key: key, ext: "m4a") else { return false }
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        voicePlayer = try? AVAudioPlayer(contentsOf: file)
        playingVoice = id
        voiceProgress = 0
        voiceTimer?.invalidate()
        voiceTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            Task { @MainActor in
                guard let p = voicePlayer, p.duration > 0 else { return }
                voiceProgress = p.currentTime / p.duration
                if !p.isPlaying, p.currentTime >= p.duration - 0.1 { playingVoice = nil; voiceProgress = 0; voiceTimer?.invalidate() }
            }
        }
        return voicePlayer != nil
    }

    private func seekVoice(_ id: String, url: URL?, key: String, fraction: Double) async {
        if playingVoice != id { guard await loadVoice(id, url: url, key: key) else { return } }
        guard let p = voicePlayer else { return }
        p.currentTime = fraction * p.duration
        voiceProgress = fraction
        if !p.isPlaying { p.play() }
    }

    private func words(_ t: String, _ mine: Bool) -> some View {
        RichText(t, size: 21).font(.body)
            .foregroundStyle(mine ? .page : .primary)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(mine ? .ink : .primary.opacity(0.08), in: .rect(cornerRadius: 20, style: .continuous))
    }
}

private extension ChatMessage {
    var isSystem: Bool { if case .system = body { true } else { false } }
}

extension Date {
    /// 聊天里的时间：今天只写几点，昨天、今年、往年各写一档
    var moment: String {
        let c = Calendar.current, time = formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute())
        if c.isDateInToday(self) { return time }
        if c.isDateInYesterday(self) { return "昨天 \(time)" }
        let d = c.dateComponents([.year, .month, .day], from: self)
        let day = "\(d.month ?? 1)月\(d.day ?? 1)日 \(time)"
        return d.year == c.component(.year, from: .now) ? day : "\(d.year ?? 0)年\(day)"
    }
}


/// 私信视频全屏播放：可暂停、拖进度
private struct ClipPlayer: View {
    let url: URL
    let close: () -> Void
    @State private var player: AVPlayer?
    @State private var playing = true
    @State private var progress: Double = 0
    @State private var total: Double = 0
    @State private var observer: Any?

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            if let player { VideoPlayer(player: player).ignoresSafeArea() }
            Button { close() } label: {
                Image(systemName: "xmark.circle.fill").font(.title).foregroundStyle(.white.opacity(0.85))
            }
            .padding(.top, 54).padding(.leading, 16)
            VStack {
                Spacer()
                HStack(spacing: 12) {
                    Button {
                        if playing { player?.pause() } else { player?.play() }
                        playing.toggle()
                    } label: {
                        Image(systemName: playing ? "pause.fill" : "play.fill").font(.title3).foregroundStyle(.white)
                    }
                    Text(clock(progress * total)).font(.caption).foregroundStyle(.white).monospacedDigit()
                    Slider(value: Binding(get: { progress }, set: { v in
                        progress = v
                        if total > 0 { player?.seek(to: CMTime(seconds: v * total, preferredTimescale: 600)) }
                    }), in: 0...1).tint(.white)
                    Text(clock(total)).font(.caption).foregroundStyle(.white).monospacedDigit()
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(.black.opacity(0.45), in: .rect(cornerRadius: 18))
                .padding(.horizontal, 12).padding(.bottom, 28)
            }
        }
        .onAppear {
            let p = AVPlayer(url: url); player = p; p.play()
            observer = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { t in
                Task { @MainActor in
                    if let d = p.currentItem?.duration.seconds, d.isFinite, d > 0 { total = d; progress = t.seconds / d }
                }
            }
        }
        .onDisappear { player?.pause(); if let observer { player?.removeTimeObserver(observer) } }
    }

    private func clock(_ d: Double) -> String { String(format: "%d:%02d", Int(d) / 60, Int(d) % 60) }
}
