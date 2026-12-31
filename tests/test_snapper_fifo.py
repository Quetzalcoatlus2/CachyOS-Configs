import importlib.util
import unittest
from pathlib import Path


REPO = Path(__file__).resolve().parents[1]
SCRIPT = REPO / "system/usr/local/bin/snapper-fifo.py"


def load_module():
    spec = importlib.util.spec_from_file_location("snapper_fifo", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


snapper_fifo = load_module()


def csv_row(number, active="no", default="no", pre="", post=""):
    return f"{number},{active},{default},{pre},{post}"


def csv_text(*rows):
    return "\n".join([",".join(snapper_fifo.COLUMNS), *rows]) + "\n"


def record(protected=False, links=()):
    return {"protected": protected, "links": list(links)}


class ParseRowsTests(unittest.TestCase):
    def test_valid_rows_and_zero_ignored(self):
        rows = snapper_fifo.parse_rows(csv_text(
            csv_row(0, active="yes"),
            csv_row(1),
            csv_row(2, active="yes", pre="1"),
            csv_row(3, default="yes", post="4"),
            csv_row(4, post="3"),
        ))
        self.assertEqual(set(rows), {1, 2, 3, 4})
        self.assertFalse(rows[1]["protected"])
        self.assertEqual(rows[1]["links"], [])
        self.assertTrue(rows[2]["protected"])
        self.assertEqual(rows[2]["links"], [1])
        self.assertTrue(rows[3]["protected"])
        self.assertEqual(rows[3]["links"], [4])
        self.assertEqual(rows[4]["links"], [3])

    def test_bad_header_is_rejected(self):
        for header in ("number,active,default,pre-number", "foo,bar", ""):
            with self.subTest(header=header):
                with self.assertRaises(ValueError):
                    snapper_fifo.parse_rows(header + "\n1,no,no,,\n")

    def test_malformed_rows_are_rejected(self):
        cases = {
            "extra column": csv_row(1) + ",extra",
            "missing column": "1,no,no",
            "blank field": ",no,no,,",
            "non-numeric number": "abc,no,no,,",
            "negative number": "-1,no,no,,",
            "duplicate number": "1,no,no,,\n1,no,no,,",
            "bad active flag": "1,maybe,no,,",
            "bad default flag": "1,no,0,,",
            "zero pre link": "1,no,no,0,",
            "negative post link": "1,no,no,,-2",
            "non-numeric link": "1,no,no,x,",
        }
        for name, row in cases.items():
            with self.subTest(name=name):
                with self.assertRaises(ValueError):
                    snapper_fifo.parse_rows(csv_text(row))


class PlanTests(unittest.TestCase):
    def test_deletes_oldest_complete_pairs_together(self):
        records = {
            1: record(),
            2: record(),
            3: record(links=[4]),
            4: record(links=[3]),
            5: record(),
        }
        selected, remaining = snapper_fifo.plan(records, 2)
        self.assertEqual(selected, [[1], [2], [3, 4]])
        self.assertEqual(remaining, 1)

    def test_protected_pair_is_skipped_entirely(self):
        records = {
            1: record(),
            2: record(links=[3]),
            3: record(protected=True, links=[2]),
            4: record(),
            5: record(),
        }
        selected, remaining = snapper_fifo.plan(records, 2)
        self.assertEqual(selected, [[1], [4], [5]])
        self.assertEqual(remaining, 2)

    def test_no_deletion_when_within_limit(self):
        records = {1: record(), 2: record(), 3: record()}
        selected, remaining = snapper_fifo.plan(records, 3)
        self.assertEqual(selected, [])
        self.assertEqual(remaining, 3)

    def test_zero_records(self):
        self.assertEqual(snapper_fifo.plan({}, 1), ([], 0))

    def test_link_to_missing_snapshot_is_ignored(self):
        records = {1: record(links=[99]), 2: record()}
        selected, remaining = snapper_fifo.plan(records, 1)
        self.assertEqual(selected, [[1]])
        self.assertEqual(remaining, 1)

    def test_group_larger_than_pair_is_refused(self):
        records = {
            1: record(links=[2]),
            2: record(links=[1, 3]),
            3: record(links=[2]),
        }
        with self.assertRaises(ValueError):
            snapper_fifo.plan(records, 1)

    def test_selection_order_and_pair_remaining_count(self):
        records = {
            1: record(links=[2]),
            2: record(links=[1]),
            3: record(),
            4: record(),
            5: record(),
            6: record(),
        }
        selected, remaining = snapper_fifo.plan(records, 4)
        # Snapshot 1/2 is the oldest complete pair; removing it leaves 4.
        self.assertEqual(selected, [[1, 2]])
        self.assertEqual(remaining, 4)


if __name__ == "__main__":
    unittest.main()
