import { createIcon, fillArtwork } from "./dom.js";
import { formatTime, songsCount, totalDuration } from "./format.js";
import { SharedPlaylistPlayer } from "./player.js";

const SHARE_TOKEN_PATTERN = /^[A-Za-z0-9_-]{22}$/;
const HTTP_NOT_FOUND = 404;

const page = {
  cover: document.getElementById("playlist-cover"),
  name: document.getElementById("playlist-name"),
  summary: document.getElementById("playlist-summary"),
  playAll: document.getElementById("play-all"),
  status: document.getElementById("playlist-status"),
  trackList: document.getElementById("track-list"),
};

const player = new SharedPlaylistPlayer(
  {
    root: document.getElementById("player"),
    audio: document.getElementById("audio"),
    seek: document.getElementById("player-seek"),
    artwork: document.getElementById("player-artwork"),
    title: document.getElementById("player-title"),
    artist: document.getElementById("player-artist"),
    elapsed: document.getElementById("player-elapsed"),
    duration: document.getElementById("player-duration"),
    toggle: document.getElementById("player-toggle"),
    toggleIcon: document.getElementById("player-toggle-icon"),
    previous: document.getElementById("player-previous"),
    next: document.getElementById("player-next"),
  },
  {
    onLinksExpired: refreshTracks,
    onChange: highlightCurrentTrack,
    onError: (message) => showStatus(message, "circle-alert"),
  },
);

const shareToken = location.pathname.split("/").pop();

page.playAll.addEventListener("click", () => {
  clearStatus();
  player.playAt(0);
});

page.trackList.addEventListener("click", (event) => {
  const button = event.target.closest("[data-track-index]");
  if (button) {
    clearStatus();
    player.playAt(Number(button.dataset.trackIndex));
  }
});

showPlaylist();

async function showPlaylist() {
  showStatus("Загружаем плейлист…", "loader-circle");
  let playlist;
  try {
    playlist = await loadPlaylist();
  } catch (error) {
    showStatus(error.message, "circle-alert");
    return;
  }
  renderPlaylist(playlist);
  player.setTracks(playlist.tracks, playlist.name);
  if (playlist.tracks.length === 0) {
    showStatus("В плейлисте пока нет песен.", "music");
  } else {
    clearStatus();
  }
}

/** Свежие подписанные ссылки для плеера: старые истекают через несколько часов. */
async function refreshTracks() {
  const playlist = await loadPlaylist();
  renderPlaylist(playlist);
  player.setTracks(playlist.tracks, playlist.name);
  highlightCurrentTrack(player.currentIndex, player.isPlaying);
}

async function loadPlaylist() {
  if (!SHARE_TOKEN_PATTERN.test(shareToken)) {
    throw new Error("Ссылка неполная: скопируйте её целиком ещё раз.");
  }
  const response = await fetch(`../api/v1/shared/playlists/${shareToken}`, {
    cache: "no-store",
  });
  if (response.status === HTTP_NOT_FOUND) {
    throw new Error("Ссылка не работает: плейлист удалён или владелец закрыл доступ.");
  }
  if (!response.ok) {
    throw new Error(`Не удалось загрузить плейлист: сервер ответил ${response.status}.`);
  }
  return response.json();
}

function renderPlaylist(playlist) {
  const seconds = playlist.tracks.reduce((sum, track) => sum + track.duration_seconds, 0);
  document.title = `${playlist.name} · Sonora`;
  page.name.textContent = playlist.name;
  page.summary.textContent = `${songsCount(playlist.track_count)} · ${totalDuration(seconds)}`;
  fillArtwork(page.cover, playlist.tracks.find((track) => track.artwork_url)?.artwork_url);
  page.playAll.disabled = playlist.tracks.length === 0;
  page.trackList.replaceChildren(...playlist.tracks.map(createTrackRow));
}

function createTrackRow(track, index) {
  const number = document.createElement("span");
  number.className = "track-number";
  number.textContent = String(index + 1);

  const artwork = document.createElement("span");
  artwork.className = "track-artwork";
  fillArtwork(artwork, track.artwork_url, { isLazy: true });

  const title = document.createElement("span");
  title.className = "track-title";
  title.textContent = track.title;
  const artist = document.createElement("span");
  artist.className = "track-artist";
  artist.textContent = track.artist;
  const text = document.createElement("span");
  text.className = "track-text";
  text.append(title, artist);

  const duration = document.createElement("span");
  duration.className = "track-duration";
  duration.textContent = formatTime(track.duration_seconds);

  const button = document.createElement("button");
  button.className = "track-button";
  button.type = "button";
  button.dataset.trackIndex = String(index);
  button.append(number, artwork, text, duration);

  const row = document.createElement("li");
  row.className = "track-row";
  row.append(button);
  return row;
}

function highlightCurrentTrack(currentIndex, isPlaying) {
  page.trackList.querySelectorAll(".track-row").forEach((row, index) => {
    const isCurrent = index === currentIndex;
    row.classList.toggle("is-current", isCurrent);
    row.classList.toggle("is-playing", isCurrent && isPlaying);
    const button = row.firstElementChild;
    if (isCurrent) {
      button.setAttribute("aria-current", "true");
    } else {
      button.removeAttribute("aria-current");
    }
  });
}

function showStatus(message, iconName) {
  const icon = createIcon(iconName, iconName === "loader-circle" ? "icon is-spinning" : "icon");
  const text = document.createElement("span");
  text.textContent = message;
  page.status.replaceChildren(icon, text);
  page.status.hidden = false;
}

function clearStatus() {
  page.status.replaceChildren();
  page.status.hidden = true;
}
