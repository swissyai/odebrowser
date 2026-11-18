#!/usr/bin/env python3
"""Generate the browser words that let an Ode Help answer lead the Command Bar.

An answer leads, above the search, only when the text is plainly about the
browser; one way is a browser word the answer itself holds. The words come
from the answers: a word a live card is about, in its title, names or
questions, that the cards' own prose writes as an ordinary lowercase word more
often than with a capital, so a product's name such as Gmail or ChatGPT is
left out, and that is rare in ordinary English: every form of it the cards
use, and the bare stem where that is a word, appears fewer than about three
times in a million words (Zipf frequency below 3.5) in the wordfreq English
list, which blends web text, subtitles, news, books and social media. "sidebar"
and "favicon" qualify; "tab", "window" and "sleep", common in everyday
searches, do not. Words inside an address, as github.com, or after a shortcut
sign, as $yt, are not prose.

Run it after changing answers.json:

    uv run --no-project --with wordfreq==3.1.1 python Scripts/generate-answer-vocabulary.py
"""

from __future__ import annotations

import json
from pathlib import Path
import re
import unicodedata

from wordfreq import zipf_frequency

REPOSITORY_ROOT = Path(__file__).resolve().parent.parent
ANSWERS = REPOSITORY_ROOT / "OdeCore" / "src" / "OdeCore" / "Domain" / "Answers" / "answers.json"
OUTPUT = ANSWERS.with_name("vocabulary.json")
RARE = 3.5

# The endings AnswerText.Stem cuts, longest first, so the forms of a word meet as the index reads them.
ENDINGS = (("sses", "ss"), ("ies", "y"), ("ing", ""), ("ed", ""), ("es", ""), ("s", ""))


def stem(word: str) -> str:
    """`word` cut to its stem as AnswerText.Stem cuts it."""
    for ending, replacement in ENDINGS:
        if word.endswith(ending) and len(word) - len(ending) >= 3:
            word = word[: len(word) - len(ending)] + replacement
            break
    if len(word) > 3 and word[-1] == word[-2] and word[-1].isalpha() and word[-1] not in "lsz":
        word = word[:-1]
    if len(word) > 3 and word[-1] == "e":
        word = word[:-1]
    return word


def words(text: str) -> list[str]:
    """`text` folded and split as AnswerText folds and splits it."""
    folded = "".join(c for c in unicodedata.normalize("NFKD", text.lower()) if not unicodedata.combining(c))
    return re.findall(r"[0-9a-z@$%]+", re.sub("['’‘]", "", folded))


def spans(card: dict) -> list[tuple[str, int]]:
    """A card's prose, each part with how many leading words to skip: the first word of a title, step, note or
    settings path part, which is capitalized as the start of a sentence, and none of an alias, which is a name."""
    prose = [card["title"], *card.get("steps", []), *([card["note"]] if card.get("note") else [])]
    parts = [(part, 1) for text in prose for part in re.split(r"(?<=[.!?:>])\s+", text)]
    return parts + [(alias, 0) for alias in card.get("aliases", [])]


def prose_words(span: str, skipped: int) -> list[str]:
    """The words of `span` past the first `skipped`, as written, outside addresses (github.com) and shortcuts ($yt)."""
    written = []
    for match in list(re.finditer(r"[A-Za-z0-9]+", span))[skipped:]:
        start, end = match.start(), match.end()
        if span[end:end + 1] == "." and span[end + 1:end + 2].isalnum() or start > 0 and span[start - 1] in "$@":
            continue
        written.append(match.group())
    return written


def prose_casing(cards: list[dict]) -> set[str]:
    """The words the cards' prose writes lowercase more often than capitalized."""
    lower: dict[str, int] = {}
    upper: dict[str, int] = {}
    for card in cards:
        for span, skipped in spans(card):
            for token in prose_words(span, skipped):
                counts = lower if token.islower() else upper if token[0].isupper() else None
                if counts is not None:
                    counts[token.lower()] = counts.get(token.lower(), 0) + 1
    return {word for word, count in lower.items() if count > upper.get(word, 0)}


def vocabulary(cards: list[dict]) -> list[str]:
    forms: dict[str, set[str]] = {}
    about: set[str] = set()
    for card in cards:
        fields = [card["title"], *card.get("aliases", []), *card.get("questions", [])]
        about.update(stem(word) for text in fields for word in words(text))
        for text in fields + [*card.get("keywords", []), *card.get("steps", []), card.get("note", "")]:
            for word in words(text):
                forms.setdefault(stem(word), set()).add(word)
    lowercase = prose_casing(cards)
    chosen = []
    for base in sorted(about):
        written = sorted(word for word in lowercase if stem(word) == base)
        if not base.isalpha() or not written:
            continue
        surface = forms[base] | ({base} if zipf_frequency(base, "en") > 0 else set())
        if max(zipf_frequency(word, "en") for word in surface) < RARE:
            chosen.append(min(written, key=len))
    return chosen


def main() -> None:
    answers = json.loads(ANSWERS.read_text(encoding="utf-8"))
    live = [card for card in answers["cards"] if card.get("status") == "live"]
    output = {"schemaVersion": 1, "words": vocabulary(live)}
    OUTPUT.write_text(json.dumps(output, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"{len(output['words'])} browser words written to {OUTPUT.relative_to(REPOSITORY_ROOT)}")


if __name__ == "__main__":
    main()
