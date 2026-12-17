#!/usr/bin/env python3
"""Re-mark arm64 macOS object files (.o) as Mac Catalyst objects, in place.

SwiptermKit publishes macOS slices but no Mac Catalyst ones. Its C objects
use only libSystem, libarchive, libz and CommonCrypto, which a Catalyst
process has too, so the macOS objects are relinked as Catalyst objects after
their LC_BUILD_VERSION is rewritten (scripts/build-swipterm-ios.sh).
`xcrun vtool -replace` does the same for linked images but refuses object
files, which have no spare load-command space; the command is rewritten in
place, as it keeps its size.

usage: retag-maccatalyst-objects.py <min iOS version> <iOS SDK version> <object>...
"""
import struct
import sys

MH_MAGIC_64 = 0xFEEDFACF
MH_OBJECT = 0x1
CPU_TYPE_ARM64 = 0x0100000C
LC_BUILD_VERSION = 0x32
LC_VERSION_MIN_COMMANDS = {0x24, 0x25, 0x2F, 0x30}
PLATFORM_MACOS = 1
PLATFORM_MACCATALYST = 6


def encode_version(text):
    parts = [int(part) for part in text.split(".")] + [0, 0]
    return (parts[0] << 16) | (parts[1] << 8) | parts[2]


def retag(path, minimum, sdk):
    with open(path, "r+b") as file:
        data = bytearray(file.read())
        magic, cputype, _, filetype, ncmds, _ = struct.unpack_from("<IIIIII", data, 0)
        if magic != MH_MAGIC_64 or cputype != CPU_TYPE_ARM64 or filetype != MH_OBJECT:
            sys.exit(f"{path}: not an arm64 Mach-O object")
        offset = 32
        found = 0
        for _ in range(ncmds):
            cmd, cmdsize = struct.unpack_from("<II", data, offset)
            if cmd in LC_VERSION_MIN_COMMANDS:
                sys.exit(f"{path}: has a version-min load command, not LC_BUILD_VERSION")
            if cmd == LC_BUILD_VERSION:
                platform = struct.unpack_from("<I", data, offset + 8)[0]
                if platform not in (PLATFORM_MACOS, PLATFORM_MACCATALYST):
                    sys.exit(f"{path}: built for platform {platform}, not macOS")
                struct.pack_into("<III", data, offset + 8, PLATFORM_MACCATALYST, minimum, sdk)
                found += 1
            offset += cmdsize
        if found != 1:
            sys.exit(f"{path}: {found} LC_BUILD_VERSION commands")
        file.seek(0)
        file.write(data)


def main():
    if len(sys.argv) < 4:
        sys.exit(__doc__)
    minimum = encode_version(sys.argv[1])
    sdk = encode_version(sys.argv[2])
    for path in sys.argv[3:]:
        retag(path, minimum, sdk)


if __name__ == "__main__":
    main()
