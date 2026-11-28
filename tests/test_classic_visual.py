import io
import sys
import unittest
from pathlib import Path

try:
    from PIL import Image
except ImportError:
    Image = None

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tools/device-tests'))
if Image is not None:
    import classic_visual as visual


@unittest.skipIf(Image is None, 'Pillow is unavailable')
class ClassicVisualTests(unittest.TestCase):
    xs, ys = [200, 350, 500], [930, 850, 770, 690]
    colors = {None: (24, 43, 62), 0: (244, 119, 131), 1: (85, 212, 195)}

    def png(self, board):
        image = Image.new('RGB', (720, 1600), (0, 0, 0))
        for x, tube in zip(self.xs, board):
            for index, y in enumerate(self.ys):
                label = tube[index] if index < len(tube) else None
                for dx in (-1, 0, 1):
                    for dy in (-1, 0, 1):
                        image.putpixel((x+dx, y+dy), self.colors[label])
        out = io.BytesIO()
        image.save(out, format='PNG')
        return out.getvalue()

    def test_observes_changed_board_after_one_calibration(self):
        before = [[0,1,1,1],[1,0,0],[0]]
        after = [[0,1,1,1],[1],[0,0,0]]
        palette = visual.calibrate(self.png(before), before, self.xs, self.ys)
        self.assertEqual(visual.observe(self.png(after), self.xs, self.ys, palette), after)

    def test_misread_initial_board_and_unknown_color_are_rejected(self):
        board = [[0,1,1,1],[1,0,0],[0]]
        image = self.png(board)
        with self.assertRaises(visual.ObservationError):
            visual.calibrate(image, [[0,1,1,1],[1,1,0],[0]], self.xs, self.ys)
        palette = visual.calibrate(image, board, self.xs, self.ys)
        palette[1] = (0,0,0)
        with self.assertRaises(visual.ObservationError):
            visual.observe(image, self.xs, self.ys, palette)

    def test_duplicate_or_out_of_bounds_coordinates_are_rejected(self):
        board = [[0,1,1,1],[1,0,0],[0]]
        for xs in ([200,200,500], [0,350,500], [200,350,720]):
            with self.subTest(xs=xs), self.assertRaises(visual.ObservationError):
                visual.calibrate(self.png(board), board, xs, self.ys)


if __name__ == '__main__':
    unittest.main()
