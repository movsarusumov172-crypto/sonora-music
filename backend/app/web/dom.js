const SVG_NAMESPACE = "http://www.w3.org/2000/svg";
// Сервер ограничивает частоту запросов с одного адреса (nginx отвечает 429). Повтор
// откладываем на случайное время, чтобы обложки не пришли снова одной пачкой.
const ARTWORK_RETRY_MIN_DELAY_MS = 1500;
const ARTWORK_RETRY_SPREAD_MS = 2500;

/** Декоративная иконка из спрайта: рядом всегда есть текст или aria-label. */
export function createIcon(name, className = "icon") {
  const svg = document.createElementNS(SVG_NAMESPACE, "svg");
  svg.setAttribute("class", className);
  svg.setAttribute("aria-hidden", "true");
  const use = document.createElementNS(SVG_NAMESPACE, "use");
  use.setAttribute("href", iconURL(name));
  svg.append(use);
  return svg;
}

/** Ссылка на иконку из спрайта внутри страницы (templates/share.html). */
export function iconURL(name) {
  return `#${name}`;
}

/** Обложка песни; без обложки — значок ноты. Заменяет содержимое контейнера. */
export function fillArtwork(container, artworkURL, { isLazy = false } = {}) {
  if (!artworkURL) {
    showArtworkPlaceholder(container);
    return;
  }
  const image = document.createElement("img");
  image.alt = "";
  image.decoding = "async";
  image.addEventListener(
    "error",
    () => {
      const delay = ARTWORK_RETRY_MIN_DELAY_MS + Math.random() * ARTWORK_RETRY_SPREAD_MS;
      setTimeout(() => retryArtwork(image, container, artworkURL), delay);
    },
    { once: true },
  );
  if (isLazy) {
    // Песен может быть сотни, а сервер ограничивает частоту запросов: обложки грузим,
    // только когда строка показывается на экране.
    image.loading = "lazy";
  }
  image.src = artworkURL;
  container.replaceChildren(image);
}

function retryArtwork(image, container, artworkURL) {
  if (!image.isConnected) {
    return;
  }
  image.addEventListener("error", () => showArtworkPlaceholder(container), { once: true });
  // Ошибочный ответ браузер не кеширует: тот же адрес запрашивается заново.
  image.src = artworkURL;
}

function showArtworkPlaceholder(container) {
  container.replaceChildren(createIcon("music", "icon artwork-placeholder"));
}
