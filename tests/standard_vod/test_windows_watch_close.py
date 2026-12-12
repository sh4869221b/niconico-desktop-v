"""Validate close-event matching with event rows and no running player."""
import unittest

from windows_watch_stream_gui import wait_for_child_close


class CloseTrace:
    def __init__(self, *samples):
        self.samples = iter(samples)

    def rows(self, prefix):
        assert prefix == 'gui-child-closed'
        return next(self.samples)

    def until(self, condition):
        for _ in range(2):
            if condition() is not None:
                return
        raise AssertionError('close event not observed')


class TestPlayerClose(unittest.TestCase):
    def test_waits_for_current_close_with_zero_exit_code(self):
        trace = CloseTrace([['1', '0']], [['1', '0'], ['5', '0']])
        wait_for_child_close(trace, 2, 5)

    def test_does_not_accept_an_old_close(self):
        with self.assertRaisesRegex(AssertionError, 'close event not observed'):
            wait_for_child_close(CloseTrace([['1', '0']], [['1', '0']]), 2, 5)

    def test_rejects_mismatched_generation_at_expected_position(self):
        with self.assertRaisesRegex(AssertionError, 'expected generation 5'):
            wait_for_child_close(CloseTrace([['1', '0'], ['4', '0'], ['5', '0']]), 2, 5)

    def test_rejects_nonzero_exit_for_expected_generation(self):
        with self.assertRaisesRegex(AssertionError, 'exit code 0'):
            wait_for_child_close(CloseTrace([['5', '1']]), 1, 5)


if __name__ == '__main__':
    unittest.main()
