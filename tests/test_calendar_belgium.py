import datetime
import importlib.util
import re
import unittest
from pathlib import Path
from zoneinfo import ZoneInfo


REPO = Path(__file__).resolve().parents[1]
CALENDAR = REPO / "home/.config/waybar/scripts/calendar-belgium.py"


def load_module():
    spec = importlib.util.spec_from_file_location("calendar_belgium", CALENDAR)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


calendar = load_module()


def plain(text):
    return re.sub(r"<[^>]+>", "", text).replace("\u00a0", " ")


class CalendarHelperTests(unittest.TestCase):
    def test_easter_dates(self):
        self.assertEqual(calendar.get_easter(2024), datetime.date(2024, 3, 31))
        self.assertEqual(calendar.get_easter(2025), datetime.date(2025, 4, 20))
        self.assertEqual(calendar.get_easter(2026), datetime.date(2026, 4, 5))

    def test_belgian_holidays_for_2026(self):
        holidays = calendar.get_belgian_holidays(2026)
        expected = {
            datetime.date(2026, 1, 1): "New Year's Day (Nieuwjaar)",
            datetime.date(2026, 4, 6): "Easter Monday (Paasmaandag)",
            datetime.date(2026, 5, 1): "Labour Day (Dag van de Arbeid)",
            datetime.date(2026, 5, 14): "Ascension Day (O.L.V. Hemelvaart)",
            datetime.date(2026, 5, 25): "Whit Monday (Pinkstermaandag)",
            datetime.date(2026, 7, 21): "Belgian National Day (Nationale feestdag)",
            datetime.date(2026, 8, 15): "Assumption of Mary (Hemelvaart)",
            datetime.date(2026, 11, 1): "All Saints' Day (Allerheiligen)",
            datetime.date(2026, 11, 11): "Armistice Day (Wapenstilstand)",
            datetime.date(2026, 12, 25): "Christmas Day (Kerstmis)",
        }
        self.assertEqual(holidays, expected)

    def test_next_year_holidays_and_new_year_bootstrapping(self):
        easter_2027 = calendar.get_easter(2027)
        self.assertEqual(easter_2027, datetime.date(2027, 3, 28))
        holidays_2027 = calendar.get_belgian_holidays(2027)
        self.assertEqual(len(holidays_2027), 10)
        self.assertEqual(
            holidays_2027[datetime.date(2027, 1, 1)],
            "New Year's Day (Nieuwjaar)",
        )
        self.assertEqual(
            holidays_2027[datetime.date(2027, 12, 25)],
            "Christmas Day (Kerstmis)",
        )
        now = datetime.datetime(2027, 1, 1, 0, 0)
        tooltip = calendar.build_tooltip(now)
        text = plain(tooltip)
        self.assertIn("Year 2027", text)
        self.assertIn("Belgian Public Holidays", text)
        self.assertIn("New Year's Day (Nieuwjaar)", text)
        self.assertNotIn("\n\n", tooltip)

    def test_calendar_survives_future_year_and_leap_day_boundaries(self):
        dates = [
            datetime.datetime(year, 1, 1, 0, 0)
            for year in range(2024, 2033)
        ] + [
            datetime.datetime(year, 12, 31, 23, 59)
            for year in range(2024, 2033)
        ] + [
            datetime.datetime(2024, 2, 29, 12, 0),
            datetime.datetime(2028, 2, 29, 12, 0),
            datetime.datetime(2032, 2, 29, 12, 0),
        ]
        for now in dates:
            with self.subTest(now=now.isoformat()):
                tooltip = calendar.build_tooltip(now)
                self.assertIn(f"Year {now.year}", plain(tooltip))
                self.assertNotIn("\n\n", tooltip)
                self.assertIn("WORLD CLOCK", plain(tooltip))

    def test_compact_markup_preserves_tags_and_drops_blank_lines(self):
        result = calendar.compact_markup(
            "<span color='#fff'>Monday 1 January</span>\n\n<b>M T W</b>"
        )
        self.assertEqual(
            result,
            "<span color='#fff'>Monday\u00a01\u00a0January</span>\n"
            "<b>M\u00a0T\u00a0W</b>",
        )

    def test_display_text_format(self):
        now = datetime.datetime(2026, 12, 31, 21, 15, 33)
        self.assertEqual(
            calendar.display_text(now),
            "<span font_features='tnum'>🕒21:15:33 Thu31DecW53</span>",
        )

    def test_build_tooltip_contains_calendar_holidays_and_world_clock(self):
        now = datetime.datetime(2026, 12, 31, 12, 0, tzinfo=ZoneInfo("Europe/Brussels"))
        tooltip = calendar.build_tooltip(now)
        text = plain(tooltip)
        self.assertIn("Thursday 31 December 2026, 12:00", text)
        self.assertIn("Year 2026", text)
        for month in (
            "January", "February", "March", "April", "May", "June",
            "July", "August", "September", "October", "November", "December",
        ):
            self.assertIn(month, text)
        self.assertIn("Belgian Public Holidays", text)
        self.assertIn("Christmas Day (Kerstmis)", text)
        # Year-end must list next year's 1 January instead of leaving the
        # future section empty.
        self.assertIn("01 Jan: New Year's Day (Nieuwjaar) (in 1d)", text)
        # The passed 1 January must not duplicate the upcoming next-year entry.
        self.assertEqual(text.count("New Year's Day (Nieuwjaar)"), 1)
        aliases = [line for line in text.splitlines()
                   if line.startswith(("• ", "▶ "))]
        right_columns = []
        for line in aliases:
            second = line.find("• ", 1)
            if second >= 0:
                # ▶ occupies two glyph cells in the tooltip font.
                right_columns.append(second + line.count("▶"))
        self.assertTrue(right_columns)
        self.assertEqual(len(set(right_columns)), 1, right_columns)
        self.assertIn("WORLD CLOCK", text)
        for city in ("Brussels", "New York", "Tokyo", "Sydney"):
            self.assertIn(city, text)
        self.assertNotIn("\n\n", tooltip)


if __name__ == "__main__":
    unittest.main()
