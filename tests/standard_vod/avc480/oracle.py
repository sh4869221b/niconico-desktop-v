"""Print decode-order packet times and FFmpeg's display-frame YUV hashes."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys

video = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).with_name('native.mp4')
timeline = json.loads(subprocess.check_output([
    'ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_packets', '-show_frames',
    '-show_entries', 'packet=dts,pts:frame=pts,pict_type', '-of', 'json', video,
]))['packets_and_frames']
packets = [entry for entry in timeline if entry['type'] == 'packet']
frames = [entry for entry in timeline if entry['type'] == 'frame']
assert len(packets) == len(frames) and len(frames) in (16, 32)
assert {'I', 'P', 'B'} <= {frame['pict_type'] for frame in frames}
pts = [frame['pts'] for frame in frames]
assert pts == list(range(pts[0], pts[0] + len(frames))) and pts != [packet['pts'] for packet in packets]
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
