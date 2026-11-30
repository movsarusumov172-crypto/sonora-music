import { fillArtwork, iconURL } from "./dom.js";
import { formatTime } from "./format.js";

// После этих секунд «назад» начинает песню заново, а не переключает на предыдущую.
const RESTART_THRESHOLD_SECONDS = 3;

/**
 * Нижняя панель плеера и один общий элемент <audio>.
 *
 * Элемент один на всю страницу: мобильный Safari разрешает запуск звука только после
 * касания, и следующая песня сама включается, только если играет тот же элемент.
 */
export class SharedPlaylistPlayer {
  #elements;
  #onLinksExpired;
  #onChange;
  #onError;
  #playlistName = "";
  #tracks = [];
  #index = -1;
  #isSeeking = false;
  #hasRefreshedLinks = false;
  // Отменяет перемотку к сохранённой позиции, если до неё успели выбрать другую песню.
  #startPositionController = null;

  /**
   * @param elements элементы панели из страницы
   * @param handlers onLinksExpired — получить свежие ссылки (async), onChange(index, isPlaying),
   *   onError(message)
   */
  constructor(elements, { onLinksExpired, onChange, onError }) {
    this.#elements = elements;
    this.#onLinksExpired = onLinksExpired;
    this.#onChange = onChange;
    this.#onError = onError;
    this.#bindControls();
    this.#bindAudio();
    this.#bindMediaSession();
  }

  get currentIndex() {
    return this.#index;
  }

  get isPlaying() {
    return !this.#elements.audio.paused;
  }

  /** Новый список песен. Играющая песня продолжает играть, если она в нём осталась. */
  setTracks(tracks, playlistName) {
    const currentID = this.#tracks[this.#index]?.id;
    this.#tracks = tracks;
    this.#playlistName = playlistName;
    this.#index = tracks.findIndex((track) => track.id === currentID);
  }

  playAt(index) {
    if (!this.#tracks[index]) {
      return;
    }
    // Выбор человека — новая попытка: ссылки снова можно обновить при ошибке.
    this.#hasRefreshedLinks = false;
    // Песня, которая не загрузилась, сама не перезапросится: грузим её заново.
    const isBrokenCurrent = index === this.#index && this.#elements.audio.error !== null;
    if (index === this.#index && !isBrokenCurrent) {
      this.toggle();
      return;
    }
    this.#load(index, 0);
    this.#play();
  }

  toggle() {
    if (this.#index < 0) {
      this.playAt(0);
    } else if (this.#elements.audio.paused) {
      this.#play();
    } else {
      this.#elements.audio.pause();
    }
  }

  next() {
    if (this.#index + 1 < this.#tracks.length) {
      this.playAt(this.#index + 1);
    }
  }

  previous() {
    const { audio } = this.#elements;
    if (audio.currentTime > RESTART_THRESHOLD_SECONDS || this.#index === 0) {
      audio.currentTime = 0;
      return;
    }
    this.playAt(this.#index - 1);
  }

  #load(index, startSeconds) {
    const track = this.#tracks[index];
    const { audio } = this.#elements;
    this.#index = index;
    this.#startPositionController?.abort();
    this.#startPositionController = new AbortController();
    audio.src = track.stream_url;
    if (startSeconds > 0) {
      audio.addEventListener("loadedmetadata", () => (audio.currentTime = startSeconds), {
        once: true,
        signal: this.#startPositionController.signal,
      });
    }
    this.#showTrack(track);
    this.#notifyChange();
  }

  #play() {
    this.#elements.audio.play().catch((error) => {
      // AbortError — запуск прервала следующая песня, NotAllowedError — браузер ждёт касания:
      // кнопка «Слушать» остаётся видна, ошибки для человека тут нет. NotSupportedError —
      // источник не загрузился; его разбирает обработчик события error (#recoverFromStreamError).
      const handledElsewhere = ["AbortError", "NotAllowedError", "NotSupportedError"];
      if (handledElsewhere.includes(error.name)) {
        this.#updateToggle();
        return;
      }
      this.#onError(`Не удалось включить песню: ${error.message}`);
    });
  }

  /** Подписанные ссылки живут несколько часов; на долгой странице получаем новые. */
  async #recoverFromStreamError() {
    const track = this.#tracks[this.#index];
    if (!track) {
      return;
    }
    if (this.#hasRefreshedLinks) {
      this.#onError(`Не удалось загрузить «${track.title}». Попробуйте другую песню.`);
      return;
    }
    this.#hasRefreshedLinks = true;
    const position = this.#elements.audio.currentTime;
    try {
      await this.#onLinksExpired();
    } catch (error) {
      this.#onError(`Не удалось обновить ссылки на песни: ${error.message}`);
      return;
    }
    // Пока ссылки обновлялись, человек мог выбрать другую песню — она уже играет.
    if (this.#tracks[this.#index]?.id !== track.id) {
      return;
    }
    this.#load(this.#index, position);
    this.#play();
  }

  #showTrack(track) {
    const elements = this.#elements;
    this.#isSeeking = false;
    elements.root.hidden = false;
    elements.title.textContent = track.title;
    elements.artist.textContent = track.artist;
    fillArtwork(elements.artwork, track.artwork_url);
    elements.seek.max = String(Math.round(track.duration_seconds));
    elements.seek.value = "0";
    elements.elapsed.textContent = formatTime(0);
    elements.duration.textContent = formatTime(track.duration_seconds);
    this.#updateMediaMetadata(track);
  }

  #updateTime() {
    if (this.#isSeeking) {
      return;
    }
    const { audio, seek, elapsed } = this.#elements;
    seek.value = String(Math.floor(audio.currentTime));
    elapsed.textContent = formatTime(audio.currentTime);
  }

  #updateToggle() {
    const isPlaying = this.isPlaying;
    const { toggle, toggleIcon } = this.#elements;
    toggleIcon.setAttribute("href", iconURL(isPlaying ? "pause" : "play"));
    toggle.setAttribute("aria-label", isPlaying ? "Пауза" : "Слушать");
    if ("mediaSession" in navigator) {
      navigator.mediaSession.playbackState = isPlaying ? "playing" : "paused";
    }
    this.#notifyChange();
  }

  #notifyChange() {
    this.#onChange(this.#index, this.isPlaying);
  }

  #bindControls() {
    const { toggle, previous, next, seek, elapsed, audio } = this.#elements;
    toggle.addEventListener("click", () => this.toggle());
    previous.addEventListener("click", () => this.previous());
    next.addEventListener("click", () => this.next());
    // Пока ползунок тянут, время показывает его положение, а звук перематывается в конце.
    seek.addEventListener("input", () => {
      this.#isSeeking = true;
      elapsed.textContent = formatTime(Number(seek.value));
    });
    const commitSeek = () => {
      if (this.#isSeeking) {
        audio.currentTime = Number(seek.value);
        this.#isSeeking = false;
      }
    };
    seek.addEventListener("change", commitSeek);
    // Если ползунок отпустили там же, где взяли, change не приходит: завершаем по pointerup.
    seek.addEventListener("pointerup", commitSeek);
    seek.addEventListener("pointercancel", () => (this.#isSeeking = false));
  }

  #bindAudio() {
    const { audio } = this.#elements;
    audio.addEventListener("timeupdate", () => this.#updateTime());
    audio.addEventListener("play", () => this.#updateToggle());
    audio.addEventListener("pause", () => this.#updateToggle());
    audio.addEventListener("ended", () => this.next());
    audio.addEventListener("error", () => this.#recoverFromStreamError());
  }

  #bindMediaSession() {
    if (!("mediaSession" in navigator)) {
      return;
    }
    const session = navigator.mediaSession;
    session.setActionHandler("play", () => this.#play());
    session.setActionHandler("pause", () => this.#elements.audio.pause());
    session.setActionHandler("previoustrack", () => this.previous());
    session.setActionHandler("nexttrack", () => this.next());
    session.setActionHandler("seekto", (details) => {
      this.#elements.audio.currentTime = details.seekTime;
    });
  }

  /** Название и обложка на экране блокировки телефона и в шторке уведомлений. */
  #updateMediaMetadata(track) {
    if (!("mediaSession" in navigator)) {
      return;
    }
    navigator.mediaSession.metadata = new MediaMetadata({
      title: track.title,
      artist: track.artist,
      album: this.#playlistName,
      artwork: track.artwork_url ? [{ src: track.artwork_url }] : [],
    });
  }
}
