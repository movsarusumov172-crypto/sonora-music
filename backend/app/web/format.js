const SECONDS_PER_MINUTE = 60;
const SECONDS_PER_HOUR = 3600;

/** «3:07» или «1:02:45». */
export function formatTime(totalSeconds) {
  const seconds = Number.isFinite(totalSeconds) ? Math.max(0, Math.floor(totalSeconds)) : 0;
  const hours = Math.floor(seconds / SECONDS_PER_HOUR);
  const minutes = Math.floor((seconds % SECONDS_PER_HOUR) / SECONDS_PER_MINUTE);
  const restSeconds = String(seconds % SECONDS_PER_MINUTE).padStart(2, "0");
  if (hours > 0) {
    return `${hours}:${String(minutes).padStart(2, "0")}:${restSeconds}`;
  }
  return `${minutes}:${restSeconds}`;
}

/** «1 песня», «3 песни», «11 песен». */
export function songsCount(count) {
  const lastTwo = count % 100;
  const last = count % 10;
  if (last === 1 && lastTwo !== 11) {
    return `${count} песня`;
  }
  if (last >= 2 && last <= 4 && (lastTwo < 12 || lastTwo > 14)) {
    return `${count} песни`;
  }
  return `${count} песен`;
}

/** «47 мин» или «2 ч 05 мин» — общая длительность плейлиста. */
export function totalDuration(totalSeconds) {
  const minutes = Math.round(totalSeconds / SECONDS_PER_MINUTE);
  const hours = Math.floor(minutes / 60);
  if (hours === 0) {
    return `${minutes} мин`;
  }
  return `${hours} ч ${String(minutes % 60).padStart(2, "0")} мин`;
}
