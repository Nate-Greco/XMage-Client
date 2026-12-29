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
    mana_costs: str = "",
    rules: str = "",
) -> dict[str, object]:
    return {
        "NAME": name,
        "SETCODE": set_code,
        "CARDNUMBER": number,
        "MANACOSTS": mana_costs,
        "TYPES": types,
        "SUBTYPES": subtypes,
        "SUPERTYPES": "",
        "RARITY": rarity,
        "RULES": rules,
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
            raw_card("Hybrid Adept", "TST", "251", "Rare", types="Creature", mana_costs="{W/U}"),
            raw_card("Text Rune", "TST", "252", "Rare", types="Artifact", rules="When this enters, add {G}."),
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
                    6,
                )
                self.assertEqual(
                    database.execute("SELECT COUNT(*) FROM printings").fetchone()[0],
                    7,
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

                # Card colours and Commander colour identity are independent.
                self.assertEqual(
                    database.execute(
                        "SELECT COUNT(*) FROM card_colors WHERE card_id = ?",
                        ("Plains",),
                    ).fetchone()[0],
                    0,
                )
                self.assertEqual(
                    database.execute(
                        "SELECT color FROM card_color_identity WHERE card_id = ?",
                        ("Plains",),
                    ).fetchone()[0],
                    "White",
                )

                # A White card-colour filter must not match Plains.
                white_card_colours = database.execute(
                    """
                    SELECT card_id FROM card_colors
                    WHERE color = 'White'
                    """
                ).fetchall()
                self.assertNotIn(("Plains",), white_card_colours)

                # A White colour-identity filter must match Plains.
                white_identity_query = """
                    SELECT c.id FROM cards c
                    WHERE EXISTS (
                        SELECT 1 FROM card_color_identity ci
                        WHERE ci.card_id = c.id AND ci.color = 'White'
                    )
                """
                self.assertIn(
                    ("Plains",),
                    database.execute(white_identity_query).fetchall(),
                )

                # Hybrid mana symbols contribute both colours to identity.
                self.assertEqual(
                    database.execute(
                        "SELECT color FROM card_color_identity "
                        "WHERE card_id = ? ORDER BY color",
                        ("Hybrid Adept",),
                    ).fetchall(),
                    [("Blue",), ("White",)],
                )

                # Coloured mana symbols in rules text also contribute to identity.
                self.assertEqual(
                    database.execute(
                        "SELECT color FROM card_color_identity WHERE card_id = ?",
                        ("Text Rune",),
                    ).fetchone()[0],
                    "Green",
                )

                # Plains is colourless as a card, but not colourless in identity.
                colourless_cards = database.execute(
                    """
                    SELECT c.id FROM cards c
                    WHERE NOT EXISTS (
                        SELECT 1 FROM card_colors cc WHERE cc.card_id = c.id
                    )
                    """
                ).fetchall()
                self.assertIn(("Plains",), colourless_cards)

                colourless_identity = database.execute(
                    """
                    SELECT c.id FROM cards c
                    WHERE NOT EXISTS (
                        SELECT 1 FROM card_color_identity ci WHERE ci.card_id = c.id
                    )
                    """
                ).fetchall()
                self.assertNotIn(("Plains",), colourless_identity)
                self.assertIn(("Wastes",), colourless_identity)


                indexes = {
                    row[1]
                    for row in database.execute(
                        "PRAGMA index_list('printings')"
                    ).fetchall()
                }
                self.assertIn("idx_printings_set", indexes)
                self.assertIn("idx_printings_rarity", indexes)

    def test_canonical_printing_override_replaces_source_set_rows(self) -> None:
        source_cards = [
            raw_card("Hulking Raptor", "PMEI", "2026-9", "Mythic"),
            raw_card("Hulking Raptor", "PMEI", "2026-7", "Rare"),
            raw_card("Hulking Raptor", "TST", "3", "Uncommon"),
            raw_card("Another Creature", "PMEI", "2026-9", "Mythic"),
        ]

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "cards.json"
            destination = root / "cards.sqlite"
            source.write_text(json.dumps(source_cards), encoding="utf-8")

            build_card_database.build_database(source, destination)

            with sqlite3.connect(destination) as database:
                self.assertEqual(
                    database.execute(
                        "SELECT COUNT(*) FROM cards WHERE id = ?",
                        ("Hulking Raptor",),
                    ).fetchone()[0],
                    1,
                )
                self.assertEqual(
                    database.execute(
                        "SELECT set_code, card_number, rarity_normalized "
                        "FROM printings WHERE card_id = ? ORDER BY set_code, card_number",
                        ("Hulking Raptor",),
                    ).fetchall(),
                    [("PMEI", "2026-7", "Rare"), ("TST", "3", "Uncommon")],
                )
                # The canonical override is scoped to one card, not the whole set.
                self.assertEqual(
                    database.execute(
                        "SELECT set_code, card_number FROM printings WHERE card_id = ?",
                        ("Another Creature",),
                    ).fetchall(),
                    [("PMEI", "2026-9")],
                )

        self.assertTrue(build_card_database.has_canonical_printing_override(
            "HULKING RAPTOR",
            "pmei",
        ))
        self.assertFalse(build_card_database.has_canonical_printing_override(
            "Another Creature",
            "PMEI",
        ))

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
