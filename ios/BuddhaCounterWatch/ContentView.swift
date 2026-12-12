import SwiftUI
import WatchKit

private enum WatchTheme {
  static let accent = Color(red: 0.96, green: 0.62, blue: 0.04) // #F59E0B 暖金
  static let warmGold = Color(red: 0.85, green: 0.68, blue: 0.42)
  static let cardBg = Color(white: 0.15)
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
      AutoCountPlayerPageView()
        .tag(1)
      PracticeSummaryPageView()
        .tag(2)
    }
    .modifier(VerticalPagingModifier())
    .onAppear {
      wireAutoCountCallbacks()
      player.updateLanguage(store.lang)
    }
    .onChange(of: store.syncedLanguageCode) { _ in
      player.updateLanguage(store.lang)
    }
  }

  private func wireAutoCountCallbacks() {
    let counterStore = store
    player.onAutoBeats = { [weak counterStore] beats in
      counterStore?.addAutoBeats(beats)
    }
    player.currentAutoCountProvider = { [weak counterStore] in
      counterStore?.autoSessionCount ?? 0
    }
    player.onAutoStopReached = { [weak counterStore] in
      counterStore?.flushPendingToPhone(resendInFlight: false)
    }
  }
}

// MARK: - Page 1: 極簡大圓圈手動計數（四角落懸浮按鈕，0 垂直佔用）

private struct CounterPageView: View {
  @EnvironmentObject var store: WatchCounterStore
  @EnvironmentObject var player: WatchChantPlayer

  @State private var showResetConfirm = false
  @State private var pulse = false

  var body: some View {
    let s = store.strings
    GeometryReader { geo in
      let diameter = min(geo.size.width, geo.size.height) * 0.84

      ZStack {
        // 中央超大計數圓圈（無多餘提示文字，最大化盲按面積）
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
                  startRadius: 8,
                  endRadius: diameter * 0.55
                )
              )
              .overlay(
                Circle()
                  .stroke(WatchTheme.accent.opacity(0.78), lineWidth: 2.5)
              )

            Text("\(store.sessionCount)")
              .font(.system(size: 52, weight: .bold, design: .rounded))
              .monospacedDigit()
              .foregroundColor(.white)
              .lineLimit(1)
              .minimumScaleFactor(0.35)
              .padding(.horizontal, 14)
          }
          .frame(width: diameter, height: diameter)
          .scaleEffect(pulse ? 0.94 : 1.0)
        }
        .buttonStyle(.plain)

        // 左上角：極簡待同步提示點（已同步時完全隱藏）
        if store.pendingSyncTotal > 0 {
          Circle()
            .fill(WatchTheme.accent)
            .frame(width: 7, height: 7)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.top, 8)
            .padding(.leading, 8)
        }

        // 右上角：迷你佛曲播放／暫停開關
        Button {
          player.togglePlayPause()
        } label: {
          Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "music.note")
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(player.isPlaying ? .black : WatchTheme.warmGold)
            .frame(width: 28, height: 28)
            .background(
              Circle().fill(player.isPlaying ? WatchTheme.accent : WatchTheme.cardBg.opacity(0.92))
            )
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(.top, 2)
        .padding(.trailing, 4)

        // 左下角：懸浮 −1 小圓鈕（佔用圓圈外的角落空白區）
        Button {
          store.decrement()
        } label: {
          Text("−1")
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .foregroundColor(store.sessionCount > 0 ? .white : .gray.opacity(0.6))
            .frame(width: 34, height: 34)
            .background(Circle().fill(WatchTheme.cardBg.opacity(0.92)))
        }
        .buttonStyle(.plain)
        .disabled(store.sessionCount == 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(.bottom, 2)
        .padding(.leading, 4)

        // 右下角：懸浮 ↺ 歸零小圓鈕
        Button {
          if store.sessionCount > 0 {
            showResetConfirm = true
          }
        } label: {
          Image(systemName: "arrow.counterclockwise")
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(store.sessionCount > 0 ? WatchTheme.warmGold : .gray.opacity(0.6))
            .frame(width: 34, height: 34)
            .background(Circle().fill(WatchTheme.cardBg.opacity(0.92)))
        }
        .buttonStyle(.plain)
        .disabled(store.sessionCount == 0)
        .accessibilityLabel(s.reset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(.bottom, 2)
        .padding(.trailing, 4)
      }
      .frame(width: geo.size.width, height: geo.size.height)
    }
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
}

// MARK: - Page 2: 自動計數 ＋ 離線佛曲合一

private struct AutoCountPlayerPageView: View {
  @EnvironmentObject var store: WatchCounterStore
  @EnvironmentObject var player: WatchChantPlayer

  @State private var showSongPicker = false
  @State private var showStopCondition = false
  @State private var showMoreSheet = false

  var body: some View {
    let s = store.strings
    let lang = store.lang
    let song = player.currentSong

    VStack(spacing: 5) {
      // 頂部：可點擊選曲的佛曲名稱列
      Button {
        showSongPicker = true
      } label: {
        HStack(spacing: 4) {
          Image(systemName: "music.note")
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(WatchTheme.warmGold)
          Text(song?.localizedTitle(for: lang) ?? s.chantsTitle)
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(.white)
            .lineLimit(1)
            .truncationMode(.tail)
          Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundColor(WatchTheme.subtleText)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(WatchTheme.cardBg))
      }
      .buttonStyle(.plain)
      .padding(.horizontal, 4)

      // 中央：自動計數大數字 ＋ 進度／計時資訊
      VStack(spacing: 1) {
        Text("\(store.autoSessionCount)")
          .font(.system(size: 36, weight: .bold, design: .rounded))
          .monospacedDigit()
          .foregroundColor(player.isAutoCounting ? WatchTheme.accent : .white)
          .lineLimit(1)
          .minimumScaleFactor(0.5)

        if let err = player.lastErrorMessage {
          Text(err)
            .font(.system(size: 10))
            .foregroundColor(.red)
            .lineLimit(1)
        } else {
          Text(statusSubtitle(strings: s))
            .font(.system(size: 11, design: .rounded))
            .monospacedDigit()
            .foregroundColor(WatchTheme.subtleText)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
      }

      // 主控列：上一首 / 開始・暫停自動計數 / 下一首
      HStack(spacing: 12) {
        Button {
          player.playPrevious()
        } label: {
          Image(systemName: "backward.fill")
            .font(.system(size: 14))
            .foregroundColor(.white)
            .frame(width: 32, height: 32)
            .background(Circle().fill(WatchTheme.cardBg))
        }
        .buttonStyle(.plain)

        Button {
          player.toggleAutoCount()
        } label: {
          Image(systemName: player.isAutoCounting ? "pause.fill" : "play.fill")
            .font(.system(size: 20, weight: .bold))
            .foregroundColor(.black)
            .frame(width: 46, height: 46)
            .background(Circle().fill(WatchTheme.accent))
        }
        .buttonStyle(.plain)

        Button {
          player.playNext()
        } label: {
          Image(systemName: "forward.fill")
            .font(.system(size: 14))
            .foregroundColor(.white)
            .frame(width: 32, height: 32)
            .background(Circle().fill(WatchTheme.cardBg))
        }
        .buttonStyle(.plain)
      }

      // 底部：停止條件 / 單曲・列表循環 / 更多（−1、歸零、音量）
      HStack(spacing: 6) {
        Button {
          showStopCondition = true
        } label: {
          HStack(spacing: 3) {
            Image(systemName: player.autoStopMinutes > 0 ? "timer" : "flag.fill")
              .font(.system(size: 10, weight: .semibold))
            Text(stopConditionChipLabel(strings: s))
              .font(.system(size: 11, weight: .medium, design: .rounded))
              .monospacedDigit()
              .lineLimit(1)
          }
          .foregroundColor(player.hasStopCondition ? .black : WatchTheme.warmGold)
          .frame(maxWidth: .infinity)
          .padding(.vertical, 6)
          .background(
            Capsule().fill(player.hasStopCondition ? WatchTheme.accent : WatchTheme.cardBg)
          )
        }
        .buttonStyle(.plain)

        Button {
          player.toggleLoopMode()
        } label: {
          Image(systemName: player.loopSingle ? "repeat.1" : "repeat")
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(WatchTheme.warmGold)
            .frame(width: 34)
            .padding(.vertical, 6)
            .background(Capsule().fill(WatchTheme.cardBg))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(player.loopSingle ? s.loopSingle : s.loopList)

        Button {
          showMoreSheet = true
        } label: {
          Image(systemName: "ellipsis")
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(.white)
            .frame(width: 34)
            .padding(.vertical, 6)
            .background(Capsule().fill(WatchTheme.cardBg))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(s.moreActionsTitle)
      }
      .padding(.horizontal, 4)
    }
    .padding(.vertical, 2)
    .sheet(isPresented: $showSongPicker) {
      SongListSheetView(isPresented: $showSongPicker)
    }
    .sheet(isPresented: $showStopCondition) {
      AutoStopConditionSheetView(isPresented: $showStopCondition)
    }
    .sheet(isPresented: $showMoreSheet) {
      AutoCountMoreSheetView(isPresented: $showMoreSheet)
    }
  }

  private func statusSubtitle(strings s: WatchStrings) -> String {
    if player.autoTargetBeats > 0 {
      return "\(s.targetBeatsBadge(player.autoTargetBeats)) · \(player.formattedAutoElapsed())"
    }
    if player.autoStopMinutes > 0 {
      return s.remainingText(player.formattedAutoRemaining())
    }
    if player.autoElapsedSeconds > 0 {
      return "\(s.autoCountTitle) · \(player.formattedAutoElapsed())"
    }
    return s.autoCountTitle
  }

  private func stopConditionChipLabel(strings s: WatchStrings) -> String {
    if player.autoTargetBeats > 0 {
      return "\(player.autoTargetBeats)"
    }
    if player.autoStopMinutes > 0 {
      return s.minutesShort(player.autoStopMinutes)
    }
    return s.unlimited
  }
}

// MARK: - 曲目選擇清單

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
          // 從自動計數頁選歌直接切曲並開始／維持自動計數
          player.selectSong(song, autoPlay: true, keepAutoCount: true)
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

// MARK: - 自動計數停止條件設定

private struct AutoStopConditionSheetView: View {
  @EnvironmentObject var store: WatchCounterStore
  @EnvironmentObject var player: WatchChantPlayer
  @Binding var isPresented: Bool

  private let countPresets = [108, 300, 500, 1000]
  private let minutePresets = [5, 10, 15, 30, 60]

  var body: some View {
    let s = store.strings
    List {
      Button {
        player.clearAutoStopCondition()
        isPresented = false
      } label: {
        HStack {
          Text(s.unlimited)
          Spacer()
          if !player.hasStopCondition {
            Image(systemName: "checkmark")
              .foregroundColor(WatchTheme.accent)
          }
        }
      }

      Section(s.byCountSection) {
        ForEach(countPresets, id: \.self) { count in
          Button {
            player.setAutoTargetBeats(count)
            isPresented = false
          } label: {
            HStack {
              Text(s.countOption(count))
                .monospacedDigit()
              Spacer()
              if player.autoTargetBeats == count {
                Image(systemName: "checkmark")
                  .foregroundColor(WatchTheme.accent)
              }
            }
          }
        }
      }

      Section(s.byTimerSection) {
        ForEach(minutePresets, id: \.self) { mins in
          Button {
            player.setAutoStopMinutes(mins)
            isPresented = false
          } label: {
            HStack {
              Text(s.minutesOption(mins))
                .monospacedDigit()
              Spacer()
              if player.autoStopMinutes == mins {
                Image(systemName: "checkmark")
                  .foregroundColor(WatchTheme.accent)
              }
            }
          }
        }
      }
    }
    .navigationTitle(s.stopConditionTitle)
  }
}

// MARK: - 自動計數更多選項（−1 / 歸零 / 系統音量與輸出）

private struct AutoCountMoreSheetView: View {
  @EnvironmentObject var store: WatchCounterStore
  @EnvironmentObject var player: WatchChantPlayer
  @Binding var isPresented: Bool

  @State private var showResetConfirm = false
  @State private var showNowPlaying = false

  var body: some View {
    let s = store.strings
    List {
      Button {
        store.decrementAuto()
        isPresented = false
      } label: {
        Label(s.minusOneAction, systemImage: "minus.circle")
      }
      .disabled(store.autoSessionCount == 0)

      Button(role: .destructive) {
        showResetConfirm = true
      } label: {
        Label(s.resetAutoAction, systemImage: "arrow.counterclockwise")
      }
      .disabled(store.autoSessionCount == 0 && player.autoElapsedSeconds == 0)

      Button {
        showNowPlaying = true
      } label: {
        Label(s.volumeAndOutput, systemImage: "speaker.wave.2")
      }
    }
    .navigationTitle(s.moreActionsTitle)
    .confirmationDialog(
      s.resetAutoConfirmTitle,
      isPresented: $showResetConfirm,
      titleVisibility: .visible
    ) {
      Button(s.reset, role: .destructive) {
        player.stopAll()
        store.resetAutoSession()
        player.resetAutoElapsed()
        isPresented = false
      }
      Button(s.cancel, role: .cancel) {}
    } message: {
      Text(s.resetConfirmMessage)
    }
    .sheet(isPresented: $showNowPlaying) {
      NowPlayingView()
    }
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
