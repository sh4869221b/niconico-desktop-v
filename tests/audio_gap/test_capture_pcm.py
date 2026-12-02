import unittest

from capture_pcm import compare_blocks


class CompareBlocksTests(unittest.TestCase):
    def test_distinguishes_backend_silence_from_submitted_tail_padding(self):
        first, tail, silence = b'abcd', b'ef\0\0', bytes(4)
        self.assertEqual(compare_blocks(first + tail, silence + first + tail + silence, 4),
                         (1, 1, [], 0, 0))
        self.assertEqual(compare_blocks(first + tail, silence + first + silence + tail + silence, 4),
                         (1, 1, [(2, 1)], 0, 0))

    def test_reports_each_added_interior_buffer_without_consuming_source(self):
        first, second, silence = b'abcd', b'efgh', bytes(4)
        self.assertEqual(compare_blocks(first + second, first + silence * 2 + second, 4),
                         (0, 0, [(1, 1), (2, 1)], 0, 0))

    def test_rejects_corruption_reordering_and_partial_buffers(self):
        first, second = b'abcd', b'efgh'
        for observed in (first + b'efgi', second + first, first + b'ef'):
            with self.subTest(observed=observed), self.assertRaises(ValueError):
                compare_blocks(first + second, observed, 4)

    def test_reports_truncation_separately_from_added_silence(self):
        first, second, silence = b'abcd', b'efgh', bytes(4)
        self.assertEqual(compare_blocks(first + second, first + silence, 4),
                         (0, 0, [], 1, 1))

    def test_rejects_a_source_whose_silent_buffer_is_ambiguous(self):
        with self.assertRaisesRegex(ValueError, 'silent source buffer'):
            compare_blocks(b'abcd' + bytes(4), b'abcd' + bytes(8), 4)
