import contextlib
import io
from pathlib import Path
import tempfile
import unittest
from unittest import mock

import compare_frames


def write_ppm(path: Path, rgb: tuple[int, int, int]) -> None:
    path.write_bytes(b"P6\n2 2\n255\n" + bytes(rgb) * 4)


class CompareFramesTests(unittest.TestCase):
    def run_main(self, first: tuple[int, int, int], second: tuple[int, int, int]):
        with tempfile.TemporaryDirectory() as directory:
            before = Path(directory) / "before.ppm"
            after = Path(directory) / "after.ppm"
            write_ppm(before, first)
            write_ppm(after, second)
            with mock.patch("sys.argv", ["compare_frames.py", str(before), str(after)]):
                with contextlib.redirect_stdout(io.StringIO()) as output:
                    compare_frames.main()
            return output.getvalue()

    def test_accepts_bright_rgb_change(self):
        self.assertIn("frame_change=1.0000", self.run_main((0, 0, 0), (255, 255, 255)))

    def test_green_and_blue_contribute_to_brightness_and_change(self):
        output = self.run_main((0, 0, 0), (0, 255, 255))
        self.assertIn("frame_change=1.0000", output)
        self.assertIn("mean_channel=170.00", output)

    def test_rejects_unchanged_black_frame(self):
        with self.assertRaises(SystemExit):
            self.run_main((0, 0, 0), (0, 0, 0))


if __name__ == "__main__":
    unittest.main()
