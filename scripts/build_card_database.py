#!/usr/bin/env python3
"""Build the bundled, indexed SQLite card database from XMage's cards.json."""

from __future__ import annotations

import argparse
import json
import os
import re
import sqlite3
import unicodedata
from pathlib import Path
from typing import Iterator, Any

CHUNK_SIZE = 1024 * 1024
CARD_FIELDS = (
    "NAME",
    "SETCODE",
    "ARTIST",
    "FLAVOR",
    "WATERMARK",
    "CARDNUMBER",
    "MANACOSTS",
    "MANAVALUE",
    "TYPES",
    "SUBTYPES",
    "SUPERTYPES",
    "POWER",
    "TOUGHNESS",
    "STARTINGLOYALTY",
    "STARTINGDEFENSE",
    "RARITY",
    "RULES",
    "BLACK",
    "BLUE",
    "GREEN",
    "RED",
    "WHITE",
)


def normalized_text(value: str) -> str:
    decomposed = unicodedata.normalize("NFD", value).casefold()
    return "".join(character for character in decomposed if not unicodedata.combining(character))

# Correct the source printing group before it reaches cards.sqlite.
# Every source row for this card/set is replaced by this exact canonical printing.
CANONICAL_PRINTINGS = {
    ("hulking raptor", "pmei"): ("2026-7", "Rare"),
}


def has_canonical_printing_override(name: str, set_code: str) -> bool:
    return (
        normalized_text(name),
        set_code.strip().casefold(),
    ) in CANONICAL_PRINTINGS


def trigrams(value: str) -> set[str]:
    characters = list(value)
    if len(characters) < 3:
        return set()
    return {"".join(characters[index:index + 3]) for index in range(len(characters) - 2)}


def normalized_rarity(value: str) -> str:
    raw = value.strip().lower()
    if raw == "common":
        return "Common"
    if raw == "uncommon":
        return "Uncommon"
    if raw == "rare":
        return "Rare"
    if raw in {"mythic", "mythic rare", "mythicrare"}:
        return "Mythic Rare"
    if raw in {"special", "bonus", "timeshifted"}:
        return "Special"
    return value.strip().title()


def split_xmage_values(value: str | None) -> list[str]:
    if not value:
        return []
    return [part for part in value.split("@@@") if part]


COLOR_SYMBOLS = {
    "W": "White",
    "U": "Blue",
    "B": "Black",
    "R": "Red",
    "G": "Green",
}
MANA_SYMBOL_PATTERN = re.compile(r"\{([^{}]+)\}")


def card_color_identity(raw: dict[str, Any]) -> list[str]:
    """Return Commander colour identity, not the card's colours or its mana output."""
    identity = {
        color
        for key, color in (
            ("WHITE", "White"),
            ("BLUE", "Blue"),
            ("BLACK", "Black"),
            ("RED", "Red"),
            ("GREEN", "Green"),
        )
        if raw.get(key) is True
    }

    # Mana symbols in the mana cost and rules text contribute to colour identity.
    for field in ("MANACOSTS", "RULES"):
        text = str(raw.get(field) or "")
        for symbol in MANA_SYMBOL_PATTERN.findall(text):
            identity.update(
                COLOR_SYMBOLS[character]
                for character in symbol.upper()
                if character in COLOR_SYMBOLS
            )

    # A basic land type gives the corresponding colour identity through its
    # intrinsic mana ability, even though the land itself is colourless.
    basic_land_identity = {
        "plains": "White",
        "island": "Blue",
        "swamp": "Black",
        "mountain": "Red",
        "forest": "Green",
    }
    identity.update(
        basic_land_identity[subtype.casefold()]
        for subtype in split_xmage_values(raw.get("SUBTYPES"))
        if subtype.casefold() in basic_land_identity
    )

    return sorted(identity)


def iter_json_array(path: Path) -> Iterator[dict[str, Any]]:
    """Stream a top-level JSON array without loading the 93 MB file into memory."""
    decoder = json.JSONDecoder()

    with path.open("r", encoding="utf-8-sig") as source:
        first = source.read(1)
        while first and first.isspace():
            first = source.read(1)
        if first != "[":
            raise ValueError("cards.json must contain a top-level JSON array.")

        buffer = ""
        position = 0

        while True:
            if position > CHUNK_SIZE:
                buffer = buffer[position:]
                position = 0

            while position < len(buffer) and buffer[position].isspace():
                position += 1

            if position >= len(buffer):
                chunk = source.read(CHUNK_SIZE)
                if not chunk:
                    raise ValueError("Unexpected end of cards.json.")
                buffer += chunk
                continue

            character = buffer[position]
            if character == "]":
                return
            if character == ",":
                position += 1
                continue

            try:
                item, end_position = decoder.raw_decode(buffer, position)
            except json.JSONDecodeError:
                chunk = source.read(CHUNK_SIZE)
                if not chunk:
                    raise
                buffer += chunk
                continue

            if not isinstance(item, dict):
                raise ValueError("Every cards.json array entry must be an object.")

            position = end_position
            yield item


def build_database(source_path: Path, output_path: Path) -> None:
    output_path.parent.mkdir(parents=True, exist_ok=True)

    newest_input = max(source_path.stat().st_mtime_ns, Path(__file__).stat().st_mtime_ns)
    if output_path.exists() and output_path.stat().st_mtime_ns >= newest_input:
        print(f"Card database is up to date: {output_path}")
        return

    temporary_path = output_path.with_suffix(output_path.suffix + ".building")
    temporary_path.unlink(missing_ok=True)

    connection = sqlite3.connect(temporary_path)
    try:
        connection.execute("PRAGMA journal_mode = OFF")
        connection.execute("PRAGMA synchronous = OFF")
        connection.execute("PRAGMA temp_store = MEMORY")
        connection.execute("PRAGMA page_size = 4096")

        connection.executescript(
            """
            CREATE TABLE cards (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                name_folded TEXT NOT NULL,
                raw_json TEXT NOT NULL
            );

            CREATE TABLE printings (
                id INTEGER PRIMARY KEY,
                card_id TEXT NOT NULL,
                set_code TEXT NOT NULL,
                card_number TEXT NOT NULL,
                rarity TEXT NOT NULL,
                rarity_normalized TEXT NOT NULL,
                is_night_card INTEGER NOT NULL
            );

            CREATE TABLE card_types (
                card_id TEXT NOT NULL,
                type TEXT NOT NULL COLLATE NOCASE,
                PRIMARY KEY (card_id, type)
            ) WITHOUT ROWID;

            CREATE TABLE card_colors (
                card_id TEXT NOT NULL,
                color TEXT NOT NULL COLLATE NOCASE,
                PRIMARY KEY (card_id, color)
            ) WITHOUT ROWID;

            CREATE TABLE card_name_trigrams (
                trigram TEXT NOT NULL,
                card_id TEXT NOT NULL,
                PRIMARY KEY (trigram, card_id)
            ) WITHOUT ROWID;

            CREATE TABLE card_color_identity (
                card_id TEXT NOT NULL,
                color TEXT NOT NULL COLLATE NOCASE,
                PRIMARY KEY (card_id, color)
            ) WITHOUT ROWID;
            """
        )

        seen_names: set[str] = set()
        card_count = 0
        printing_count = 0

        with connection:
            for raw in iter_json_array(source_path):
                if raw.get("NIGHTCARD") is True or raw.get("SPLITCARDHALF") is True:
                    continue

                name = str(raw.get("NAME") or "").strip()
                if not name:
                    continue

                if name not in seen_names:
                    seen_names.add(name)
                    folded_name = normalized_text(name)
                    connection.execute(
                        "INSERT INTO cards (id, name, name_folded, raw_json) VALUES (?, ?, ?, ?)",
                        (
                            name,
                            name,
                            folded_name,
                            json.dumps(
                                {key: raw[key] for key in CARD_FIELDS if key in raw},
                                ensure_ascii=False,
                                separators=(",", ":"),
                            ),
                        ),
                    )

                    connection.executemany(
                        "INSERT OR IGNORE INTO card_types (card_id, type) VALUES (?, ?)",
                        ((name, card_type) for card_type in split_xmage_values(raw.get("TYPES"))),
                    )

                    identity_colors = card_color_identity(raw)
                    connection.executemany(
                        "INSERT OR IGNORE INTO card_color_identity (card_id, color) VALUES (?, ?)",
                        ((name, color) for color in identity_colors),
                    )

                    colors = [
                        color
                        for key, color in (
                            ("WHITE", "White"),
                            ("BLUE", "Blue"),
                            ("BLACK", "Black"),
                            ("RED", "Red"),
                            ("GREEN", "Green"),
                        )
                        if raw.get(key) is True
                    ]
                    connection.executemany(
                        "INSERT OR IGNORE INTO card_colors (card_id, color) VALUES (?, ?)",
                        ((name, color) for color in colors),
                    )

                    connection.executemany(
                        "INSERT OR IGNORE INTO card_name_trigrams (trigram, card_id) VALUES (?, ?)",
                        ((gram, name) for gram in trigrams(folded_name)),
                    )
                    card_count += 1

                set_code = str(raw.get("SETCODE") or "")
                if has_canonical_printing_override(name, set_code):
                    continue

                rarity = str(raw.get("RARITY") or "")
                connection.execute(
                    """
                    INSERT INTO printings (
                        card_id, set_code, card_number, rarity,
                        rarity_normalized, is_night_card
                    ) VALUES (?, ?, ?, ?, ?, ?)
                    """,
                    (
                        name,
                        str(raw.get("SETCODE") or ""),
                        str(raw.get("CARDNUMBER") or ""),
                        rarity,
                        normalized_rarity(rarity),
                        1 if raw.get("NIGHTCARD") is True else 0,
                    ),
                )
                printing_count += 1

            # Reinsert the canonical printing once, regardless of which rows
            # the upstream source currently associates with this card/set.
            for (normalized_name, set_code), (card_number, rarity) in CANONICAL_PRINTINGS.items():
                card_id = next(
                    (
                        candidate
                        for candidate in seen_names
                        if normalized_text(candidate) == normalized_name
                    ),
                    None,
                )
                if card_id is None:
                    # Small isolated builder fixtures may not include every
                    # application-specific canonical printing override.
                    continue

                connection.execute(
                    """
                    INSERT INTO printings (
                        card_id, set_code, card_number, rarity,
                        rarity_normalized, is_night_card
                    ) VALUES (?, ?, ?, ?, ?, 0)
                    """,
                    (card_id, set_code.upper(), card_number, rarity, normalized_rarity(rarity)),
                )
                printing_count += 1

        connection.executescript(
            """
            CREATE INDEX idx_cards_name ON cards(name COLLATE NOCASE);
            CREATE INDEX idx_printings_card ON printings(card_id, id);
            CREATE INDEX idx_printings_set ON printings(set_code, card_id);
            CREATE INDEX idx_printings_rarity ON printings(rarity_normalized, card_id);
            CREATE INDEX idx_card_types_type ON card_types(type, card_id);
            CREATE INDEX idx_card_colors_color ON card_colors(color, card_id);
            CREATE INDEX idx_card_color_identity_color ON card_color_identity(color, card_id);
            PRAGMA user_version = 3;
            """
        )
        connection.execute("PRAGMA optimize")
        integrity = connection.execute("PRAGMA integrity_check").fetchone()
        if not integrity or integrity[0] != "ok":
            raise RuntimeError(f"SQLite integrity check failed: {integrity}")

    finally:
        connection.close()

    os.replace(temporary_path, output_path)
    print(
        f"Built {output_path}: {card_count:,} unique cards, "
        f"{printing_count:,} printings, {output_path.stat().st_size:,} bytes"
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", required=True, type=Path, help="Path to XMage cards.json")
    parser.add_argument("--output", required=True, type=Path, help="Destination cards.sqlite path")
    arguments = parser.parse_args()
    build_database(arguments.input, arguments.output)


if __name__ == "__main__":
    main()
