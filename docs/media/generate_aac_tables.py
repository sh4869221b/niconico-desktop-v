"""Print V tables from the pinned libxaac source tree; see README.md."""

import hashlib
import re
import sys
from itertools import accumulate
from pathlib import Path

REVISION = "2fbadd57bca46693b7a077bcf1513131106d960c"
if len(sys.argv) != 2:
    sys.exit(f"Usage: {sys.argv[0]} <libxaac checkout at {REVISION}>")
ROOT = Path(sys.argv[1])


def pinned_source(path, digest):
    data = (ROOT / path).read_bytes()
    if hashlib.sha256(data).hexdigest() != digest:
        sys.exit(f"{path} does not match libxaac revision {REVISION}")
    return data.decode("utf-8")


ENCODER = pinned_source(
    "encoder/ixheaace_rom.c",
    "2263c22c19d4170268172bf3e619ec4d9c9376503cd96a0de285ffb3873bbd8b",
)
DECODER = pinned_source(
    "decoder/ixheaacd_aac_rom.c",
    "db5a3e1dc91cf7f837637c6af91e3a8f1f756638b6b1a1716d59929767ee87cf",
)


def huffman_arrays():
    source = ENCODER.split("const ixheaace_huffman_tables ixheaace_enc_huff_tab = {", 1)[1]
    source = source.split("/*End of Huffman tables*/", 1)[0]
    parts = re.split(r"/\*\s*(huff_[a-z0-9_]+)\s*\*/", source)
    return {
        name: [int(value, 16) for value in re.findall(r"0x[0-9a-fA-F]+", values)]
        for name, values in zip(parts[1::2], parts[2::2])
    }


def trie(codes, lengths):
    # Positive edges point to an internal node; negative edges encode a symbol.
    assert len(codes) == len(lengths)
    edges = [0, 0]
    for symbol, (code, length) in enumerate(zip(codes, lengths)):
        assert 1 <= length <= 19 and 0 <= code < 1 << length
        node = 0
        for shift in reversed(range(length)):
            edge = 2 * node + ((code >> shift) & 1)
            if shift == 0:
                assert edges[edge] == 0, "conflicting Huffman code"
                edges[edge] = -1 - symbol
            else:
                if edges[edge] == 0:
                    edges[edge] = len(edges) // 2
                    edges.extend([0, 0])
                node = edges[edge]
                assert node > 0, "Huffman prefix collision"
    assert 0 not in edges and len(edges) == 2 * (len(codes) - 1)
    return edges


def band_offsets(size, bands):
    source = DECODER.split(f"ixheaacd_sfb_48_{size}[{bands + 1}] =", 1)[1]
    widths = [int(value) for value in re.findall(r"-?\d+", source.split("}", 1)[0])]
    assert len(widths) == bands + 1 and widths[-1] == -1
    assert all(width > 0 and width % 4 == 0 for width in widths[:-1])
    assert sum(widths[:-1]) == size
    return [0, *accumulate(widths[:-1])]


def print_array(values, cast="", indent=""):
    first, *rest = values
    items = [f"{cast}({first})" if cast else str(first), *map(str, rest)]
    print("[")
    for start in range(0, len(items), 16):
        print(f"{indent}\t" + ", ".join(items[start:start + 16]) + ",")
    print(f"{indent}]", end="")


print(f"""// SPDX-License-Identifier: Apache-2.0
// Copyright (C) 2023 The Android Open Source Project (encoder tables).
// Copyright (C) 2018 The Android Open Source Project (decoder band widths).
// Originally developed and contributed by Ittiam Systems Pvt. Ltd, Bangalore.
// Adapted to V as decoding tries and cumulative band offsets.
// Source: https://github.com/ittiam-systems/libxaac/tree/{REVISION}
// See docs/media/licenses/libxaac for the upstream LICENSE and NOTICE.

module media

// Index 0 is the scalefactor tree. Other indices are spectral codebooks.
// Each node has two consecutive edges. A negative edge is -(symbol + 1).
// vfmt off
const aac_huffman_edges = [""")
arrays = huffman_arrays()
for book in range(12):
    if book == 0:
        codes, lengths = arrays["huff_ctabscf"], arrays["huff_ltabscf"]
    elif book == 11:
        codes, lengths = arrays["huff_ctab11"], arrays["huff_ltab11"]
    else:
        pair = (book - 1) // 2 * 2 + 1
        shift = 8 if book == pair else 0
        codes = arrays[f"huff_ctab{book}"]
        lengths = [(value >> shift) & 255 for value in arrays[f"huff_ltab{pair}_{pair + 1}"]]
    assert len(codes) == [121, 81, 81, 81, 81, 81, 81, 64, 64, 169, 169, 289][book]
    print(f"\t// Book {book}.\n\t", end="")
    print_array(trie(codes, lengths), cast="i16", indent="\t")
    print(",")
print("]\n")
for name, size, bands in [("long", 1024, 49), ("short", 128, 14)]:
    print(f"const aac_{name}_band_offsets = ", end="")
    print_array(band_offsets(size, bands))
    print()
print("// vfmt on")
