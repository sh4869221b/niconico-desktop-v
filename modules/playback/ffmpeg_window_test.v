module playback

fn test_ffmpeg_span_uses_earliest_presentation_time_across_tracks() {
	origin, duration := ffmpeg_input_span(FFmpegInputInfo{
		format:  FFmpegFormat{ duration: '0.200000' }
		streams: [
			FFmpegSourceStream{ index: 0, codec_type: 'audio' },
			FFmpegSourceStream{ index: 1, codec_type: 'video' },
		]
		packets: [
			FFmpegSourcePacket{ stream_index: 0, pts_time: '0.228667', duration_time: '0.021333' },
			FFmpegSourcePacket{ stream_index: 1, pts_time: '0.000000', duration_time: '0.100000' },
			FFmpegSourcePacket{ stream_index: 1, pts_time: '0.200000', duration_time: '0.100000' },
		]
	})!
	assert origin == 0
	assert duration == 300_000
}
