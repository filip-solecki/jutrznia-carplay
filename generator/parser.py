#!/usr/bin/env python3
"""
Parser for Internetowa Liturgia Godzin (brewiarz.pl) — Jutrznia (Lauds).
Zero external dependencies (Python 3 stdlib only).
"""

from __future__ import annotations

import datetime as dt
import hashlib
import html
import re
import urllib.error
import urllib.request
from dataclasses import dataclass, asdict
from typing import List, Optional

ROMAN_MONTHS = {
    1: "i", 2: "ii", 3: "iii", 4: "iv", 5: "v", 6: "vi",
    7: "vii", 8: "viii", 9: "ix", 10: "x", 11: "xi", 12: "xii",
}


@dataclass
class PrayerSegment:
    id: int
    section: str
    subsection: str
    display_text: str
    spoken_text: str
    sha256: str
    pause_after_ms: int = 700

    def to_dict(self) -> dict:
        return asdict(self)


@dataclass
class ParsedJutrznia:
    date: str
    liturgical_title: str
    source_url: str
    segments: List[PrayerSegment]

    @property
    def total_spoken_chars(self) -> int:
        return sum(len(s.spoken_text) for s in self.segments)

    @property
    def unique_spoken_chars(self) -> int:
        seen = set()
        total = 0
        for s in self.segments:
            if s.sha256 not in seen:
                seen.add(s.sha256)
                total += len(s.spoken_text)
        return total


def build_brewiarz_url(date: dt.date) -> str:
    month_roman = ROMAN_MONTHS[date.month]
    yy = f"{date.year % 100:02d}"
    ddmm = f"{date.day:02d}{date.month:02d}"
    return f"https://brewiarz.pl/{month_roman}_{yy}/{ddmm}/jutrznia.php3"


def fetch_html(url: str, timeout: int = 20) -> str:
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15"
        },
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        raw = resp.read()
    # brewiarz.pl uses ISO-8859-2 (or Windows-1250 for &#134; etc.)
    try:
        return raw.decode("iso-8859-2")
    except UnicodeDecodeError:
        return raw.decode("utf-8", errors="replace")


def _clean_whitespace(text: str) -> str:
    text = text.replace("\xa0", " ")
    text = re.sub(r"[ \t]+", " ", text)
    lines = [line.strip() for line in text.splitlines()]
    return "\n".join(line for line in lines if line)


def _strip_html(fragment: str) -> str:
    s = re.sub(r"<br\s*/?>", "\n", fragment, flags=re.I)
    s = re.sub(r"</?(?:p|div|tr|td|table|h\d)[^>]*>", "\n", s, flags=re.I)
    s = re.sub(r"<[^>]+>", "", s)
    s = html.unescape(s)
    # Fix Windows-1250 dagger character &#134; / \x86
    s = s.replace("\x86", "†")
    return _clean_whitespace(s)


def _remove_noise_blocks(raw_html: str) -> str:
    s = re.sub(r"<script.*?</script>", "", raw_html, flags=re.S | re.I)
    s = re.sub(r"<style.*?</style>", "", s, flags=re.S | re.I)
    # Remove Premium banners (background-color:#FAE6D2)
    s = re.sub(
        r'<div[^>]*background-color\s*:\s*#FAE6D2[^>]*>.*?</div>',
        "",
        s,
        flags=re.S | re.I,
    )
    # Remove LG page reference links (font-size:7.5pt)
    s = re.sub(
        r'<a[^>]*font-size\s*:\s*7\.5pt[^>]*>.*?</a>',
        "",
        s,
        flags=re.S | re.I,
    )
    # Remove whole red-styled rubric divs (e.g. "Modlitwę Pańską można poprzedzić krótką formułą.")
    s = re.sub(
        r'<div[^>]*style\s*=\s*["\'][^"\']*color\s*:\s*red[^"\']*["\'][^>]*>.*?</div>',
        "",
        s,
        flags=re.S | re.I,
    )
    # Remove "Na końcu tej pieśni nie mówi się Chwała Ojcu." (liturgical rubric after Dn 3)
    s = re.sub(
        r"(?:<font[^>]*>)?\s*(?:Na końcu tej pieśni\s+)?nie mówi się\s*(?:</font>)?\s*Chwała Ojcu\.?",
        "",
        s,
        flags=re.S | re.I,
    )
    # Remove "Powyższe teksty opuszcza się..." and "Modlitwę Pańską można poprzedzić..." rubrics
    s = re.sub(
        r"Powyższe teksty opuszcza się[^<]*",
        "",
        s,
        flags=re.I,
    )
    s = re.sub(
        r"Modlitwę Pańską można poprzedzić.*?(?:</div>|<br>)",
        "",
        s,
        flags=re.S | re.I,
    )
    # Remove priest-only blessing block, keeping solo/lay ending
    s = re.sub(
        r"Jeśli kapłan lub diakon przewodniczy.*?W razie nieobecności kapłana lub diakona[^<]*?(?:</font>)?(?:<br>)?",
        "",
        s,
        flags=re.S | re.I,
    )
    # Remove red labels like K., W., 1 ant., *, †, /
    s = re.sub(
        r"<font[^>]*color\s*=\s*[\"']?red[\"']?[^>]*>.*?</font>",
        " ",
        s,
        flags=re.S | re.I,
    )
    return s


FULL_GLORIA_PATRI = (
    "Chwała Ojcu i Synowi, i Duchowi Świętemu.\n"
    "Jak była na początku, teraz i zawsze,\n"
    "i na wieki wieków. Amen."
)

FULL_OJCZE_NASZ = (
    "Ojcze nasz, któryś jest w niebie,\n"
    "święć się imię Twoje;\n"
    "przyjdź królestwo Twoje;\n"
    "bądź wola Twoja jako w niebie, tak i na ziemi.\n"
    "Chleba naszego powszedniego daj nam dzisiaj;\n"
    "i odpuść nam nasze winy, jako i my odpuszczamy naszym winowajcom;\n"
    "i nie wódź nas na pokuszenie,\n"
    "ale nas zbaw ode złego."
)


def _expand_liturgical_abbreviations(text: str) -> str:
    """Expand common brewiarz.pl liturgical shorthands into full spoken/displayed prayer text."""
    stripped = text.strip()

    # Standalone abbreviated "Chwała Ojcu." / "Chwała Ojcu..."
    if re.fullmatch(r"Chwała\s+Ojcu(?:\s+i\s+Synowi)?[\.\u2026]*", stripped, flags=re.I):
        return FULL_GLORIA_PATRI

    # Standalone abbreviated "Ojcze nasz." / "Ojcze nasz..."
    if re.fullmatch(r"Ojcze\s+nasz[\.\u2026]*", stripped, flags=re.I):
        return FULL_OJCZE_NASZ

    # Abbreviated prayer conclusions
    s = re.sub(
        r"Przez\s+naszego\s+Pana(?:\s+Jezusa\s+Chrystusa)?\s*(?:\.\.\.|…|\.$)",
        "Przez naszego Pana Jezusa Chrystusa, Twojego Syna, który z Tobą żyje i króluje w jedności Ducha Świętego, Bóg, przez wszystkie wieki wieków. Amen.",
        stripped,
    )
    s = re.sub(
        r"Który\s+żyjesz\s+i\s+królujesz\s*(?:\.\.\.|…|\.$)",
        "Który żyjesz i królujesz z Bogiem Ojcem w jedności Ducha Świętego, Bóg, przez wszystkie wieki wieków. Amen.",
        s,
    )
    s = re.sub(
        r"Który\s+z\s+Tobą\s+żyje\s+i\s+króluje\s*(?:\.\.\.|…|\.$)",
        "Który z Tobą żyje i króluje w jedności Ducha Świętego, Bóg, przez wszystkie wieki wieków. Amen.",
        s,
    )
    return s


def _make_spoken(display_text: str) -> str:
    s = display_text
    # Remove liturgical pause/sign symbols so TTS reads smoothly
    s = re.sub(r"[*†‡/]", "", s)
    # Remove leading response markers if any survived
    s = re.sub(r"(?m)^(?:K\.|W\.|R\.|\d+\s+ant\.?|-)\s*", "", s)
    # Collapse newlines inside a stanza into natural speech pauses
    s = re.sub(r"\n+", " ", s)
    s = re.sub(r"\s+", " ", s).strip()
    # Clean stray punctuation spacing
    s = re.sub(r"\s+([,.;:!?])", r"\1", s)
    return s


def _make_display(text: str) -> str:
    s = text
    # Clean stray liturgical markers from display while keeping line breaks
    s = re.sub(r"\s*[*†‡/]\s*", " ", s)
    s = re.sub(r"(?m)^(?:K\.|W\.|R\.|\d+\s+ant\.?)\s*", "", s)
    lines = [re.sub(r"\s+", " ", l).strip() for l in s.splitlines()]
    lines = [l for l in lines if l and l not in {"-", "—"}]
    return "\n".join(lines)


def _extract_title(raw_html: str) -> str:
    m = re.search(r"<title>(.*?)</title>", raw_html, flags=re.S | re.I)
    if m:
        title = _strip_html(m.group(1)).replace("\n", " ")
        title = re.sub(r"^Internetowa Liturgia Godzin\s*[-–:]?\s*", "", title, flags=re.I)
        if title:
            return title.strip()
    return "Jutrznia"


def _split_into_chunks(lines: List[str], max_lines: int = 4, max_chars: int = 240) -> List[str]:
    """Group short prayer lines into comfortable 2-4 line stanzas for CarPlay display & TTS."""
    chunks: List[str] = []
    current: List[str] = []
    current_len = 0

    for line in lines:
        if not line:
            if current:
                chunks.append("\n".join(current))
                current = []
                current_len = 0
            continue

        if current and (len(current) >= max_lines or current_len + len(line) > max_chars):
            chunks.append("\n".join(current))
            current = []
            current_len = 0

        current.append(line)
        current_len += len(line)

    if current:
        chunks.append("\n".join(current))
    return chunks


def _parse_psalmodia(section_html: str) -> List[tuple[str, str, int]]:
    """
    Parse Psalmodia section preserving individual psalm/canticle titles and stanzas.
    Returns list of (subsection_title, raw_display_text, pause_after_ms).
    """
    items: List[tuple[str, str, int]] = []

    # Extract psalm/canticle headers before stripping red font
    # Pattern: <div align=center><font color=red><b>Psalm ...</b>...</font></div>
    header_pattern = re.compile(
        r"<div[^>]*align\s*=\s*[\"']?center[\"']?[^>]*>\s*<font[^>]*color\s*=\s*[\"']?red[\"']?[^>]*>(.*?)</font>\s*</div>",
        flags=re.S | re.I,
    )

    tokens: List[tuple[str, str]] = []  # ("header" | "body", content)
    last_end = 0
    for m in header_pattern.finditer(section_html):
        if m.start() > last_end:
            tokens.append(("body", section_html[last_end : m.start()]))
        hdr = _strip_html(m.group(1)).replace("\n", " — ")
        tokens.append(("header", hdr))
        last_end = m.end()
    if last_end < len(section_html):
        tokens.append(("body", section_html[last_end:]))

    current_sub = "Psalmodia"
    for kind, content in tokens:
        if kind == "header":
            current_sub = content
            continue

        cleaned = _remove_noise_blocks(content)
        # Split on double <br><br> or stanza boundaries
        # Also remove italicized short commentary under psalm title if preceded by margin-left:15pt
        cleaned = re.sub(
            r'<div[^>]*margin-left\s*:\s*15pt[^>]*>.*?</div>',
            "",
            cleaned,
            flags=re.S | re.I,
        )

        # Split by double breaks into paragraphs/antiphons
        raw_blocks = re.split(r"<br\s*/?>\s*<br\s*/?>", cleaned, flags=re.I)
        for block in raw_blocks:
            text = _make_display(_strip_html(block))
            if not text or len(text) < 4:
                continue
            lines = text.splitlines()
            for chunk in _split_into_chunks(lines, max_lines=4, max_chars=230):
                items.append((current_sub, chunk, 750))

    return items


def parse_jutrznia_html(raw_html: str, date: dt.date, source_url: str = "") -> ParsedJutrznia:
    title = _extract_title(raw_html)

    # Locate section anchors in order
    anchor_defs = [
        ("hymn", "Hymn"),
        ("psalm", "Psalmodia"),
        ("czyt", "Czytanie"),
        ("resp", "Responsorium"),
        ("piesn", "Pieśń Zachariasza"),
        ("prosby", "Prośby"),
        ("dalej", "Ojcze nasz"),
        ("modl", "Modlitwa"),
    ]

    positions: List[tuple[int, str, str]] = []
    for key, label in anchor_defs:
        m = re.search(rf'<a\s+name\s*=\s*["\']?{key}["\']?', raw_html, flags=re.I)
        if m:
            positions.append((m.start(), key, label))
    positions.sort(key=lambda x: x[0])

    # Find start of Wstęp ("Boże, wejrzyj..." or "Panie, otwórz...")
    intro_match = re.search(r"Boże,\s*wejrzyj|Panie,\s*otwórz", raw_html, flags=re.I)
    intro_start = intro_match.start() if intro_match else 0

    # Find end of prayer (before footer navigation links to wezw.php3 / godzczyt.php3)
    footer_match = re.search(r'<a\s+href\s*=\s*["\']?wezw\.php3', raw_html, flags=re.I)
    body_end = footer_match.start() if footer_match else len(raw_html)
    # Filter out any anchors past body_end, and make sure modl is before body_end
    if footer_match and positions and positions[-1][0] > body_end:
        # Footer appeared earlier (e.g. top nav); search for the LAST occurrence of wezw.php3
        matches = list(re.finditer(r'<a\s+href\s*=\s*["\']?wezw\.php3', raw_html, flags=re.I))
        body_end = matches[-1].start() if matches else len(raw_html)

    sections: List[tuple[str, str, str]] = []  # (key, label, html_slice)
    if positions and intro_start < positions[0][0]:
        sections.append(("wstep", "Wstęp", raw_html[intro_start : positions[0][0]]))

    for idx, (pos, key, label) in enumerate(positions):
        end_pos = positions[idx + 1][0] if idx + 1 < len(positions) else body_end
        sections.append((key, label, raw_html[pos:end_pos]))

    segments: List[PrayerSegment] = []
    seg_id = 1

    def add_segment(section: str, subsection: str, display: str, pause_ms: int = 700) -> None:
        nonlocal seg_id
        display_clean = _expand_liturgical_abbreviations(_make_display(display))
        spoken_clean = _make_spoken(display_clean)
        if not spoken_clean or len(spoken_clean) < 3:
            return
        digest = hashlib.sha256(spoken_clean.encode("utf-8")).hexdigest()[:16]
        segments.append(
            PrayerSegment(
                id=seg_id,
                section=section,
                subsection=subsection,
                display_text=display_clean,
                spoken_text=spoken_clean,
                sha256=digest,
                pause_after_ms=pause_ms,
            )
        )
        seg_id += 1

    for key, label, sec_html in sections:
        if key == "psalm":
            for sub, chunk, pause_ms in _parse_psalmodia(sec_html):
                add_segment(label, sub, chunk, pause_ms)
            continue

        cleaned = _remove_noise_blocks(sec_html)
        # Split on double line breaks to preserve stanzas / petitions
        raw_blocks = re.split(r"<br\s*/?>\s*<br\s*/?>", cleaned, flags=re.I)
        for block in raw_blocks:
            text = _make_display(_strip_html(block))
            if not text:
                continue
            lines = text.splitlines()
            max_lines = 4 if key in {"hymn", "piesn", "dalej"} else 5
            pause = 1100 if key in {"czyt", "modl"} else 750
            for chunk in _split_into_chunks(lines, max_lines=max_lines, max_chars=260):
                add_segment(label, label, chunk, pause)

    return ParsedJutrznia(
        date=date.isoformat(),
        liturgical_title=title,
        source_url=source_url,
        segments=segments,
    )


def list_day_variants(date: dt.date) -> List[dict]:
    """
    Return all available liturgical variants for `date` on brewiarz.pl.
    Each item: {code, label, isKrakow, isFerial, isDefault}.
    """
    month_roman = ROMAN_MONTHS[date.month]
    yy = f"{date.year % 100:02d}"
    ddmm = f"{date.day:02d}{date.month:02d}"
    index_url = f"https://brewiarz.pl/{month_roman}_{yy}/{ddmm}/index.php3"

    try:
        index_html = fetch_html(index_url)
    except Exception:
        return []

    variant_matches = list(
        re.finditer(
            rf'href=["\']?\.\./({ddmm}[a-z0-9]+)/index\.php3[^"\']*["\']?[^>]*>(.*?)</a>',
            index_html,
            flags=re.I | re.S,
        )
    )
    if not variant_matches:
        return []

    seen = set()
    items: List[dict] = []
    for m in variant_matches:
        code = m.group(1)
        if code in seen:
            continue
        seen.add(code)
        link_label = _strip_html(m.group(2)).replace("\n", " ").strip()
        ctx_start = max(0, m.start() - 180)
        ctx_end = min(len(index_html), m.end() + 250)
        context_plain = _strip_html(index_html[ctx_start:ctx_end]).lower()
        is_krakow = "krakow" in context_plain
        is_ferial = code.lower().endswith("p")
        items.append({
            "code": code,
            "label": link_label or code,
            "isKrakow": is_krakow,
            "isFerial": is_ferial,
            "isDefault": False,
        })

    # Determine default: Krakow priority, else ferial (`p`), else first
    default_idx = 0
    if any(i["isKrakow"] for i in items):
        default_idx = next(idx for idx, i in enumerate(items) if i["isKrakow"])
    elif any(i["isFerial"] for i in items):
        default_idx = next(idx for idx, i in enumerate(items) if i["isFerial"])
    if items:
        items[default_idx]["isDefault"] = True

    return items


def resolve_jutrznia_url(date: dt.date, preferred_variant: Optional[str] = None) -> tuple[str, str]:
    """
    Fetch Jutrznia HTML for `date`.
    If `preferred_variant` (e.g. `0912a`) is given, tries it first.
    Otherwise tries `{ddmm}/jutrznia.php3`, and on 404 resolves variants from `{ddmm}/index.php3`
    with Archidiecezja Krakowska priority, then ferial day (`{ddmm}p`).
    """
    month_roman = ROMAN_MONTHS[date.month]
    yy = f"{date.year % 100:02d}"

    if preferred_variant:
        pref_url = f"https://brewiarz.pl/{month_roman}_{yy}/{preferred_variant.strip()}/jutrznia.php3"
        try:
            return pref_url, fetch_html(pref_url)
        except urllib.error.HTTPError:
            pass

    direct_url = build_brewiarz_url(date)
    try:
        return direct_url, fetch_html(direct_url)
    except urllib.error.HTTPError as e:
        if e.code != 404:
            raise

    variants = list_day_variants(date)
    # Order: default first, then Krakow, then ferial, then rest
    ordered = sorted(
        variants,
        key=lambda v: (0 if v["isDefault"] else 1, 0 if v["isKrakow"] else 1, 0 if v["isFerial"] else 1),
    )

    for v in ordered:
        candidate = f"https://brewiarz.pl/{month_roman}_{yy}/{v['code']}/jutrznia.php3"
        try:
            return candidate, fetch_html(candidate)
        except urllib.error.HTTPError:
            continue

    raise RuntimeError(f"Could not resolve Jutrznia URL for {date.isoformat()} (tried {direct_url} and variants {[v['code'] for v in ordered]})")


def parse_wezwanie_html(raw_html: str) -> List[PrayerSegment]:
    """
    Parse brewiarz.pl `wezw.php3` (Wezwanie / Invitatory) into clean PrayerSegments.
    Starts with 'Panie, otwórz wargi moje.' and stops before the closing rubric.
    """
    start_m = re.search(r"Panie,\s*otwórz\s*wargi", raw_html, flags=re.I)
    if not start_m:
        return []
    body = raw_html[start_m.start():]
    # Stop before closing rubric ("Jeśli psalm Wezwania..." or footer nav)
    end_m = re.search(
        r"Jeśli\s+psalm\s+Wezwania|godzczyt\.php3|jutrznia\.php3",
        body,
        flags=re.I,
    )
    if end_m:
        body = body[:end_m.start()]

    # Extract psalm header if present (e.g. Psalm 95 / Psalm 100)
    hdr_m = re.search(
        r"<div[^>]*align\s*=\s*[\"']?center[\"']?[^>]*>\s*<font[^>]*color\s*=\s*[\"']?red[\"']?[^>]*>(.*?)</font>\s*</div>",
        body,
        flags=re.S | re.I,
    )
    psalm_title = _strip_html(hdr_m.group(1)).replace("\n", " — ") if hdr_m else "Wezwanie"

    # Remove short italic quote under psalm title
    body = re.sub(r'<div[^>]*margin-left\s*:\s*15pt[^>]*>.*?</div>', "", body, flags=re.S | re.I)
    cleaned = _remove_noise_blocks(body)

    # Split by closing </div> blocks so opening versicle, antiphons, and stanzas stay distinct
    raw_blocks = re.split(r"</div>|<br\s*/?>\s*<br\s*/?>", cleaned, flags=re.I)
    segments: List[PrayerSegment] = []
    seg_id = 1
    in_psalm = False

    for block in raw_blocks:
        text = _expand_liturgical_abbreviations(_make_display(_strip_html(block)))
        if not text or len(text) < 4:
            continue
        # Merge the opening 2-line versicle ("Panie, otwórz..." + "A usta moje...")
        if segments and "Panie, otwórz wargi" in segments[-1].display_text and "A usta moje" in text:
            combined = segments[-1].display_text + "\n" + text
            spoken = _make_spoken(combined)
            segments[-1] = PrayerSegment(
                id=segments[-1].id,
                section="Wezwanie",
                subsection="Wezwanie",
                display_text=combined,
                spoken_text=spoken,
                sha256=hashlib.sha256(spoken.encode("utf-8")).hexdigest()[:16],
                pause_after_ms=900,
            )
            in_psalm = True
            continue

        sub = psalm_title if in_psalm else "Wezwanie"
        for chunk in _split_into_chunks(text.splitlines(), max_lines=4, max_chars=230):
            spoken = _make_spoken(chunk)
            if len(spoken) < 3:
                continue
            segments.append(
                PrayerSegment(
                    id=seg_id,
                    section="Wezwanie",
                    subsection=sub,
                    display_text=chunk,
                    spoken_text=spoken,
                    sha256=hashlib.sha256(spoken.encode("utf-8")).hexdigest()[:16],
                    pause_after_ms=750,
                )
            )
            seg_id += 1

    return segments


def fetch_and_parse(
    date: Optional[dt.date] = None,
    html_file: Optional[str] = None,
    preferred_variant: Optional[str] = None,
    include_wezwanie: bool = True,
) -> ParsedJutrznia:
    target_date = date or dt.date.today()
    if html_file:
        url = build_brewiarz_url(target_date)
        with open(html_file, "rb") as f:
            raw = f.read()
        try:
            raw_html = raw.decode("iso-8859-2")
        except UnicodeDecodeError:
            raw_html = raw.decode("utf-8", errors="replace")
    else:
        url, raw_html = resolve_jutrznia_url(target_date, preferred_variant=preferred_variant)

    parsed = parse_jutrznia_html(raw_html, target_date, source_url=url)

    # Liturgical rule: when Wezwanie precedes Jutrznia, omit Jutrznia's Wstęp ("Boże, wejrzyj...")
    if include_wezwanie and not html_file and url.endswith("/jutrznia.php3"):
        wezw_url = url.rsplit("/", 1)[0] + "/wezw.php3"
        try:
            wezw_html = fetch_html(wezw_url)
            wezw_segments = parse_wezwanie_html(wezw_html)
            if wezw_segments:
                jutrznia_without_wstep = [s for s in parsed.segments if s.section != "Wstęp"]
                combined = wezw_segments + jutrznia_without_wstep
                for i, seg in enumerate(combined, 1):
                    seg.id = i
                parsed.segments = combined
        except Exception as e:
            print(f"      [WARN] Could not attach Wezwanie ({wezw_url}): {e}", flush=True)

    return parsed
