"""Определение намерения пользователя по поисковому запросу.

Один и тот же запрос в YouTube означает разное: «трек» — это аудиоверсия, «remix» — переделка,
«phonk» — жанр, «клип» — видео. Ресолвер разбирает запрос на маркеры намерения и превращает
его в конкретный запрос к YouTube и план категорий поиска.

Правила:

- маркеры в самом запросе важнее режима по умолчанию: «drift phonk» — это phonk;
- режим, заданный клиентом, действует, если в запросе нет явного маркера;
- ничего не отбрасывается: широкий поиск идёт без ограничения `videoCategoryId`, поэтому
  записи с маленьких каналов, неофициальные версии и уникальные видео не теряются;
- каталоги не фильтруют друг друга: MusicBrainz дополняет выдачу YouTube, а не заменяет её.
"""

import re
from dataclasses import dataclass

#: Поддерживаемые режимы поиска.
SEARCH_MODES = ("all", "tracks", "remix", "slowed", "sped_up", "phonk", "videos")

#: Категории поиска: широкий — без ограничения категории YouTube, музыкальная — только музыка.
CATEGORY_WIDE = "wide"
CATEGORY_MUSIC = "music"

#: Маркеры намерения. Ключ — режим, значение — слова, которые его выдают.
#: Проверка идёт по словам запроса, многословные маркеры — по вхождению подстроки.
MODE_MARKERS: dict[str, tuple[str, ...]] = {
    "slowed": (
        "slowed",
        "slowed reverb",
        "reverb",
        "замедленная",
        "замедленный",
        "замедленно",
        "реверб",
        "медленная версия",
    ),
    "sped_up": (
        "sped up",
        "speed up",
        "spedup",
        "nightcore",
        "ускоренная",
        "ускоренно",
        "ускоренная версия",
        "ноайткор",
    ),
    "phonk": (
        "phonk",
        "drift phonk",
        "brazilian funk",
        "funk brasileiro",
        "фонк",
        "бразильский фанк",
        "фанк бразильский",
    ),
    "remix": (
        "remix",
        "rmx",
        "rework",
        "bootleg",
        "flip",
        "mashup",
        "ремикс",
        "рэмикс",
        "мэшап",
        "кавер",
        "cover",
    ),
    "videos": (
        "клип",
        "video",
        "official video",
        "концерт",
        "concert",
        "live",
        "живой",
        "performance",
    ),
    "tracks": (
        "трек",
        "песня",
        "song",
        "track",
        "audio",
        "аудио",
        "mp3",
        "wav",
        "flac",
        "минус",
        "instrumental",
    ),
}

#: Порядок проверки: более специфичные маркеры идут раньше.
_MARKER_ORDER = ("slowed", "sped_up", "phonk", "remix", "videos", "tracks")

#: План поиска по режиму: категории и термины, которые добавляются к запросу.
#: Вторая категория выполняется, только если первая дала мало результатов —
#: каждый вызов search.list стоит 100 единиц суточной квоты ключа.
MODE_PLAN: dict[str, tuple[tuple[str, tuple[str, ...]], ...]] = {
    "all": ((CATEGORY_WIDE, ()), (CATEGORY_MUSIC, ())),
    "tracks": ((CATEGORY_WIDE, ("audio",)), (CATEGORY_MUSIC, ("audio",))),
    "remix": ((CATEGORY_WIDE, ("remix",)), (CATEGORY_WIDE, ("mashup",))),
    "slowed": ((CATEGORY_WIDE, ("slowed", "reverb")), (CATEGORY_WIDE, ("slowed",))),
    "sped_up": ((CATEGORY_WIDE, ("sped up",)), (CATEGORY_WIDE, ("nightcore",))),
    "phonk": ((CATEGORY_WIDE, ("phonk",)), (CATEGORY_WIDE, ("brazilian funk",))),
    "videos": ((CATEGORY_WIDE, ("official video",)), (CATEGORY_MUSIC, ("official video",))),
}

_TOKEN_PATTERN = re.compile(r"[a-zа-я0-9]+")


@dataclass(frozen=True)
class SearchIntent:
    """Что поняли из запроса и как искать."""

    #: Итоговый режим поиска.
    mode: str
    #: Режим, заданный клиентом.
    requested_mode: str
    #: Режим, распознанный по словам запроса; `None`, если маркеров не было.
    detected_mode: str | None
    #: Исходный запрос пользователя.
    query: str
    #: Запрос к YouTube: исходный запрос плюс уточнения режима.
    youtube_query: str
    #: Категории поиска по порядку выполнения.
    categories: tuple[str, ...]
    #: Термины, добавленные к запросу.
    terms: tuple[str, ...]
    #: Язык запроса для `relevanceLanguage`.
    language: str

    @property
    def is_wide(self) -> bool:
        """Есть ли поиск без ограничения категории YouTube."""
        return CATEGORY_WIDE in self.categories


def normalize(text: str) -> str:
    """Нижний регистр, «ё» → «е» и единые пробелы."""
    return " ".join(text.lower().replace("ё", "е").split())


def detect_mode(query: str) -> str | None:
    """Режим, который пользователь назвал словами запроса, либо `None`."""
    text = normalize(query)
    tokens = set(_TOKEN_PATTERN.findall(text))
    for mode in _MARKER_ORDER:
        for marker in MODE_MARKERS[mode]:
            if " " in marker:
                if marker in text:
                    return mode
            elif marker in tokens:
                return mode
    return None


def detect_language(query: str) -> str:
    """Язык запроса: кириллица — русский, иначе английский."""
    text = normalize(query)
    if any("а" <= char <= "я" or char == "ё" for char in text):
        return "ru"
    if "русск" in text:
        return "ru"
    return "en"


def resolve(query: str, requested_mode: str = "all") -> SearchIntent:
    """Определяет намерение по запросу и режиму, заданному клиентом.

    Явные слова запроса важнее режима по умолчанию, но уступают явно выбранному
    в приложении режиму: если клиент попросил `remix`, то «drift phonk remix» ищется
    как ремикс.
    """
    requested = requested_mode if requested_mode in SEARCH_MODES else "all"
    detected = detect_mode(query)
    mode = requested if requested != "all" else (detected or "all")

    plan = MODE_PLAN[mode]
    categories = tuple(category for category, _ in plan)
    # Основная категория задаёт запрос; вторая подключается, только если результатов мало.
    terms = tuple(plan[0][1])

    youtube_query = build_query(query, terms)
    return SearchIntent(
        mode=mode,
        requested_mode=requested,
        detected_mode=detected,
        query=query.strip(),
        youtube_query=youtube_query,
        categories=categories,
        terms=terms,
        language=detect_language(query),
    )


def build_query(query: str, terms: tuple[str, ...]) -> str:
    """Запрос с уточнениями режима; уже названные слова не дублируются."""
    parts = [query.strip()]
    text = normalize(query)
    for term in terms:
        if term not in text:
            parts.append(term)
            text = f"{text} {normalize(term)}"
    return " ".join(part for part in parts if part)
