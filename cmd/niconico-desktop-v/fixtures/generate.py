"""Generate the moving, three-second A/V fixtures with FFmpeg, offline only."""

import argparse
from pathlib import Path
import subprocess

WIDTH, HEIGHT, FPS, DURATION = 64, 48, 12, 3


def frames():
    data = bytearray()
    for index in range(FPS * DURATION):
        left = 4 + index % 24 * 2
        colors = ((62, 128, 128), (179, 76, 169), (194, 164, 80))
        for plane, divisor in enumerate((1, 2, 2)):
            for y in range(0, HEIGHT, divisor):
                for x in range(0, WIDTH, divisor):
                    if left <= x < left + 12 and 12 <= y < 34:
                        color = 1
                    elif x >= WIDTH - 8 and (y // 6) % 2 == (index // 6) % 2:
                        color = 2
                    else:
                        color = 0
                    data.append(colors[color][plane])
    return bytes(data)


def generate(root, rate):
    target = root / str(rate)
    target.mkdir(parents=True, exist_ok=True)
    subprocess.run(
        [
            "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-y",
            "-f", "rawvideo", "-pixel_format", "yuv420p",
            "-video_size", f"{WIDTH}x{HEIGHT}", "-framerate", str(FPS), "-i", "pipe:0",
            "-f", "lavfi", "-i",
            f"aevalsrc=0.065*sin(2*PI*440*t)+0.035*sin(2*PI*660*t):s={rate}:d={DURATION}",
            "-map", "0:v:0", "-map", "1:a:0",
            "-c:v", "libx264", "-profile:v", "baseline", "-qp", "24",
            "-x264-params", "keyint=1:scenecut=0:no-deblock=1:partitions=none:ipratio=1:threads=1",
            "-bsf:v", "filter_units=remove_types=6",
            "-colorspace", "smpte170m", "-color_range", "tv",
            "-c:a", "aac", "-profile:a", "aac_low", "-b:a", "64k", "-ac", "1",
            "-aac_pns", "0", "-aac_tns", "0",
            "-f", "hls", "-hls_segment_type", "fmp4", "-hls_segment_options", "use_editlist=0",
            "-hls_time", "1", "-hls_list_size", "0", "-hls_playlist_type", "vod",
            "-hls_segment_filename", "seg%d.m4s", "clip.m3u8",
        ],
        cwd=target,
        input=frames(),
        check=True,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, nargs="?", default=Path(__file__).parent)
    options = parser.parse_args()
    for rate in (44100, 48000):
        generate(options.directory.resolve(), rate)


if __name__ == "__main__":
    main()
