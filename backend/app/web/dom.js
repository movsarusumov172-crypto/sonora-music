const ICONS_URL = "../web/icons.svg";
const SVG_NAMESPACE = "http://www.w3.org/2000/svg";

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

export function iconURL(name) {
  return `${ICONS_URL}#${name}`;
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
  image.addEventListener("error", () => showArtworkPlaceholder(container), { once: true });
  if (isLazy) {
    // Песен может быть сотни, а сервер ограничивает частоту запросов: обложки грузим,
    // только когда строка показывается на экране.
    image.loading = "lazy";
  }
  image.src = artworkURL;
  container.replaceChildren(image);
}

function showArtworkPlaceholder(container) {
  container.replaceChildren(createIcon("music", "icon artwork-placeholder"));
}
