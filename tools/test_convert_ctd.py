import json
import tempfile
import unittest
from pathlib import Path

from convert_ctd import convert


HEADER = "Date,2026-05-06\nTime,21:51:14\nLatitude,0\nLongitude,135\n"
COLUMNS = "depth,sound speed,salinity,temperature\n"


class ConverterTests(unittest.TestCase):
    def test_samples_duplicates_and_coordinates(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            text = HEADER + COLUMNS + "10,1500,,2\n1,1501,34,3\n1,1502,35,\n"
            (root / "A_CTD.csv").write_text(text)
            (root / "B_CTD.csv").write_text(text)
            (root / "C_XBT.csv").write_text(text + "20,1500,34,1\n")
            data, count = convert(root)
            self.assertEqual((count, len(data["profiles"])), (3, 2))
            profile = data["profiles"][0]
            self.assertEqual(profile["filenames"], ["A_CTD.csv", "B_CTD.csv"])
            self.assertEqual(profile["samples"], [[1.0, 3.0, 34.0], [1.0, None, 35.0], [10.0, 2.0, None]])
            self.assertAlmostEqual(profile["easting"], 500000.0, places=4)
            self.assertAlmostEqual(profile["northing"], 0.0, places=4)
            self.assertEqual(profile["time"], "21:51:14")
            self.assertEqual(json.dumps(data, allow_nan=False), json.dumps(convert(root)[0], allow_nan=False))

    def test_invalid_input_reports_file_and_row(self):
        for text, line in [
            (HEADER + COLUMNS + "oops,1500,34,2\n", 6),
            (HEADER + COLUMNS + "1,1500,nan,2\n", 6),
            (HEADER + "wrong,header\n", 5),
            (HEADER.replace("Latitude,0", "Latitude,91") + COLUMNS + "1,1,1,1\n", 3),
        ]:
            with self.subTest(text=text), tempfile.TemporaryDirectory() as tmp:
                path = Path(tmp) / "bad.csv"
                path.write_text(text)
                with self.assertRaisesRegex(ValueError, rf"bad\.csv:{line}"):
                    convert(Path(tmp))


if __name__ == "__main__":
    unittest.main()
