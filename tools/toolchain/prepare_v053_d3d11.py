"""Extract and patch a verified V 0.5.3 Windows ZIP into a new directory."""

from argparse import ArgumentParser
from hashlib import file_digest, sha256
from pathlib import Path
from zipfile import ZipFile


WINDOWS_ZIP_SHA = 'a77196c097ca6a720c4d03bb46fc398429afc2dc05a25bf597972f9ff41d7274'
SHADER = 'v/vlib/gg/render/shaders.v'
ORIGINAL_SHA = '4a80912f3f53a00606cf9af2bcf076aec9fd66d969363c9bb7ac95ec0cde24bc'
PATCHED_SHA = '3eff41284b7bb0a8d066fc8d302a977217e72054246eb5b0c63f96a81ac7143e'
EDITS = (
    (b'mul(mvp, float4(inp.position, 1.0))', b'mul(float4(inp.position, 1.0), mvp)'),
    (b'mul(tm, float4(inp.texcoord0, 0.0, 1.0))', b'mul(float4(inp.texcoord0, 0.0, 1.0), tm)'),
)


def patched_shader(source):
    if sha256(source).hexdigest() != ORIGINAL_SHA:
        raise ValueError('Unexpected V 0.5.3 shader SHA-256')
    # HLSL builds these matrices from rows, while gg supplies columns.
    # Treating the vertex as a row vector preserves the intended transform.
    for original, replacement in EDITS:
        if source.count(original) != 1:
            raise ValueError('Unexpected HLSL multiplication')
        source = source.replace(original, replacement)
    if sha256(source).hexdigest() != PATCHED_SHA:
        raise ValueError('Unexpected patched shader SHA-256')
    return source


def prepare(archive_path, destination):
    with archive_path.open('rb') as archive_file:
        if file_digest(archive_file, 'sha256').hexdigest() != WINDOWS_ZIP_SHA:
            raise ValueError('Unexpected V 0.5.3 Windows ZIP SHA-256')
        archive_file.seek(0)
        with ZipFile(archive_file) as archive:
            shader = patched_shader(archive.read(SHADER))
            destination.mkdir(exist_ok=False)
            archive.extractall(destination)
            target = destination / SHADER
            if sha256(target.read_bytes()).hexdigest() != ORIGINAL_SHA:
                raise ValueError('Extracted shader differs from verified archive')
            staged = target.with_suffix('.v.patched')
            with staged.open('xb') as output:
                output.write(shader)
            staged.replace(target)
    print(f'Verified Windows V 0.5.3 HLSL {ORIGINAL_SHA} -> {PATCHED_SHA}')


if __name__ == '__main__':
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('archive', type=Path)
    parser.add_argument('destination', type=Path, help='New, dedicated extraction directory')
    args = parser.parse_args()
    prepare(args.archive, args.destination)
