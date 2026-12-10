import unittest

from windows_d3d11va import Adapter, FRAMES, NV12_BYTES, adapter_proof, frame_hashes, select_adapter


class HardwareEvidenceTest(unittest.TestCase):
    def setUp(self):
        self.chosen = Adapter(1, 0x8086, 0x4628, 0x1234, False)
        self.trace = ('[AVHWDeviceContext @ 00000019] Selecting d3d11va adapter 1\n'
                      '[AVHWDeviceContext @ 00000019] Using device 8086:4628 (Intel Graphics).\n')

    def test_adapter_identity_needs_both_events(self):
        adapter_proof(self.trace, self.chosen)
        for broken in (self.trace.splitlines()[0], self.trace.splitlines()[1],
                       self.trace.replace('adapter 1', 'adapter 0'),
                       self.trace.replace('8086:4628', '1002:4628'),
                       self.trace.replace('00000019] Using', '00000020] Using'),
                       self.trace + self.trace):
            with self.subTest(trace=broken), self.assertRaises(RuntimeError):
                adapter_proof(broken, self.chosen)

    def test_software_missing_and_ambiguous_adapters(self):
        basic = Adapter(0, 0x1414, 0x008c, 0x1245, True)
        duplicate = Adapter(2, self.chosen.vendor, self.chosen.device, 0x1256, False)
        self.assertEqual(select_adapter([basic, self.chosen], 1), self.chosen)
        for inventory, ordinal in (([basic], 0), ([basic], 1), ([self.chosen, duplicate], 1)):
            with self.subTest(inventory=inventory, ordinal=ordinal), self.assertRaises(RuntimeError):
                select_adapter(inventory, ordinal)

    def test_framehash_requires_every_frame_in_presentation_order(self):
        head = '#hash: SHA256\n#dimensions 0: 640x360\n#tb 0: 1/24\n'
        def row(n):
            return f'0, {n}, {n}, 1, {NV12_BYTES}, ' + '0123' * 16

        frames = [row(n) for n in range(FRAMES)]
        self.assertEqual(len(frame_hashes(head + '\n'.join(frames))), FRAMES)
        for bad in (frames[:-1], [*frames[:-1], row(FRAMES - 2)],
                    [*frames[:-1], frames[-1].replace(str(NV12_BYTES), '0')]):
            with self.assertRaises(RuntimeError):
                frame_hashes(head + '\n'.join(bad))
