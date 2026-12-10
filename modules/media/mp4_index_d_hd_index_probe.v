module media

pub const diagnostic_moof_limit = 16 * 1024
pub const diagnostic_fragment_au_limit = 120

pub struct DiagnosticVideoSpan {
pub:
	offset int
	size   int
	sample Sample
}

// Diagnostic coordinates start at the moof. The caller verifies the mdat
// header and its extent against a pinned file before supplying these bounds.
pub fn diagnostic_video_index(track Track, data []u8, mdat_body int, mdat_end int, first bool) ![]DiagnosticVideoSpan {
	if track.codec != .avc || data.len > diagnostic_moof_limit || mdat_body != data.len + 8
		|| mdat_end <= mdat_body || mdat_end > max_fragment_size {
		return error('unsupported diagnostic MP4 extents')
	}
	items := boxes(data, 0, data.len)!
	if items.len != 1 || items[0].kind != 'moof' {
		return error('expected exactly one MP4 moof')
	}
	mdat := Box{
		kind:  'mdat'
		start: data.len
		body:  mdat_body
		end:   mdat_end
	}
	mut spans := []SampleSpan{}
	index_fragment_moof(data, items[0], [mdat], InitSegment{ tracks: [track] }, mut spans,
		diagnostic_fragment_au_limit)!
	mut positioned := spans.map(it.sample)
	if edit := track.linear_edit {
		edit.place(mut positioned)!
		if first && (!positioned.any(it.pts == edit.leading) || positioned.any(it.pts < edit.leading)) {
			return error('indexed linear edit does not start at the first presented sample')
		}
	}
	mut result := []DiagnosticVideoSpan{cap: spans.len}
	mut end := mdat.body
	for index, span in spans {
		if span.start != end || span.end - span.start > split_vod_stream_fragment_cap {
			return error('diagnostic MP4 samples must cover mdat in order within the AU limit')
		}
		end = span.end
		result << DiagnosticVideoSpan{ offset: span.start, size: span.end - span.start, sample: positioned[index] }
	}
	if end != mdat.end || result.len == 0 || !result[0].sample.sync {
		return error('diagnostic MP4 is missing an independent, complete video fragment')
	}
	return result
}
