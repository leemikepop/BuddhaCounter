import SwiftUI
import WatchKit

private enum WatchTheme {
  static let accent = Color(red: 0.96, green: 0.62, blue: 0.04) // #F59E0B 暖金
  static let warmGold = Color(red: 0.85, green: 0.68, blue: 0.42)
  static let cardBg = Color(white: 0.14)
  static let subtleText = Color(white: 0.66)
}

private struct VerticalPagingModifier: ViewModifier {
  func body(content: Content) -> some View {
    if #available(watchOS 10.0, *) {
      content.tabViewStyle(.verticalPage)
    } else {
      content.tabViewStyle(.page)
    }
  }
}

struct ContentView: View {
  @EnvironmentObject var store: WatchCounterStore
  @EnvironmentObject var player: WatchChantPlayer

  @State private var selectedTab = 0

  var body: some View {
    TabView(selection: $selectedTab) {
      CounterPageView()
        .tag(0)
      ChantPlayerPageView()
        .tag(1)
      PracticeSummaryPageView()
        .tag(2)
    }
    .modifier(VerticalPagingModifier())
    .onAppear {
      player.updateLanguage(store.lang)
    }
    .onChange(of: store.syncedLanguageCode) { _ in
      player.updateLanguage(store.lang)
    }
  }
}

// MARK: - Page 1: 獨立計數主畫面

private struct CounterPageView: View {
  @EnvironmentObject var store: WatchCounterStore
  @EnvironmentObject var player: WatchChantPlayer

  @State private var showResetConfirm = false
  @State private var pulse = false

  var body: some View {
    let s = store.strings
    VStack(spacing: 6) {
      // 頂部：今日總聲數／目標進度 + 迷你佛曲開關 + 同步狀態點
      HStack(spacing: 6) {
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 4) {
            Text(todayHeaderText(strings: s))
              .font(.system(size: 12, weight: .medium, design: .rounded))
              .monospacedDigit()
              .foregroundColor(WatchTheme.warmGold)
              .lineLimit(1)
              .minimumScaleFactor(0.75)

            if store.pendingSyncTotal > 0 {
              Circle()
                .fill(WatchTheme.accent)
                .frame(width: 5, height: 5)
            }
          }

          if store.dailyTargetCount > 0 {
            GeometryReader { geo in
              ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18))
                Capsule()
                  .fill(WatchTheme.accent)
                  .frame(width: geo.size.width * store.dailyGoalProgress)
              }
            }
            .frame(height: 3)
          }
        }

        Spacer(minLength: 4)

        // 迷你佛曲播放／暫停按鈕（主頁即可一鍵控制離線佛曲）
        Button {
          player.togglePlayPause()
        } label: {
          Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "music.note")
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(player.isPlaying ? .black : WatchTheme.warmGold)
            .frame(width: 28, height: 28)
            .background(
              Circle().fill(player.isPlaying ? WatchTheme.accent : WatchTheme.cardBg)
            )
        }
        .buttonStyle(.plain)
      }
      .padding(.horizontal, 6)

      // 中央大面積計數按鈕
      Button {
        store.increment()
        withAnimation(.easeOut(duration: 0.08)) {
          pulse = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
          withAnimation(.easeIn(duration: 0.12)) {
            pulse = false
          }
        }
      } label: {
        ZStack {
          Circle()
            .fill(
              RadialGradient(
                gradient: Gradient(colors: [
                  WatchTheme.accent.opacity(0.28),
                  WatchTheme.cardBg,
                ]),
                center: .center,
                startRadius: 6,
                endRadius: 68
              )
            )
            .overlay(
              Circle()
                .stroke(WatchTheme.accent.opacity(0.72), lineWidth: 2)
            )

          VStack(spacing: 2) {
            Text("\(store.sessionCount)")
              .font(.system(size: 40, weight: .bold, design: .rounded))
              .monospacedDigit()
              .foregroundColor(.white)
              .lineLimit(1)
              .minimumScaleFactor(0.45)
              .padding(.horizontal, 10)

            Text(s.tapToCount)
              .font(.system(size: 11, weight: .medium))
              .foregroundColor(WatchTheme.subtleText)
          }
        }
        .scaleEffect(pulse ? 0.94 : 1.0)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .buttonStyle(.plain)

      // 底部：−1 與 歸零
      HStack(spacing: 10) {
        Button {
          store.decrement()
        } label: {
          Text("−1")
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .foregroundColor(store.sessionCount > 0 ? .white : .gray)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(Capsule().fill(WatchTheme.cardBg))
        }
        .buttonStyle(.plain)
        .disabled(store.sessionCount == 0)

        Button {
          if store.sessionCount > 0 {
            showResetConfirm = true
          }
        } label: {
          Text(s.reset)
            .font(.system(size: 13, weight: .medium))
            .foregroundColor(store.sessionCount > 0 ? WatchTheme.warmGold : .gray)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(Capsule().fill(WatchTheme.cardBg))
        }
        .buttonStyle(.plain)
        .disabled(store.sessionCount == 0)
      }
      .padding(.horizontal, 6)
    }
    .padding(.vertical, 4)
    .confirmationDialog(
      s.resetConfirmTitle,
      isPresented: $showResetConfirm,
      titleVisibility: .visible
    ) {
      Button(s.reset, role: .destructive) {
        store.resetSession()
      }
      Button(s.cancel, role: .cancel) {}
    } message: {
      Text(s.resetConfirmMessage)
    }
  }

  private func todayHeaderText(strings s: WatchStrings) -> String {
    if store.dailyTargetCount > 0 {
      return "\(s.todayPrefix) \(store.displayedTodayCount)/\(store.dailyTargetCount)"
    }
    return "\(s.todayPrefix) \(store.displayedTodayCount)"
  }
}

// MARK: - Page 2: 離線佛曲播放

private struct ChantPlayerPageView: View {
  @EnvironmentObject var store: WatchCounterStore
  @EnvironmentObject var player: WatchChantPlayer

  @State private var showSongPicker = false
  @State private var showNowPlaying = false

  var body: some View {
    let s = store.strings
    let lang = store.lang
    let song = player.currentSong

    VStack(spacing: 8) {
      // 曲目資訊
      VStack(spacing: 2) {
        Text(song?.localizedTitle(for: lang) ?? s.chantsTitle)
          .font(.system(size: 14, weight: .semibold))
          .foregroundColor(.white)
          .multilineTextAlignment(.center)
          .lineLimit(2)
          .minimumScaleFactor(0.8)

        if let artist = song?.localizedArtist(for: lang), !artist.isEmpty {
          Text(artist)
            .font(.system(size: 11))
            .foregroundColor(WatchTheme.subtleText)
            .lineLimit(1)
        }

        if let err = player.lastErrorMessage {
          Text(err)
            .font(.system(size: 10))
            .foregroundColor(.red)
            .lineLimit(1)
        }
      }
      .padding(.horizontal, 4)

      // 播放控制列：上一首 / 播放暫停 / 下一首
      HStack(spacing: 12) {
        Button {
          player.playPrevious()
        } label: {
          Image(systemName: "backward.fill")
            .font(.system(size: 16))
            .foregroundColor(.white)
            .frame(width: 34, height: 34)
            .background(Circle().fill(WatchTheme.cardBg))
        }
        .buttonStyle(.plain)

        Button {
          player.togglePlayPause()
        } label: {
          Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
            .font(.system(size: 22, weight: .bold))
            .foregroundColor(.black)
            .frame(width: 48, height: 48)
            .background(Circle().fill(WatchTheme.accent))
        }
        .buttonStyle(.plain)

        Button {
          player.playNext()
        } label: {
          Image(systemName: "forward.fill")
            .font(.system(size: 16))
            .foregroundColor(.white)
            .frame(width: 34, height: 34)
            .background(Circle().fill(WatchTheme.cardBg))
        }
        .buttonStyle(.plain)
      }

      // 下排快捷功能：循環模式 / 曲目清單 / 系統音量與輸出裝置
      HStack(spacing: 6) {
        Button {
          player.toggleLoopMode()
        } label: {
          Image(systemName: player.loopSingle ? "repeat.1" : "repeat")
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(WatchTheme.warmGold)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(Capsule().fill(WatchTheme.cardBg))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(player.loopSingle ? s.loopSingle : s.loopList)

        Button {
          showSongPicker = true
        } label: {
          HStack(spacing: 3) {
            Image(systemName: "list.bullet")
              .font(.system(size: 12))
            Text(s.songList)
              .font(.system(size: 12, weight: .medium))
          }
          .foregroundColor(.white)
          .frame(maxWidth: .infinity)
          .padding(.vertical, 7)
          .background(Capsule().fill(WatchTheme.cardBg))
        }
        .buttonStyle(.plain)

        Button {
          showNowPlaying = true
        } label: {
          Image(systemName: "speaker.wave.2")
            .font(.system(size: 13))
            .foregroundColor(WatchTheme.subtleText)
            .frame(width: 34)
            .padding(.vertical, 7)
            .background(Capsule().fill(WatchTheme.cardBg))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(s.volumeAndOutput)
      }
      .padding(.horizontal, 4)
    }
    .padding(.vertical, 4)
    .sheet(isPresented: $showSongPicker) {
      SongListSheetView(isPresented: $showSongPicker)
    }
    .sheet(isPresented: $showNowPlaying) {
      NowPlayingView()
    }
  }
}

private struct SongListSheetView: View {
  @EnvironmentObject var store: WatchCounterStore
  @EnvironmentObject var player: WatchChantPlayer
  @Binding var isPresented: Bool

  var body: some View {
    let lang = store.lang
    List {
      ForEach(Array(player.songs.enumerated()), id: \.element.id) { index, song in
        let isCurrent = song.id == player.currentSongId
        Button {
          player.selectSong(song, autoPlay: true)
          isPresented = false
        } label: {
          HStack(spacing: 8) {
            Text("\(index + 1)")
              .font(.system(size: 11, design: .rounded))
              .monospacedDigit()
              .foregroundColor(isCurrent ? WatchTheme.accent : WatchTheme.subtleText)
              .frame(width: 20, alignment: .trailing)

            VStack(alignment: .leading, spacing: 2) {
              Text(song.localizedTitle(for: lang))
                .font(.system(size: 13, weight: isCurrent ? .semibold : .regular))
                .foregroundColor(isCurrent ? WatchTheme.accent : .white)
                .lineLimit(2)

              let artist = song.localizedArtist(for: lang)
              if !artist.isEmpty {
                Text(artist)
                  .font(.system(size: 10))
                  .foregroundColor(WatchTheme.subtleText)
                  .lineLimit(1)
              }
            }

            Spacer(minLength: 2)

            if isCurrent && player.isPlaying {
              Image(systemName: "speaker.wave.2.fill")
                .font(.system(size: 11))
                .foregroundColor(WatchTheme.accent)
            }
          }
          .padding(.vertical, 2)
        }
      }
    }
    .navigationTitle(store.strings.chantsTitle)
  }
}

// MARK: - Page 3: 今日功課與同步狀態

private struct PracticeSummaryPageView: View {
  @EnvironmentObject var store: WatchCounterStore

  var body: some View {
    let s = store.strings
    ScrollView {
      VStack(spacing: 8) {
        Text(s.todaySummaryTitle)
          .font(.system(size: 13, weight: .semibold))
          .foregroundColor(WatchTheme.warmGold)

        // 今日總數 + 進度環
        ZStack {
          Circle()
            .stroke(Color.white.opacity(0.15), lineWidth: 6)
          if store.dailyTargetCount > 0 {
            Circle()
              .trim(from: 0, to: store.dailyGoalProgress)
              .stroke(
                WatchTheme.accent,
                style: StrokeStyle(lineWidth: 6, lineCap: .round)
              )
              .rotationEffect(.degrees(-90))
          }
          VStack(spacing: 1) {
            Text("\(store.displayedTodayCount)")
              .font(.system(size: 24, weight: .bold, design: .rounded))
              .monospacedDigit()
              .foregroundColor(.white)
            if store.dailyTargetCount > 0 {
              Text("/ \(store.dailyTargetCount)")
                .font(.system(size: 11, design: .rounded))
                .monospacedDigit()
                .foregroundColor(WatchTheme.subtleText)
            }
          }
        }
        .frame(width: 86, height: 86)

        if store.streakDays > 0 {
          Label(s.streakText(store.streakDays), systemImage: "flame.fill")
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(WatchTheme.accent)
        }

        // 同步狀態
        HStack(spacing: 5) {
          Image(
            systemName: store.pendingSyncTotal > 0
              ? "arrow.triangle.2.circlepath.circle"
              : "checkmark.circle.fill"
          )
          .font(.system(size: 12))
          .foregroundColor(store.pendingSyncTotal > 0 ? WatchTheme.accent : .green)

          Text(
            store.pendingSyncTotal > 0
              ? s.pendingSyncText(store.pendingSyncTotal)
              : s.syncedWithPhone
          )
          .font(.system(size: 11))
          .foregroundColor(WatchTheme.subtleText)
          .lineLimit(1)
          .minimumScaleFactor(0.8)
        }

        if store.pendingSyncTotal > 0 {
          Button {
            store.flushPendingToPhone(resendInFlight: true)
            WKInterfaceDevice.current().play(.click)
          } label: {
            Text(s.syncNow)
              .font(.system(size: 12, weight: .semibold))
              .foregroundColor(.black)
              .frame(maxWidth: .infinity)
              .padding(.vertical, 6)
              .background(Capsule().fill(WatchTheme.accent))
          }
          .buttonStyle(.plain)
          .padding(.horizontal, 12)
        }
      }
      .padding(.vertical, 4)
    }
  }
}
