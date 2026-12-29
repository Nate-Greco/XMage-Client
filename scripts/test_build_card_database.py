#!/usr/bin/env python3
"""Small regression tests for the streamed SQLite card database builder."""

from __future__ import annotations

import json
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_card_database


def raw_card(
    name: str,
    set_code: str,
    number: str,
    rarity: str,
    *,
    types: str = "Creature",
    white: bool = False,
    blue: bool = False,
    red: bool = False,
    night: bool = False,
    split_half: bool = False,
    subtypes: str = "",
) -> dict[str, object]:
    return {
        "NAME": name,
        "SETCODE": set_code,
        "CARDNUMBER": number,
        "MANACOSTS": "",
        "TYPES": types,
        "SUBTYPES": subtypes,
        "SUPERTYPES": "",
        "RARITY": rarity,
        "RULES": "",
        "WHITE": white,
        "BLUE": blue,
        "BLACK": False,
        "RED": red,
        "GREEN": False,
        "NIGHTCARD": night,
        "SPLITCARDHALF": split_half,
    }


class CardDatabaseBuilderTests(unittest.TestCase):
    def test_builds_indexed_cards_and_preserves_printings(self) -> None:
        source_cards = [
            raw_card("Boros Recruit", "GTC", "10", "Common", white=True, red=True),
            raw_card("Boros Recruit", "RVR", "201", "Uncommon", white=True, red=True),
            raw_card("Blue Mage", "M21", "42", "Rare", types="Wizard@@@Creature", blue=True),
            raw_card("Wastes", "OGW", "183", "Common", types="Basic@@@Land"),
            raw_card("Plains", "TST", "250", "Common", types="Basic@@@Land", subtypes="Plains"),
            raw_card("Ignored Night Face", "MID", "1", "Rare", night=True),
            raw_card("Ignored Split Half", "MKM", "2", "Rare", split_half=True),
        ]

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "cards.json"
            destination = root / "cards.sqlite"
            source.write_text(json.dumps(source_cards), encoding="utf-8")

            build_card_database.build_database(source, destination)

            with sqlite3.connect(destination) as database:
                self.assertEqual(
                    database.execute("PRAGMA integrity_check").fetchone()[0],
                    "ok",
                )
                self.assertEqual(
                    database.execute("SELECT COUNT(*) FROM cards").fetchone()[0],
                    4,
                )
                self.assertEqual(
                    database.execute("SELECT COUNT(*) FROM printings").fetchone()[0],
                    5,
                )

                boros_printings = database.execute(
                    "SELECT set_code, rarity_normalized FROM printings "
                    "WHERE card_id = ? ORDER BY id",
                    ("Boros Recruit",),
                ).fetchall()
                self.assertEqual(
                    boros_printings,
                    [("GTC", "Common"), ("RVR", "Uncommon")],
                )

                self.assertEqual(
                    database.execute(
                        "SELECT COUNT(*) FROM card_colors "
                        "WHERE card_id = ? AND color IN (?, ?)",
                        ("Boros Recruit", "White", "Red"),
                    ).fetchone()[0],
                    2,
                )
                self.assertEqual(
                    database.execute(
                        "SELECT COUNT(*) FROM card_types "
                        "WHERE card_id = ? AND type = ? COLLATE NOCASE",
                        ("Blue Mage", "Wizard"),
                    ).fetchone()[0],
                    1,
                )

                stored_card_json = database.execute(
                    "SELECT raw_json FROM cards WHERE id = ?",
                    ("Boros Recruit",),
                ).fetchone()[0]
                stored_card = json.loads(stored_card_json)
                self.assertEqual(stored_card["NAME"], "Boros Recruit")
                self.assertNotIn("SPLITCARD", stored_card)
                self.assertGreater(
                    database.execute(
                        "SELECT COUNT(*) FROM card_name_trigrams "
                        "WHERE trigram = ? AND card_id = ?",
                        ("oro", "Boros Recruit"),
                    ).fetchone()[0],
                    0,
                )

                # Plains is colourless as a card, but produces white mana.
                self.assertEqual(
                    database.execute(
                        "SELECT COUNT(*) FROM card_colors WHERE card_id = ?",
                        ("Plains",),
                    ).fetchone()[0],
                    0,
                )
                self.assertEqual(
                    database.execute(
                        "SELECT color FROM card_mana_colors WHERE card_id = ?",
                        ("Plains",),
                    ).fetchone()[0],
                    "White",
                )
                self.assertEqual(
                    database.execute(
                        "SELECT COUNT(*) FROM card_types "
                        "WHERE card_id = ? AND type = ? COLLATE NOCASE",
                        ("Plains", "Land"),
                    ).fetchone()[0],
                    1,
                )
                self.assertEqual(
                    database.execute(
                        "SELECT COUNT(*) FROM card_name_trigrams "
                        "WHERE trigram IN (?, ?, ?, ?) AND card_id = ?",
                        ("pla", "lai", "ain", "ins", "Plains"),
                    ).fetchone()[0],
                    4,
                )

                # The actual indexed substring query must return Plains.
                plains_grams = sorted(
                    build_card_database.trigrams(
                        build_card_database.normalized_text("Plains")
                    )
                )
                placeholders = ", ".join("?" for _ in plains_grams)
                plains_query = f"""
                    SELECT c.id
                    FROM cards c
                    WHERE c.id IN (
                        SELECT card_id
                        FROM card_name_trigrams
                        WHERE trigram IN ({placeholders})
                        GROUP BY card_id
                        HAVING COUNT(DISTINCT trigram) = ?
                    )
                    AND instr(c.name_folded, ?) > 0
                """
                self.assertEqual(
                    database.execute(
                        plains_query,
                        (*plains_grams, len(plains_grams), "plains"),
                    ).fetchall(),
                    [("Plains",)],
                )

                # White mana production and colourless card status are separate.
                white_mana_query = """
                    SELECT c.id FROM cards c
                    WHERE EXISTS (
                        SELECT 1 FROM card_colors cc
                        WHERE cc.card_id = c.id AND cc.color = 'White'
                    )
                    OR EXISTS (
                        SELECT 1 FROM card_mana_colors cmc
                        WHERE cmc.card_id = c.id AND cmc.color = 'White'
                    )
                """
                self.assertIn(
                    ("Plains",),
                    database.execute(white_mana_query).fetchall(),
                )

                self.assertIn(
                    ("Plains",),
                    database.execute(
                        """
                        SELECT c.id FROM cards c
                        WHERE NOT EXISTS (
                            SELECT 1 FROM card_colors cc WHERE cc.card_id = c.id
                        )
                        """
                    ).fetchall(),
                )


                indexes = {
                    row[1]
                    for row in database.execute(
                        "PRAGMA index_list('printings')"
                    ).fetchall()
                }
                self.assertIn("idx_printings_set", indexes)
                self.assertIn("idx_printings_rarity", indexes)

    def test_streaming_parser_handles_a_large_json_string(self) -> None:
        large_rules = "A" * (2 * 1024 * 1024)
        payload = [raw_card("Large Text Card", "TST", "1", "Rare")]
        payload[0]["RULES"] = large_rules

        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "cards.json"
            source.write_text(json.dumps(payload), encoding="utf-8")
            parsed = list(build_card_database.iter_json_array(source))

        self.assertEqual(parsed[0]["RULES"], large_rules)


if __name__ == "__main__":
    unittest.main(verbosity=2)
