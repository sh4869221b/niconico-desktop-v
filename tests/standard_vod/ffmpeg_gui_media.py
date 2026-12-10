"""Generate the local split HLS fixtures shared by Windows GUI probes."""

import subprocess

SECONDS = 22


def media(ffmpeg, root, width=640, height=360, rate=25):
    hd = width > 640
    level = ['-profile:v', 'high', '-level:v', '4.0'] if hd else []
    avc = 'avc1.640028' if hd else 'avc1.64001e'
    for name, generator, codec in (
        ('video', f'testsrc2=size={width}x{height}:rate={rate}:duration={SECONDS}',
         ['-c:v', 'libx264', '-threads', '1', '-g', str(rate * 2), '-bf', '0', '-sc_threshold', '0', *level]),
        ('audio', f'sine=frequency=440:sample_rate=48000:duration={SECONDS}',
         ['-c:a', 'aac', '-ac', '2']),
    ):
        suffix = 'cmfv' if name == 'video' else 'cmfa'
        subprocess.run([ffmpeg, '-nostdin', '-v', 'error', '-f', 'lavfi', '-i', generator,
                        *codec, '-f', 'hls', '-hls_playlist_type', 'vod', '-hls_time', '2',
                        '-hls_segment_type', 'fmp4', '-hls_fmp4_init_filename', f'{name}.mp4',
                        '-hls_segment_filename', f'{name}%02d.{suffix}', f'{name}.m3u8'],
                       cwd=root, check=True, timeout=60)
    (root / 'master.m3u8').write_text(
        '#EXTM3U\n#EXT-X-VERSION:7\n'
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="Synthetic",DEFAULT=YES,'
        'AUTOSELECT=YES,URI="audio.m3u8"\n'
        f'#EXT-X-STREAM-INF:BANDWIDTH={16_000_000 if hd else 1_000_000},RESOLUTION={width}x{height},'
        f'CODECS="{avc},mp4a.40.2",AUDIO="audio"\nvideo.m3u8\n', encoding='ascii')
    return {p.name: p.read_bytes() for p in root.iterdir()}
