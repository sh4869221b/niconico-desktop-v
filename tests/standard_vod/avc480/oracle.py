"""Print decode-order packet times and FFmpeg's display-frame YUV hashes."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('video', type=Path, nargs='?', default=Path(__file__).with_name('native.mp4'))
parser.add_argument('--frames', type=int, choices=(16, 32, 210))
parser.add_argument('--ip', action='store_true', help='require I/P with no reordering')
args = parser.parse_args()
video = args.video
timeline = json.loads(subprocess.check_output([
    'ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_packets', '-show_frames',
    '-show_entries', 'packet=dts,pts:frame=pts,pict_type', '-of', 'json', video,
]))['packets_and_frames']
packets = [entry for entry in timeline if entry['type'] == 'packet']
frames = [entry for entry in timeline if entry['type'] == 'frame']
assert len(packets) == len(frames)
assert len(frames) in ((args.frames,) if args.frames is not None else (16, 32))
assert {frame['pict_type'] for frame in frames} == ({'I', 'P'} if args.ip else {'I', 'P', 'B'})
pts = [frame['pts'] for frame in frames]
assert pts == list(range(pts[0], pts[0] + len(frames)))
assert (pts == [packet['pts'] for packet in packets]) == args.ip
if len(frames) == 210:
    assert [index for index, frame in enumerate(frames) if frame['pict_type'] == 'I'] == [
        0, 60, 120, 180,
    ]
pixels = subprocess.check_output([
    'ffmpeg', '-nostdin', '-v', 'error', '-xerror', '-threads', '1', '-i', video,
    '-an', '-pix_fmt', 'yuv420p', '-fps_mode', 'passthrough', '-f', 'rawvideo', 'pipe:1',
])
size = 854 * 480 * 3 // 2
assert len(pixels) == size * len(frames)
for packet in packets:
    index = pts.index(packet['pts'])
    digest = hashlib.sha256(pixels[index*size:(index+1)*size]).hexdigest()
    print(packet['dts'], packet['pts'], digest)
