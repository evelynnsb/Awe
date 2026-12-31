// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import MediaPlayer
import UIKit

/// 锁屏、控制中心、灵动岛和耳机上的那一套：标题、封面、进度，上一条下一条
@MainActor
final class NowPlaying {
    private var tokens: [(MPRemoteCommand, Any)] = []
    private var shown: (id: String, isPaused: Bool, rate: Float, duration: Double, time: Double, at: Date)?
    private var art: (id: String, image: MPMediaItemArtwork)?
    private var loading: Task<Void, Never>?

    func bind(_ listener: Listener) {
        unbind()
        let c = MPRemoteCommandCenter.shared()
        on(c.playCommand) { [weak listener] _ in listener?.setPlaying(true) }
        on(c.pauseCommand) { [weak listener] _ in listener?.setPlaying(false) }
        on(c.togglePlayPauseCommand) { [weak listener] _ in listener?.toggle() }
        on(c.nextTrackCommand) { [weak listener] _ in Task { await listener?.step(1) } }
        on(c.previousTrackCommand) { [weak listener] _ in Task { await listener?.step(-1) } }
        on(c.changePlaybackPositionCommand) { [weak listener] at in if let at { listener?.seek(at) } }
        update(listener)
    }

    // MARK: 刷视频后台播放时也调出原生控制器
    private weak var feed: FeedModel?
    private var feedStep: ((Int) -> Void)?
    private var feedWatch: Task<Void, Never>?

    func bindFeed(_ model: FeedModel, step: @escaping (Int) -> Void) {
        unbind()
        feed = model
        feedStep = step
        let c = MPRemoteCommandCenter.shared()
        on(c.playCommand) { [weak self] _ in self?.feed?.pool.resume(); self?.updateFeed() }
        on(c.pauseCommand) { [weak self] _ in self?.feed?.pool.pause(); self?.updateFeed() }
        on(c.togglePlayPauseCommand) { [weak self] _ in
            guard let pool = self?.feed?.pool else { return }
            pool.clock.isPaused ? pool.resume() : pool.pause()
            self?.updateFeed()
        }
        on(c.nextTrackCommand) { [weak self] _ in self?.feedStep?(1) }
        on(c.previousTrackCommand) { [weak self] _ in self?.feedStep?(-1) }
        on(c.changePlaybackPositionCommand) { [weak self] at in
            guard let at, let pool = self?.feed?.pool else { return }
            let end = pool.clock.duration
            pool.scrub(to: min(max(at, 0), end > 1 ? end - 1 : max(at, 0)), final: true)
            self?.updateFeed()
        }
        updateFeed()
        feedWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                self?.refreshFeed()
            }
        }
    }

    private func refreshFeed() {
        guard let model = feed, let post = model.current, let s = shown else { return updateFeed() }
        let clock = model.pool.clock
        let expected = s.isPaused ? s.time : s.time + Date.now.timeIntervalSince(s.at) * Double(s.rate)
        if s.id != post.id || s.isPaused != clock.isPaused || s.rate != model.pool.rate || abs(s.duration - clock.duration) > 0.5 || abs(expected - clock.time) > 1.5 { updateFeed() }
    }

    private func updateFeed() {
        guard let model = feed, let post = model.current else { return }
        let clock = model.pool.clock, rate = model.pool.rate
        shown = (post.id, clock.isPaused, rate, clock.duration, clock.time, .now)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: (post.words.isEmpty ? post.caption : post.words).replacingOccurrences(of: "\n", with: " "),
            MPMediaItemPropertyArtist: post.author.name,
            MPMediaItemPropertyAlbumTitle: model.name,
            MPMediaItemPropertyPlaybackDuration: clock.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: clock.time,
            MPNowPlayingInfoPropertyPlaybackRate: clock.isPaused ? 0 : Double(rate),
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let art, art.id == post.id { info[MPMediaItemPropertyArtwork] = art.image } else { loadArtFeed(post) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func loadArtFeed(_ post: Post) {
        loading?.cancel()
        loading = Task { [weak self] in
            guard let url = post.cover ?? post.poster, let image = await ImageStore.shared.image(url, pixels: 800), !Task.isCancelled,
                  let self, self.feed?.current?.id == post.id else { return }
            self.art = (post.id, Self.artwork(image))
            self.updateFeed()
        }
    }

    func unbind() {
        for (command, token) in tokens { command.removeTarget(token); command.isEnabled = false }
        tokens = []
        loading?.cancel()
        feedWatch?.cancel()
        feedWatch = nil
        feed = nil
        feedStep = nil
        shown = nil
        art = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func on(_ command: MPRemoteCommand, _ run: @escaping @MainActor (Double?) -> Void) {
        command.isEnabled = true
        // 系统在哪个线程上叫都行，回到主线程再做
        let token = command.addTarget { @Sendable event in
            let at = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime
            Task { @MainActor in run(at) }
            return .success
        }
        tokens.append((command, token))
    }

    /// 和已经写上去的对不上了才重写。进度由系统自己往前走
    func refresh(_ listener: Listener) {
        guard let post = listener.current, let s = shown else { return update(listener) }
        let clock = listener.pool.clock, expected = s.isPaused ? s.time : s.time + Date.now.timeIntervalSince(s.at) * Double(s.rate)
        if s.id != post.id || s.isPaused != clock.isPaused || s.rate != listener.pool.rate || abs(s.duration - clock.duration) > 0.5 || abs(expected - clock.time) > 1.5 { update(listener) }
    }

    func update(_ listener: Listener) {
        guard let post = listener.current else { return }
        let clock = listener.pool.clock, rate = listener.pool.rate
        shown = (post.id, clock.isPaused, rate, clock.duration, clock.time, .now)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: (post.words.isEmpty ? post.caption : post.words).replacingOccurrences(of: "\n", with: " "),
            MPMediaItemPropertyArtist: post.author.name,
            MPMediaItemPropertyAlbumTitle: listener.source.name,
            MPMediaItemPropertyPlaybackDuration: clock.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: clock.time,
            MPNowPlayingInfoPropertyPlaybackRate: clock.isPaused ? 0 : Double(rate),
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let art, art.id == post.id { info[MPMediaItemPropertyArtwork] = art.image } else { loadArt(post, listener) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func loadArt(_ post: Post, _ listener: Listener) {
        loading?.cancel()
        loading = Task { [weak self, weak listener] in
            guard let url = post.cover ?? post.poster, let image = await ImageStore.shared.image(url, pixels: 800), !Task.isCancelled,
                  let self, let listener, listener.current?.id == post.id else { return }
            self.art = (post.id, Self.artwork(image))
            self.update(listener)
        }
    }

    /// 系统在自己的线程上来取图
    nonisolated private static func artwork(_ image: UIImage) -> MPMediaItemArtwork { MPMediaItemArtwork(boundsSize: image.size) { _ in image } }
}
