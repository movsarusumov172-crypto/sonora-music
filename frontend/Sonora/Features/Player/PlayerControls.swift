import AVKit
import SwiftUI

/// Кнопка «Воспроизвести/Пауза». Пока поток буферизуется, показывает индикатор.
struct PlayPauseButton: View {
    var iconFont: Font = .title2
    var frameSize: CGFloat = 44

    @Environment(AudioPlaybackManager.self) private var playback

    var body: some View {
        Button {
            playback.togglePlayPause()
        } label: {
            ZStack {
                if playback.isPlaying && playback.isBuffering {
                    ProgressView()
                } else {
                    Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                        .font(iconFont)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: frameSize, height: frameSize)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(playback.isPlaying ? "Пауза" : "Воспроизвести")
        .sensoryFeedback(.impact(weight: .light), trigger: playback.isPlaying)
    }
}

struct ShuffleButton: View {
    var activeColor: Color = .accentColor
    var inactiveColor: Color = .secondary

    @Environment(AudioPlaybackManager.self) private var playback

    var body: some View {
        let isOn = playback.queue.isShuffled
        Button {
            playback.toggleShuffle()
        } label: {
            Image(systemName: "shuffle")
                .font(.body.weight(.semibold))
                .foregroundStyle(isOn ? activeColor : inactiveColor)
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel("Перемешивание")
        .accessibilityValue(isOn ? "Включено" : "Выключено")
        .sensoryFeedback(.selection, trigger: isOn)
    }
}

struct RepeatButton: View {
    var activeColor: Color = .accentColor
    var inactiveColor: Color = .secondary

    @Environment(AudioPlaybackManager.self) private var playback

    var body: some View {
        let mode = playback.queue.repeatMode
        Button {
            playback.cycleRepeatMode()
        } label: {
            Image(systemName: mode == .one ? "repeat.1" : "repeat")
                .font(.body.weight(.semibold))
                .foregroundStyle(mode == .off ? inactiveColor : activeColor)
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel("Повтор")
        .accessibilityValue(Self.description(of: mode))
        .sensoryFeedback(.selection, trigger: mode)
    }

    private static func description(of mode: RepeatMode) -> String {
        switch mode {
        case .off: "Выключен"
        case .all: "Вся очередь"
        case .one: "Один трек"
        }
    }
}

struct PlaybackSpeedMenu: View {
    @Environment(AudioPlaybackManager.self) private var playback

    var body: some View {
        Menu {
            ForEach(AudioPlaybackManager.availableRates, id: \.self) { rate in
                Button {
                    playback.setRate(rate)
                } label: {
                    if rate == playback.playbackRate {
                        Label(Self.title(for: rate), systemImage: "checkmark")
                    } else {
                        Text(Self.title(for: rate))
                    }
                }
            }
        } label: {
            Text(Self.title(for: playback.playbackRate))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("Скорость воспроизведения")
        .accessibilityValue(Self.title(for: playback.playbackRate))
    }

    static func title(for rate: Float) -> String {
        rate.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }
}

struct SleepTimerMenu: View {
    @Environment(AudioPlaybackManager.self) private var playback

    var body: some View {
        Menu {
            ForEach(SleepTimerOption.presets) { option in
                Button {
                    playback.setSleepTimer(option)
                } label: {
                    if option == playback.sleepTimer {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
            if playback.sleepTimer != nil {
                Divider()
                Button("Выключить таймер", role: .destructive) {
                    playback.setSleepTimer(nil)
                }
            }
        } label: {
            label
        }
        .accessibilityLabel("Таймер сна")
        .accessibilityValue(accessibilityValue)
    }

    @ViewBuilder
    private var label: some View {
        if let endDate = playback.sleepTimerEndDate {
            Text(endDate, style: .timer)
                .font(.caption.weight(.semibold).monospacedDigit())
                .frame(minWidth: 44, minHeight: 44)
        } else {
            Image(systemName: playback.sleepTimer == nil ? "moon.zzz" : "moon.zzz.fill")
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
        }
    }

    private var accessibilityValue: String {
        playback.sleepTimer?.title ?? "Выключен"
    }
}

/// Системная кнопка выбора устройства вывода: AirPlay, AirPods, колонки.
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.tintColor = UIColor.white.withAlphaComponent(0.7)
        picker.activeTintColor = UIColor.white
        picker.accessibilityLabel = "Устройство вывода звука"
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

/// Тонкая полоска прогресса мини-плеера. Читает только позицию.
struct ProgressLine: View {
    let progress: PlaybackProgress

    var body: some View {
        GeometryReader { geometry in
            Capsule()
                .fill(Color.accentColor)
                .frame(width: geometry.size.width * progress.fraction)
        }
        .frame(height: 2)
        .accessibilityHidden(true)
    }
}
