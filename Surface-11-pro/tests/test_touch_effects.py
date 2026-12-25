import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location('effects', Path(__file__).parents[1] / 'input/touch-effects.py')
effects = importlib.util.module_from_spec(spec)
spec.loader.exec_module(effects)


class EventDecoding(unittest.TestCase):
    def test_invalid_packets_do_not_reach_gesture_recognition(self):
        for payload in (
            b'[]',
            b'{"kind":"down","id":[],"x":0.5,"y":0.5}',
            b'{"kind":"move","id":4,"x":NaN,"y":0.5}',
            b'{"kind":"down","id":4,"x":0.5}',
        ):
            with self.subTest(payload=payload):
                self.assertIsNone(effects.decode_event(payload))
        self.assertEqual(effects.decode_event(b'{"kind":"up","id":4}'),
                         {"kind": "up", "id": 4})


class Gestures(unittest.TestCase):
    def setUp(self):
        self.swipe = effects.Swipe()

    def event(self, kind, key, x=0.5, y=0.5, now=0.1):
        return self.swipe.event(dict(kind=kind, id=key, x=x, y=y), now)

    def fingers(self, count=3):
        for key in range(count):
            self.event('down', key)

    def test_observer_only_reports_short_single_finger_taps(self):
        taps = []
        self.swipe = effects.Swipe(tap=lambda x, y: taps.append((x, y)))
        self.event('down', 0, 0.4, 0.6, now=0)
        self.event('move', 0, 0.405, 0.6, now=0.05)
        self.event('up', 0, now=0.12)
        self.assertEqual(taps, [(0.405, 0.6)])

        self.event('down', 0)
        self.event('move', 0, 0.55, now=0.15)
        self.event('move', 0, 0.5, now=0.2)
        self.event('up', 0, now=0.25)
        self.event('down', 0)
        self.event('up', 0, now=0.48)
        self.event('down', 0)
        self.event('cancel', 0, now=0.2)
        self.fingers(2)
        self.event('up', 0, now=0.2)
        self.event('up', 1, now=0.21)
        self.assertEqual(taps, [(0.405, 0.6)])

    def move(self, x, y=0.5, now=0.4):
        return [self.event('move', key, x, y, now) for key in range(3)]

    def test_three_fingers_left_and_right(self):
        self.fingers()
        self.assertEqual(self.move(0.35)[-1], '+1')
        self.assertEqual(self.move(0.2), [None]*3)
        for key in range(3):
            self.event('up', key)
        self.fingers()
        self.assertEqual(self.move(0.65)[-1], '-1')

    def test_one_two_and_four_fingers_do_not_switch(self):
        for count in (1, 2, 4):
            self.setUp()
            self.fingers(count)
            self.assertEqual(self.move(0.35), [None]*3)

    def test_vertical_pinch_and_small_motion_do_not_switch(self):
        self.fingers()
        self.assertEqual(self.move(0.48, y=0.7), [None]*3)
        self.assertEqual(self.move(0.45), [None]*3)
        self.assertIsNone(self.event('move', 0, 0.2))

    def test_slow_and_cancelled_swipes_do_not_switch(self):
        self.fingers()
        self.assertEqual(self.move(0.35, now=2), [None]*3)
        self.setUp()
        self.fingers()
        self.event('cancel', 0)
        self.assertEqual(self.move(0.35), [None]*3)

    def test_fingers_must_arrive_together(self):
        self.event('down', 0, now=0)
        self.event('down', 1, now=0.1)
        self.event('down', 2, now=0.5)
        self.assertEqual(self.move(0.35, now=0.8), [None]*3)

    def test_only_center_downward_swipe_opens_launcher(self):
        for x, start, end, action in (
            (0.50, 0.99, 0.60, 'bottom-overview'),
            (0.50, 0.83, 0.50, None),
            (0.50, 0.50, 0.21, None),
            (0.50, 0.43, 0.72, 'launcher'),
            (0.20, 0.43, 0.72, None),
        ):
            with self.subTest(x=x, start=start, end=end):
                self.event('down', 0, x=x, y=start)
                self.assertIsNone(self.event('move', 0, x=x, y=end, now=0.3))
                self.assertEqual(self.event('up', 0, now=0.4), action)

    def test_bottom_swipe_uses_speed_and_distance(self):
        for end_y, duration, action in (
            (0.90, 0.2, 'bottom'),
            (0.90, 0.7, 'bottom-overview'),
            (0.74, 0.4, 'bottom-overview'),
            (0.74, 0.9, 'bottom-overview'),
            (0.67, 1.2, 'bottom-overview'),
            (0.65, 1.2, 'bottom-overview'),
            (0.48, 0.8, 'bottom-overview'),
            (0.46, 0.8, 'bottom'),
            (0.46, 1.5, 'bottom'),
            (0.97, 0.7, None),
        ):
            with self.subTest(end_y=end_y, duration=duration):
                self.event('down', 0, y=0.99, now=0)
                self.assertIsNone(self.event('move', 0, y=end_y, now=duration * 0.9))
                self.assertEqual(self.event('up', 0, now=duration), action)

    def test_bottom_drag_streams_progress_before_release(self):
        distances = []
        self.swipe = effects.Swipe(distances.append)
        self.event('down', 0, y=0.95, now=0)
        self.event('move', 0, y=0.945, now=0.05)
        self.assertEqual(distances, [])
        for y in (0.91, 0.83, 0.88):
            self.assertIsNone(self.event('move', 0, y=y, now=0.4))
        self.assertEqual([round(distance, 2) for distance in distances], [0.04, 0.12, 0.07])
        self.assertEqual(self.event('up', 0, now=0.65), 'bottom-overview')

    def test_bottom_drag_returns_when_reversed_cancelled_or_multitouched(self):
        for ending in ('up', 'cancel', 'down'):
            with self.subTest(ending=ending):
                distances = []
                self.swipe = effects.Swipe(distances.append)
                self.event('down', 0, y=0.98, now=0)
                self.event('move', 0, y=0.8, now=0.3)
                if ending == 'up':
                    self.event('move', 0, y=0.975, now=0.45)
                self.assertIsNone(self.event(ending, 1 if ending == 'down' else 0, now=0.5))
                self.assertIsNone(distances[-1])

    def test_edge_gestures_require_intentional_start_zones(self):
        for x, y, end_x, end_y, action in (
            (0.86, 0.04, 0.85, 0.30, None),
            (0.50, 0.04, 0.51, 0.30, 'notifications-top'),
            (0.50, 0.10, 0.51, 0.30, None),
            (0.98, 0.50, 0.72, 0.51, 'settings-edge'),
            (0.89, 0.50, 0.63, 0.51, None),
            (0.98, 0.22, 0.72, 0.23, None),
            (0.65, 0.98, 0.31, 0.96, 'workspace-next'),
            (0.35, 0.98, 0.69, 0.96, 'workspace-previous'),
            (0.65, 0.95, 0.31, 0.94, None),
            (0.65, 0.98, 0.52, 0.97, None),
        ):
            with self.subTest(action=action):
                self.event('down', 0, x=x, y=y)
                self.event('move', 0, x=end_x, y=end_y, now=0.3)
                self.assertEqual(self.event('up', 0, now=0.4), action)

    def test_workspace_exit_tracks_downward_motion_from_the_lower_third(self):
        for start_y, end_y, expected in (
            (0.70, 0.96, 'workspace-exit'),
            (0.79, 0.82, None),
            (0.60, 0.91, 'launcher'),
        ):
            with self.subTest(start_y=start_y, end_y=end_y):
                distances = []
                self.swipe = effects.Swipe(distances.append)
                self.event('down', 0, y=start_y, now=0)
                self.event('move', 0, y=end_y, now=0.24)
                self.assertEqual(self.event('up', 0, now=0.4), expected)
                if start_y >= 2 / 3:
                    self.assertAlmostEqual(distances[0], start_y - end_y)
                    if expected is None:
                        self.assertIsNone(distances[-1])
                else:
                    self.assertEqual(distances, [])

    def test_horizontal_swipes_for_expose_workspace_mode(self):
        for x, y, end_x, end_y, expected in (
            (0.70, 0.45, 0.40, 0.47, 'workspace-swipe-next'),
            (0.38, 0.45, 0.70, 0.43, 'workspace-swipe-previous'),
            (0.70, 0.86, 0.40, 0.86, None),
            (0.70, 0.45, 0.40, 0.68, None),
        ):
            with self.subTest(x=x, y=y, end_x=end_x, end_y=end_y):
                self.event('down', 0, x=x, y=y, now=0)
                self.event('move', 0, x=end_x, y=end_y, now=0.25)
                self.assertEqual(self.event('up', 0, now=0.34), expected)

    def test_taps_slow_diagonal_multitouch_and_cancel_do_not_open_panels(self):
        self.event('down', 0)
        self.assertIsNone(self.event('up', 0))
        for x, y, release, now in ((0.8, 0.2, 'up', 0.4), (0.5, 0.2, 'up', 0.9),
                                   (0.5, 0.2, 'cancel', 0.4)):
            self.event('down', 0)
            self.event('move', 0, x=x, y=y)
            self.assertIsNone(self.event(release, 0, now=now))
        self.fingers(2)
        self.event('up', 1)
        self.event('move', 0, y=0.2)
        self.assertIsNone(self.event('up', 0))


if __name__ == '__main__':
    unittest.main()
