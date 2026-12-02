"""Generate a bounded 360p CABAC + stereo AAC fixture entirely offline."""

import argparse
from pathlib import Path
import subprocess
import sys
import tempfile


def video_hashes(path):
    return subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "v:0", "-show_packets",
        "-show_data_hash", "sha256", "-show_entries", "packet=data_hash",
        "-of", "csv=p=0", path,
    ]).splitlines()


def mux(video, output, rate, left, right, frames=12, segment_time=1, signed_cts=False):
    output.mkdir(parents=True, exist_ok=True)
    duration = frames / 30
    segment_options = "use_editlist=0:video_track_timescale=30"
    if signed_cts:
        segment_options += ":movflags=+negative_cts_offsets"
    # Keep video starting at tick zero while AAC retains its priming frame.
    subprocess.run([
        "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-y",
        "-i", video, "-f", "lavfi", "-i",
        f"aevalsrc=0.08*sin(2*PI*{left}*t)|0.045*sin(2*PI*{right}*t):s={rate}:d={duration}:c=stereo",
        "-map", "0:v:0", "-map", "1:a:0", "-c:v", "copy", "-c:a", "aac",
        "-af", "asetpts=PTS+1024/SR/TB",
        "-profile:a", "aac_low", "-b:a", "128k", "-aac_pns", "0", "-aac_tns", "0",
        "-aac_is", "0", "-f", "hls", "-hls_segment_type", "fmp4",
        "-hls_segment_options", segment_options, "-hls_time", str(segment_time),
        "-hls_list_size", "0", "-hls_playlist_type", "vod",
        "-hls_segment_filename", "seg%d.m4s", "clip.m3u8",
    ], cwd=output, check=True)
    playlist = output / "clip.m3u8"
    text = playlist.read_text()
    assert text.count("#EXTINF:") == 1 and f"#EXTINF:{duration:.6f},\nseg0.m4s\n" in text
    playlist.write_text(text.replace("#EXT-X-TARGETDURATION:0\n", "#EXT-X-TARGETDURATION:1\n"))
    expected = video_hashes(video)
    assert len(expected) == frames and video_hashes(playlist) == expected


def main():
    here = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, nargs="?", default=here / "cabac360p")
    options = parser.parse_args()
    generator = here.parents[2] / "modules/media/testdata/avc_cabac_360p/generate.py"
    with tempfile.TemporaryDirectory() as scratch:
        reference = Path(scratch)
        subprocess.run([sys.executable, "-B", generator, reference], check=True)
        for rate, left, right in ((44100, 554, 880), (48000, 440, 660)):
            mux(reference / "motion_360p.mp4", options.directory.resolve() / str(rate),
                rate, left, right)


if __name__ == "__main__":
    main()
