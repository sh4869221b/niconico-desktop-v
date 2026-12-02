module media

import crypto.sha256
import encoding.binary
import encoding.hex
import os

struct CabacQpFixture {
	name          string
	width         int
	height        int
	config        string
	samples       [4]string
	slice_qps     [4]int
	qps           [4][6]int
	skip_masks    [3]int
	chroma_offset int
	deblock       AvcDeblock
	edge_changes  [4]int
	digest        string
}

// Encoder-produced avcC and length-prefixed slices, with independent
// syntax traces and pixel digests. The original VCL bytes are preserved.
const cabac_qp_fixtures = [
	CabacQpFixture{
		name:          'aq_2x2'
		width:         32
		height:        32
		config:        '0164000affe100166764000aacb44b42000003000200000300141e244d4001000568ee07f2c0fdf8f800'
		samples:       [
			'0000008b6588843afd46b97bd642931780dab47c700601e3f52f356c7aba1a32ab2c075e128b2b844e9f38aa35855a71c615ba8822245b67c1e354009ee897c5d822522381abfd64dc54929b0057b30f0fa14c9f1f546425b3f6ba6400fcde6156362cb91fd403e1b3bee6584ce1048039bc0a045c14bee19697fca88174a81c413bbf6f02bdc83d601015ff1e239f',
			'000000ef419a225564e60fb57d74457e87d5f18accfbc0e352171334b6c9452edada047dff02d11d6346b7a7938c50f60a8f250e6f6ca1ab934e677c83c944882ab581b5af05ef19be6bab18c511a10194399fd90a62d5db75d7f7f7703250f1bd62533bf69044a8305d364b595117e94a464a52bb2e499c4c26c2ab0f8b5a8d784c0ed410bc767a53c0ef0fbf3a1a1f6fdfe0b7f625afcb3bb64c3d5ed566f81ef80d9ee5e52fa214ad2c7aa64681ac9d72bf27a54018f81dc59f0e42455b535b8dd65c64e93aeff2e74208b7f9489865b7ee043550978aa5835d50c68187c8d33ab14d20d9bd63bcb4025de0f5ab9514fc7f',
			'00000031419a422d7f83b74467ddf2fe453b9df2f57fd17a6fd2f35ce464a6a4bb52841ef0f9ba72efa31bd213b30755044894c5eb',
			'00000007419a62357ffe56',
		]!
		slice_qps:     [
			16,
			17,
			14,
			13,
		]!
		qps:           [
			[16, 19, 16, 18, 0, 0]!,
			[17, 19, 17, 19, 0, 0]!,
			[14, 14, 14, 16, 0, 0]!,
			[13, 13, 13, 13, 0, 0]!,
		]!
		skip_masks:    [
			0,
			6,
			15,
		]!
		chroma_offset: 0
		digest:        '7e9d7a007096c2b5d8c721f11d8b5dd71df331281f2e98b201ddbe0c070a183f'
	},
	CabacQpFixture{
		name:          'aq_deblock_2x3'
		width:         32
		height:        48
		config:        '0164000affe100166764000aacb44f42000003000200000300141e244d4001000568ee0f2c8bfdf8f800'
		samples:       [
			'000000a365888413313ffc61d688cabde41c608ccfa2eecec59462b5a16a73c51d27fe2fc3303ea2ad4d18e51a485d46adb599fe4df23063c91d809eebd91eab87d96a72e0ca1d8dd6331b9bb801967f02c42ebef063034f9ef89f93a9e017992a92e278c78f120d75c504fc9800ac4d437398f77f22626aadb4eba5b93543b7564a24ed0c5897cd6b9353df9774f144397b6b5b93426a9155f6a108a1b2dfe33ca6324fa3649b',
			'00000086419a2259894582cbbf846bd9073ee0c8da31672a26c7f3031664c680716dcdd9f3a935cbdf347f1baad6bb6cd8d908c907a3b79126b245450155e390394466c389e5457b912e506ddd0acfa8b536584b8765ad3f7c379e978915e3f294026085e7e13ac2ac2a6a934b754f6bca7ca6b4c2bee45bdf02c965634cba9b860f1a3ab631603b63c0',
			'00000074419a422e627f6c6e6227d43e2019b9da5ae38da43896c808c13669114f8ab34442c57697ff003d08c9b5ebf8b45f9cc8b6ea7916837b68235a3744aa99cd825db18a325852ad5d2f55c85b7a087b50afb37a7ef0c56bd950378fe344cd740ca3afbeedd5b5f34f4beb20be4d4bc1cdf428a34827',
			'00000008419a622e627ffc33',
		]!
		slice_qps:     [
			19,
			21,
			18,
			18,
		]!
		qps:           [
			[19, 23, 20, 22, 19, 19]!,
			[21, 23, 21, 21, 21, 21]!,
			[18, 20, 18, 20, 18, 20]!,
			[18, 18, 18, 18, 18, 18]!,
		]!
		skip_masks:    [
			0,
			0,
			63,
		]!
		chroma_offset: -2
		deblock:       AvcDeblock{
			enabled:  true
			offset_a: 6
			offset_b: 4
		}
		edge_changes:  [
			47,
			74,
			49,
			94,
		]!
		digest:        'a4548666fb20666aeea1e54e843dd77d0fdf956a9976af8657002d6727c5ff9d'
	},
	CabacQpFixture{
		name:          'aq_deblock_1x3'
		width:         16
		height:        48
		config:        '0164000affe100156764000aacb4bd080000030008000003005078913501000468ee0fcbfdf8f800'
		samples:       [
			'0000005d65888413313ffc61d688cabde41c608ccfa2eecec59462b5a16a73b19a47f4ace159c6cd68c728d242ea356dacd4d95f5d65b51b0ec04f75fc03fee964a04114f991e020b47bb91297c0967e5a3b5876d5ae769a400675b63d94ab689f',
			'0000004b419a225989434bf5dfc2360111df55531c335b7f5fd8694e2f058f1322a40e6566ff4140f98616f8b28bf922fa3e3b0cb55158418468bd87fb7c3cdf3d26a1f2d1dc467d520893ee11e180',
			'0000004e419a422e627f6f605a1b756f5f7c4e11dc30b91ae34b2b7d23c0103bf770c8c9ec711f402b09687d8019103e8c7033c450d79c01ccb1566bcfab3f4e4d0001b6fd8be38b9fa5d01672d0895998e7',
			'00000008419a622e627ffe30',
		]!
		slice_qps:     [
			19,
			21,
			18,
			18,
		]!
		qps:           [
			[19, 23, 19, 0, 0, 0]!,
			[21, 23, 21, 0, 0, 0]!,
			[18, 20, 20, 0, 0, 0]!,
			[18, 18, 18, 0, 0, 0]!,
		]!
		skip_masks:    [
			0,
			0,
			7,
		]!
		chroma_offset: 0
		deblock:       AvcDeblock{
			enabled:  true
			offset_a: 6
			offset_b: 4
		}
		edge_changes:  [
			0,
			30,
			0,
			46,
		]!
		digest:        '6cf0103ca7b83789c2a7aecb04c5ad9e240ed6d8791a18f56683943afaa6378e'
	},
	CabacQpFixture{
		name:          'aq_skip_3x2'
		width:         48
		height:        32
		config:        '0164000affe100166764000aacb46b42000003000200000300141e244d4001000668ee05cb22c0fdf8f800'
		samples:       [
			'000000cf65888412bffd1b9671c93de41c8034aba9a48cae1ec37797208ed6d77cf0bbc0c858c8cf0334b1b8d97e8d5b6f34e49dc766f6491d201196ef1f4b3476920058d97a2d9dbfcc937dab27efe5aeaffd56312b3078bb3e1b155ed0fb32d9ded6c3bb28030a8394a6f64f239f5cdd3b833731ef135eaccd5d5a73ed51a3b42d3176c68410d58a1be885e3cd985878fe157a8d4a7fa578ad0d8cbb54d1dfcc5368fbe4bb74989ce155f140bcfa2ed5693d1d637944225ed3f71e9cf6fb29dd6189ac9c63f27fc03770e528d8eda34480e1',
			'00000018419a222d7f771c8cc416b99afa757bd514fb259802da43f0',
			'0000000e419a423d7f8339e6e5e3d3dfdd67',
			'00000008419a62155ffea4e0',
		]!
		slice_qps:     [
			17,
			16,
			14,
			11,
		]!
		qps:           [
			[17, 20, 20, 23, 18, 21]!,
			[16, 19, 19, 19, 19, 19]!,
			[14, 14, 14, 14, 14, 14]!,
			[11, 11, 11, 11, 11, 11]!,
		]!
		skip_masks:    [
			28,
			62,
			63,
		]!
		chroma_offset: -2
		digest:        'acdfa12a4924240b98b6397ca542468fd30125e0d5e5c16eacf27298ad872e9a'
	},
]!

fn test_cabac_native_aq_and_filtered_reference() ! {
	dir := os.getenv('NICO_AVC_CABAC_AC_TESTDATA')
	for fixture in cabac_qp_fixtures {
		track := Track{
			id:        1
			codec:     .avc
			timescale: 1200000
			config:    hex.decode(fixture.config)!
		}
		mut samples := []Sample{cap: 4}
		for i, data in fixture.samples {
			samples << Sample{
				track_id:  track.id
				data:      hex.decode(data)!
				dts:       i64(240000 * i)
				pts:       i64(240000 * i)
				duration:  240000
				timescale: track.timescale
				sync:      i == 0
			}
		}
		if dir != '' {
			data := os.read_bytes(os.join_path(dir, fixture.name + '.mp4'))!
			moofs := boxes(data, 0, data.len)!.filter(it.kind == 'moof')
			assert moofs.len == samples.len
			init := parse_init(data[..moofs[0].start])!
			assert init.tracks[0].config == track.config
			assert demux_fragment(init, data[moofs[0].start..])! == samples
		}
		mut decoder := new_avc_decoder(track)!
		fixture.check_syntax(decoder, samples)!
		size := fixture.width * fixture.height * 3 / 2
		mut decoded := []u8{cap: 4 * size}
		for i, sample in samples {
			if i == 1 {
				// A matching length prefix ensures this failure reaches CABAC.
				mut short := sample.data[..sample.data.len - 1].clone()
				binary.big_endian_put_u32(mut short, u32(short.len - 4))
				if _ := decoder.decode(Sample{ ...sample, data: short }) {
					assert false, 'accepted a truncated adaptive-QP P picture'
				}
			}
			frame := decoder.decode(sample)!
			assert frame.width == fixture.width && frame.height == fixture.height
			assert frame.pts == sample.pts && frame.timescale == sample.timescale
			decoded << frame.y
			decoded << frame.cb
			decoded << frame.cr
		}
		assert decoded.len == 4 * size
		assert decoded[..size] != decoded[size..2 * size]
		assert decoded[size..2 * size] != decoded[2 * size..3 * size]
		assert decoded[2 * size..3 * size] == decoded[3 * size..]
		assert sha256.sum(decoded).hex() == fixture.digest
		if dir != '' {
			assert decoded == os.read_bytes(os.join_path(dir, fixture.name + '.yuv'))!
			if fixture.deblock.enabled {
				fixture.check_filter_control(dir, decoded, size)!
			}
		}
	}
}

fn (f CabacQpFixture) check_filter_control(dir string, decoded []u8, size int) ! {
	all_off := os.read_bytes(os.join_path(dir, f.name + '_unfiltered.yuv'))!
	p_off := os.read_bytes(os.join_path(dir, f.name + '_inter_unfiltered.yuv'))!
	assert all_off.len == decoded.len && p_off.len == decoded.len
	assert p_off[..size] == decoded[..size]
	assert p_off[3 * size..] != decoded[3 * size..]
	y_size := f.width * f.height
	for frame, control in [all_off[..y_size], p_off[size..size + y_size]] {
		mut vertical := 0
		mut horizontal := 0
		for i, sample in decoded[frame * size..frame * size + y_size] {
			if sample != control[i] {
				x, y := i % f.width, i / f.width
				vertical += int(x > 0 && x + 1 < f.width && x % 16 in [0, 15])
				horizontal += int(y > 0 && y + 1 < f.height && y % 16 in [0, 15])
			}
		}
		assert [vertical, horizontal]! == [f.edge_changes[2 * frame], f.edge_changes[2 * frame + 1]]!
	}
}

fn (f CabacQpFixture) check_syntax(decoder AvcDecoder, samples []Sample) ! {
	width := decoder.sps.mb_width
	count := width * decoder.sps.mb_height
	assert decoder.pps.chroma_qp_offset == f.chroma_offset
	idr := avc_sample_nal(samples[0], decoder.length_size)!
	mut header := avc_cabac_vcl_reader(idr)!
	slice := avc_slice_header(mut header, decoder.sps, decoder.pps)!
	assert slice.qp == f.slice_qps[0] && slice.deblock == f.deblock
	mut entropy := avc_cabac_start(header, avc_cabac_single_slice_budget(idr.len, count)!)!
	mut models := avc_cabac_i_models(slice.qp)
	mut qp := slice.qp
	mut previous_delta := 0
	mut intra := []AvcCabacIState{len: count}
	for pos in 0 .. count {
		left := if pos % width != 0 { intra[pos - 1] } else { AvcCabacIState{} }
		above := if pos >= width { intra[pos - width] } else { AvcCabacIState{} }
		assert models.bin(mut entropy, 3 + int(left.i16) + int(above.i16))! == 1
		assert entropy.terminate()! == 0
		mb := avc_cabac_i16_macroblock(mut entropy, mut models, AvcCabacINeighbors{left, above},
			previous_delta, false)!
		previous_delta = mb.qp_delta
		assert previous_delta == f.qps[0][pos] - qp
		qp = avc_qp_after_delta(qp, previous_delta)
		assert qp == f.qps[0][pos]
		intra[pos] = mb.state()
		entropy.end_macroblock(pos + 1 == count)!
	}

	for i in 1 .. samples.len {
		nal := avc_sample_nal(samples[i], decoder.length_size)!
		mut p_header := avc_cabac_vcl_reader(nal)!
		p_slice := avc_p_header(mut p_header, decoder.sps, decoder.pps, u32(i))!
		slice_qp := p_slice.qp
		filter := p_slice.deblock
		assert slice_qp == f.slice_qps[i] && filter == f.deblock
		mut bins := avc_cabac_start(p_header, avc_cabac_single_slice_budget(nal.len, count)!)!
		mut prob := avc_cabac_p_models(slice_qp)
		qp = slice_qp
		previous_delta = 0
		mut inter := []AvcCabacPState{len: count}
		mut deltas := avc_motion_grid(width, decoder.sps.mb_height)
		for pos in 0 .. count {
			left := if pos % width != 0 { inter[pos - 1] } else { AvcCabacPState{} }
			above := if pos >= width { inter[pos - width] } else { AvcCabacPState{} }
			mb := avc_cabac_p_macroblock(mut bins, mut prob, decoder.pps.transform8x8,
				AvcCabacPNeighbors{left, above}, previous_delta, pos, mut deltas, 1)!
			assert mb.skipped == (f.skip_masks[i - 1] & (1 << pos) != 0)
			previous_delta = mb.qp_delta
			assert previous_delta == f.qps[i][pos] - qp
			qp = avc_qp_after_delta(qp, previous_delta)
			assert qp == f.qps[i][pos]
			inter[pos] = mb.state()
			bins.end_macroblock(pos + 1 == count)!
		}
	}
}
