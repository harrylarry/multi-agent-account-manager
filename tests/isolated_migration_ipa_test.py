import io
import runpy
import struct
import unittest
from pathlib import Path


VERIFY = runpy.run_path(str(Path(__file__).resolve().parents[1] / "scripts" / "verify-isolated-migration-pair.py"))[
    "verify_unsigned_device_executable"
]


def binary(platform=2, cpu=0x0100000C, signed=False):
    commands = [struct.pack("<6I", 0x32, 24, platform, 0, 0, 0)]
    if signed:
        commands.append(struct.pack("<4I", 0x1D, 16, 0, 0))
    body = b"".join(commands)
    return struct.pack("<8I", 0xFEEDFACF, cpu, 0, 2, len(commands), len(body), 0, 0) + body


class IsolatedMigrationIPATest(unittest.TestCase):
    def test_unsigned_arm64_device(self):
        VERIFY(io.BytesIO(binary()))

    def test_rejects_simulator_non_arm64_signed_and_truncated_binaries(self):
        for fixture, error in (
            (binary(platform=7), "iOS device"),
            (binary(cpu=0x01000007), "arm64"),
            (binary(signed=True), "LC_CODE_SIGNATURE"),
            (binary()[:-1], "truncated Mach-O load commands"),
            (binary()[:16], "truncated Mach-O header"),
        ):
            with self.assertRaisesRegex(ValueError, error):
                VERIFY(io.BytesIO(fixture))


if __name__ == "__main__":
    unittest.main()
