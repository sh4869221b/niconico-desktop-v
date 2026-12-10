module media

import encoding.binary

const max_init_size = 4 * 1024 * 1024
const max_fragment_size = 32 * 1024 * 1024
const max_boxes = 4096
const max_tracks = 32
const max_samples = 16384
const max_timestamp = i64(9223372036854775807)

pub enum Codec {
	avc
	aac
}

pub struct Track {
pub:
	id        u32
	timescale u32
	codec     Codec
	config    []u8
mut:
	duration u32
	size     u32
	flags    u32
	linear_edit ?Mp4LinearEdit
}

pub struct InitSegment {
pub:
	tracks []Track
}

pub struct Sample {
pub:
	track_id  u32
	data      []u8
	dts       i64
	pts       i64
	duration  u32
	timescale u32
	sync      bool
}

struct Box {
	kind  string
	start int
	body  int
	end   int
}

struct Bytes {
	data []u8
mut:
	pos int
}

fn (mut r Bytes) take(n int) ![]u8 {
	if n < 0 || n > r.data.len - r.pos {
		return error('truncated MP4 field')
	}
	start := r.pos
	r.pos += n
	return r.data[start..r.pos]
}

fn (mut r Bytes) read_u8() !u8 {
	data := r.take(1)!
	return data[0]
}

fn (mut r Bytes) read_u16() !u16 {
	return binary.big_endian_u16(r.take(2)!)
}

fn (mut r Bytes) read_u32() !u32 {
	return binary.big_endian_u32(r.take(4)!)
}

fn (mut r Bytes) read_u64() !u64 {
	return binary.big_endian_u64(r.take(8)!)
}

fn boxes(data []u8, start int, end int) ![]Box {
	mut result := []Box{}
	mut pos := start
	for pos < end {
		if result.len >= max_boxes {
			return error('MP4 box count limit exceeded')
		}
		mut r := Bytes{
			data: data[pos..end]
		}
		mut size := u64(r.read_u32()!)
		kind := r.take(4)!.bytestr()
		if size == 1 {
			size = r.read_u64()!
		} else if size == 0 && start == 0 {
			size = u64(end - pos)
		}
		if kind == 'uuid' {
			r.take(16)!
		}
		if size < u64(r.pos) || size > u64(end - pos) {
			return error('invalid MP4 box size')
		}
		result << Box{
			kind:  kind
			start: pos
			body:  pos + r.pos
			end:   pos + int(size)
		}
		pos += int(size)
	}
	return result
}

fn child(items []Box, kind string) !Box {
	mut found := false
	mut result := Box{}
	for item in items {
		if item.kind == kind {
			if found {
				return error('duplicate MP4 ${kind} box')
			}
			found = true
			result = item
		}
	}
	if !found {
		return error('missing MP4 ${kind} box')
	}
	return result
}

fn box_bytes(data []u8, item Box) Bytes {
	return Bytes{
		data: data[item.body..item.end]
	}
}

fn reject_boxes(items []Box, forbidden []string) ! {
	for item in items {
		if item.kind in forbidden {
			return error('unsupported MP4 box: ${item.kind}')
		}
	}
}

fn full_box(mut r Bytes) !(u8, u32) {
	word := r.read_u32()!
	return u8(word >> 24), word & 0xffffff
}

fn time_field(data []u8, item Box) !u32 {
	mut r := box_bytes(data, item)
	version, flags := full_box(mut r)!
	if (item.kind == 'tkhd' && flags & ~u32(15) != 0) || (item.kind != 'tkhd' && flags != 0) {
		return error('invalid MP4 time box flags')
	}
	header_size := match item.kind {
		'tkhd' { 84 }
		'mdhd' { 24 }
		'mvhd' { 100 }
		else { return error('unexpected MP4 time box') }
	}
	if version > 1 || r.data.len != header_size + 12 * int(version) {
		return error('invalid MP4 time box version or length')
	}
	r.take(if version == 0 { 8 } else { 16 })!
	value := r.read_u32()!
	if value == 0 {
		return error('invalid MP4 track ID or timescale')
	}
	return value
}

fn read_track(data []u8, trak Box, movie_scale u32, allow_linear_edit bool) !Track {
	track_boxes := boxes(data, trak.body, trak.end)!
	if !allow_linear_edit {
		reject_boxes(track_boxes, ['edts'])!
	}
	id := time_field(data, child(track_boxes, 'tkhd')!)!
	mdia := child(track_boxes, 'mdia')!
	media_boxes := boxes(data, mdia.body, mdia.end)!
	timescale := time_field(data, child(media_boxes, 'mdhd')!)!
	edits := track_boxes.filter(it.kind == 'edts')
	linear_edit := if edits.len > 0 {
		edit_box := child(edits, 'edts')!
		?Mp4LinearEdit(mp4_linear_edit(data, edit_box, movie_scale, timescale)!)
	} else {
		none
	}
	mut handler := box_bytes(data, child(media_boxes, 'hdlr')!)
	if handler.read_u32()! != 0 || handler.read_u32()! != 0 {
		return error('invalid MP4 handler header')
	}
	handler_type := handler.take(4)!.bytestr()
	handler.take(12)!
	minf := child(media_boxes, 'minf')!
	media_info := boxes(data, minf.body, minf.end)!
	dinf := child(media_info, 'dinf')!
	data_refs := boxes(data, dinf.body, dinf.end)!
	mut dref := box_bytes(data, child(data_refs, 'dref')!)
	if dref.read_u32()! != 0 || dref.read_u32()! != 1 || dref.read_u32()! != 12
		|| dref.take(4)!.bytestr() != 'url ' || dref.read_u32()! != 1 || dref.pos != dref.data.len {
		return error('MP4 data must be stored in the same resource')
	}
	stbl := child(media_info, 'stbl')!
	table_boxes := boxes(data, stbl.body, stbl.end)!
	for name in ['stts', 'stsc', 'stco', 'co64', 'stsz', 'stz2', 'ctts'] {
		for table in table_boxes {
			if table.kind != name {
				continue
			}
			mut sample_table := box_bytes(data, table)
			sample_table.read_u32()!
			if name in ['stsz', 'stz2'] {
				sample_table.read_u32()!
			}
			if sample_table.read_u32()! != 0 || sample_table.pos != sample_table.data.len {
				return error('expected empty MP4 initialization sample table')
			}
		}
	}
	stsd := child(table_boxes, 'stsd')!
	mut desc := box_bytes(data, stsd)
	if desc.read_u32()! != 0 || desc.read_u32()! != 1 {
		return error('expected one MP4 sample description')
	}
	descriptions := boxes(data, stsd.body + desc.pos, stsd.end)!
	if descriptions.len != 1 {
		return error('invalid MP4 sample description')
	}
	entry := descriptions[0]
	codec, header, config_name := match entry.kind {
		'avc1' { Codec.avc, 78, 'avcC' }
		'mp4a' { Codec.aac, 28, 'esds' }
		else { return error('unsupported MP4 sample entry') }
	}
	if codec == .aac {
		if edit := linear_edit {
			if edit.media_start != 0 {
				return error('MP4 linear edit does not support AAC priming removal')
			}
		}
	}
	if entry.end - entry.body < header {
		return error('truncated MP4 sample entry')
	}
	mut fields := box_bytes(data, entry)
	fields.take(6)!
	if fields.read_u16()! != 1 {
		return error('invalid MP4 sample data reference')
	}
	if codec == .aac && fields.read_u16()! != 0 {
		return error('unsupported MP4 audio sample entry version')
	}
	if (codec == .avc && handler_type != 'vide') || (codec == .aac && handler_type != 'soun') {
		return error('MP4 codec and handler mismatch')
	}
	entry_boxes := boxes(data, entry.body + header, entry.end)!
	reject_boxes(entry_boxes, ['sinf', 'tenc'])!
	conf := child(entry_boxes, config_name)!
	if conf.body == conf.end || conf.end - conf.body > 65536 {
		return error('invalid MP4 codec configuration size')
	}
	return Track{
		linear_edit: linear_edit
		id:        id
		timescale: timescale
		codec:     codec
		config:    data[conf.body..conf.end].clone()
	}
}

// parse_init accepts self-contained clear fragmented MP4 initialization bytes.
pub fn parse_init(data []u8) !InitSegment {
	return parse_mp4_init(data, false)
}

fn parse_mp4_init(data []u8, allow_linear_edit bool) !InitSegment {
	if data.len > max_init_size {
		return error('MP4 initialization exceeds size limit')
	}
	items := boxes(data, 0, data.len)!
	ftyp := child(items, 'ftyp')!
	moov := child(items, 'moov')!
	type_size := ftyp.end - ftyp.body
	if ftyp.start >= moov.start || type_size < 8 || type_size % 4 != 0 {
		return error('invalid MP4 initialization file type')
	}
	reject_boxes(items, ['mdat', 'moof', 'pssh'])!
	movie := boxes(data, moov.body, moov.end)!
	reject_boxes(movie, ['pssh'])!
	movie_scale := time_field(data, child(movie, 'mvhd')!)!
	mvex := child(movie, 'mvex')!
	extends := boxes(data, mvex.body, mvex.end)!
	mut tracks := []Track{}
	for item in movie {
		if item.kind != 'trak' {
			continue
		}
		if tracks.len >= max_tracks {
			return error('MP4 track count limit exceeded')
		}
		track := read_track(data, item, movie_scale, allow_linear_edit)!
		if tracks.any(it.id == track.id) {
			return error('duplicate MP4 track ID')
		}
		tracks << track
	}
	if tracks.len == 0 {
		return error('missing MP4 tracks')
	}
	mut seen := map[u32]bool{}
	for item in extends {
		if item.kind != 'trex' {
			continue
		}
		mut r := box_bytes(data, item)
		if r.read_u32()! != 0 {
			return error('unsupported MP4 trex version or flags')
		}
		id := r.read_u32()!
		mut index := -1
		for n, track in tracks {
			if track.id == id {
				index = n
				break
			}
		}
		if index < 0 {
			return error('unknown MP4 trex track')
		}
		if id in seen || r.read_u32()! != 1 {
			return error('duplicate MP4 trex or unsupported description index')
		}
		seen[id] = true
		tracks[index].duration = r.read_u32()!
		tracks[index].size = r.read_u32()!
		tracks[index].flags = r.read_u32()!
		if r.pos != r.data.len {
			return error('invalid MP4 trex size')
		}
	}
	if seen.len != tracks.len {
		return error('missing MP4 trex track defaults')
	}
	return InitSegment{
		tracks: tracks
	}
}

struct FragmentTrack {
	track    Track
	duration u32
	size     u32
	flags    u32
}

fn fragment_track(data []u8, header Box, init InitSegment) !FragmentTrack {
	mut r := box_bytes(data, header)
	version, flags := full_box(mut r)!
	if version != 0 || (flags & ~u32(0x02003a)) != 0 || (flags & 0x020000) == 0 {
		return error('unsupported MP4 tfhd flags or non-relative addressing')
	}
	id := r.read_u32()!
	track := init.tracks.filter(it.id == id)[0] or { return error('unknown MP4 fragment track') }
	if (flags & 2) != 0 && r.read_u32()! != 1 {
		return error('unsupported MP4 fragment description index')
	}
	duration := if (flags & 8) != 0 { r.read_u32()! } else { track.duration }
	size := if (flags & 16) != 0 { r.read_u32()! } else { track.size }
	sample_flags := if (flags & 32) != 0 { r.read_u32()! } else { track.flags }
	if r.pos != r.data.len {
		return error('invalid MP4 tfhd size')
	}
	return FragmentTrack{
		track:    track
		duration: duration
		size:     size
		flags:    sample_flags
	}
}

fn base_decode_time(data []u8, item Box) !i64 {
	mut r := box_bytes(data, item)
	version, flags := full_box(mut r)!
	if version > 1 || flags != 0 {
		return error('invalid MP4 tfdt version or flags')
	}
	value := if version == 1 { r.read_u64()! } else { u64(r.read_u32()!) }
	if r.pos != r.data.len || value > u64(max_timestamp) {
		return error('invalid MP4 decode timestamp')
	}
	return i64(value)
}

struct RunCursor {
mut:
	offset i64 = -1
	dts    i64
}

struct SampleSpan {
	sample Sample
	start  int
	end    int
}

fn parse_run(data []u8, item Box, moof Box, mdats []Box, fields FragmentTrack, mut cursor RunCursor, mut spans []SampleSpan, sample_budget int) !RunRange {
	mut r := box_bytes(data, item)
	version, flags := full_box(mut r)!
	if version > 1 || (flags & ~u32(0x000f05)) != 0 || (flags & 0x404) == 0x404 {
		return error('unsupported MP4 trun version or flags')
	}
	count := r.read_u32()!
	if count == 0 || count > u32(sample_budget - spans.len) {
		return error('invalid MP4 sample count')
	}
	if (flags & 1) != 0 {
		cursor.offset = i64(moof.start) + i64(i32(r.read_u32()!))
	}
	first_flags := if (flags & 4) != 0 { r.read_u32()! } else { fields.flags }
	mdat := mdats.filter(cursor.offset >= i64(it.body) && cursor.offset < i64(it.end))[0] or {
		return error('MP4 run offset is outside media data')
	}
	start := cursor.offset
	for index in 0 .. int(count) {
		duration := if (flags & 0x100) != 0 { r.read_u32()! } else { fields.duration }
		size := if (flags & 0x200) != 0 { r.read_u32()! } else { fields.size }
		sample_flags := if (flags & 0x400) != 0 {
			r.read_u32()!
		} else if index == 0 {
			first_flags
		} else {
			fields.flags
		}
		cto := if (flags & 0x800) != 0 { r.read_u32()! } else { u32(0) }
		delta := if version == 1 { i64(i32(cto)) } else { i64(cto) }
		if size == 0 || i64(size) > i64(mdat.end) - cursor.offset {
			return error('MP4 sample exceeds media data')
		}
		if duration == 0 || cursor.dts > max_timestamp - i64(duration)
			|| (delta > 0 && cursor.dts > max_timestamp - delta) {
			return error('invalid MP4 sample timing')
		}
		spans << SampleSpan{
			sample: Sample{
				track_id:  fields.track.id
				dts:       cursor.dts
				pts:       cursor.dts + delta
				duration:  duration
				timescale: fields.track.timescale
				sync:      (sample_flags & 0x10000) == 0
			}
			start:  int(cursor.offset)
			end:    int(cursor.offset + i64(size))
		}
		cursor.offset += i64(size)
		cursor.dts += i64(duration)
	}
	if r.pos != r.data.len {
		return error('invalid MP4 trun size')
	}
	return RunRange{
		start: start
		end:   cursor.offset
	}
}

// demux_fragment returns samples in box and decode order, with track-local
// timestamps and payloads owned independently of the input.
pub fn demux_fragment(init InitSegment, data []u8) ![]Sample {
	if data.len > max_fragment_size {
		return error('MP4 fragment exceeds size limit')
	}
	items := boxes(data, 0, data.len)!
	reject_boxes(items, ['pssh', 'moov'])!
	mut spans := []SampleSpan{}
	mut pos := 0
	for pos < items.len {
		moof := items[pos]
		pos++
		if moof.kind == 'mdat' {
			return error('MP4 media data precedes its fragment')
		}
		if moof.kind != 'moof' {
			continue
		}
		mut mdats := []Box{}
		for pos < items.len && items[pos].kind != 'moof' {
			if items[pos].kind == 'mdat' {
				mdats << items[pos]
			}
			pos++
		}
		if mdats.len == 0 {
			return error('MP4 moof has no following mdat')
		}
		index_fragment_moof(data, moof, mdats, init, mut spans, max_samples)!
	}
	if spans.len == 0 {
		return error('missing MP4 media samples')
	}
	// Copy only after validating every run, including the overlap checks.
	mut samples := []Sample{cap: spans.len}
	for span in spans {
		samples << Sample{
			...span.sample
			data: data[span.start..span.end].clone()
		}
	}
	return samples
}

// Index one moof against its verified mdat extents without reading payloads.
fn index_fragment_moof(data []u8, moof Box, mdats []Box, init InitSegment, mut spans []SampleSpan, sample_budget int) ! {
	fragment := boxes(data, moof.body, moof.end)!
	reject_boxes(fragment, ['pssh', 'senc', 'saiz', 'saio', 'uuid'])!
	mut header := box_bytes(data, child(fragment, 'mfhd')!)
	if header.read_u32()! != 0 || header.data.len != 8 {
		return error('invalid MP4 fragment header')
	}
	mut seen := map[u32]bool{}
	mut ranges := []RunRange{}
	for item in fragment {
		if item.kind != 'traf' {
			continue
		}
		fields := boxes(data, item.body, item.end)!
		reject_boxes(fields, ['senc', 'saiz', 'saio', 'sgpd', 'sbgp', 'uuid'])!
		track := fragment_track(data, child(fields, 'tfhd')!, init)!
		if track.track.id in seen || seen.len >= max_tracks {
			return error('duplicate or excessive MP4 track fragments')
		}
		seen[track.track.id] = true
		mut cursor := RunCursor{
			dts: base_decode_time(data, child(fields, 'tfdt')!)!
		}
		for field in fields {
			if field.kind == 'trun' {
				ranges << parse_run(data, field, moof, mdats, track, mut cursor, mut
					spans, sample_budget)!
			}
		}
		if cursor.offset < 0 {
			return error('MP4 track fragment has no runs')
		}
	}
	if seen.len == 0 {
		return error('MP4 fragment has no tracks')
	}
	ranges.sort(a.start < b.start)
	for n in 1 .. ranges.len {
		if ranges[n].start < ranges[n - 1].end {
			return error('overlapping MP4 run data')
		}
	}
}

struct RunRange {
	start i64
	end   i64
}
