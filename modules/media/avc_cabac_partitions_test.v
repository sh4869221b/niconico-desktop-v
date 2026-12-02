module media

import crypto.sha256
import encoding.binary
import encoding.hex
import os

struct CabacSplitFixture {
	name           string
	height         int
	qp             int
	config         string
	samples        [4]string
	digest         string
	p1_filter_diff [3]int
	p3_filter_diff [3]int
	p1_seam_diff   [2]int
}

// These are length-prefixed native x264 slices. The source generator
// builds and remuxes the sequence without altering the VCL NALs.
const cabac_split_fixtures = [
	CabacSplitFixture{
		name:           'split_64x64'
		height:         64
		qp:             24
		config:         '0164000affe100166764000aacb421342000000300200000030141e244d401000568ee0b2c8bfdf8f800'
		samples:        [
			'00000569658884ffca849d79058743e8733a2b82027166ff917c421743b71b3c7f9df3515aed41fd3f8da1c1a37d9028b31f4d21439b74419c5ee2620bf5d82ddf20a1984ed7a8c87b960e4a5ee14cb3d30052b99e0d4293c9a4a876d2e072b6bb300e76d984b065e493e44f9077f2aac9c58622fb3f3fd27157c98f817935659189b30b7771462682783b7167f85d31bfcff35cee8a63f61e248a6933a1acb546cb658b2f664778080b62cc027900c54f13fad09fa2fdbde499daa2e59ae4ba0b3b2be906b39fa3c2ac12f3ccb224f61871939f0b270c7398c5564214f79d2902df0f4aad98ed3ee379e8c2455dfe21c4f2a11d3039f81f6e6cbf3191958eecf5bab7d85ab8fb29efe293ac9ba032f41e33a36e73466d3df58c344ffaf0b26f419ffc75b7f767f2bb929d8015d55c83ed69f8d860da4550155323aea54a317728979875a01ac0360f345cdd2dc7875d9ce722fa186464ba6336d13290076187626458a55e4f8a19a3ea300f0afaf987a961196d984725558f59551eaa821fe4a2a35def82a794fd8e9a60762eb127077138da5750376486c709b639c9ac182a22306367c7983833c723a1430b76e302e2f52a1750a598165daba94a04742e0f728b335d59ace162e29de1df5bca814048b5117976f627c97c732ba9e8399237e569130e202aa42a3b054dc395d6e0bcfa816baec19ebca2e1d504a7aaa781c37e6560498567d437af64ca332bf1b7f97938072d53e82dfec169fb3b1c4c2261562865c4d7dbda006357e58b5b05fe45a5b5caabffb52f976828151163f5527cc53da90bf5492cd3bde6971025c75898825a56909732e5819627f5b68f82183d4e42fa3d8a31b0aebe4c437b7fd00c2fc6647dbff2c9636ebc88b2a9351b29a73252f13f651c4a9746c7071e1d43e350de1cf25c48c74dc4eb1cd8358787ab6594f0617f72f6951d77791499223c30486825caa7e2ecf5b542d116e44d820409c6fc115a96a52829dc5382dc1187dace4300001caa4189c38daca539d542f1d0654f09ffe844cc074fcce47bd3b6969f7daf6ac7428ec809167f68b3f13a3e28e8dc37b8fb91027ca0ee3506b56b993f156b7685da0ae5641ba8cbf84800bc07b6012302c38b4040e0bd74cc8d8565fb6e945fb878e286ee1f6e2087c7f5fcf37ab6d18660cb33fbc829a36b15dcaf39a5ad2e388be8bfd62ba73882523f86dfa1410bbc425367f328564df76ad982d4fc2ee6435c7952ef9afcb315b4ca683f9b13aedf0151a4b2ae6bc20f026818545f227f6dd7559e38ba52b27a5fc5a8672ff14bed76be96d08ac21c9668d541d01b19e9f5538f21e432a0ca7df8afacdbe1696761085946b94ad081b9cb2337ac7907b5d183141a45822caec311909cff8f3302ec818f5786ad65f37a156a081c17ac652b019ebbe3c917748348e97ec2c4f41089995b849f0dd225b6122aa4ddb2e92762a1f1dc1e1d4be0e55b9d5795d901c5022795f5840cb733c25dc9d53193d8366aac782216e66055306f35e0cc0fec6d00ee46962adb7275d1453588d49276e6dc25371057b5752a003fb2886f1d7e8c28714fd5be7f8d529cbba8ddce97d6cb3fe5f0f040ddb8412e9b6a1ddf93622cd07b8493c019192b8833bc86c596c2f88acea97618eeacaeee86ee89e4dfea4d63a3082e7d271eef046df0d070dcb1f57375bb50d31ddc52e36a8034dd59d20ad12f5b7b2579c1f0934fb1458da9567bb5fd2e3055fda8fd86a9b890f3e473c976000020846ab9c8e4b2d83f0c07ba973be4cb16e5196de70d4c37aa3466da0b7778c622521fb59979e2faba95a28d3095de13fb7b7579ffeb7660db13f1ecf343801fa682324be93275694a07dfbd5286c249019067953c8b814fab6be3fd532d5f0aa3bbd698f5b2b61371c43e73ce5ba905aa1850537cd3677ce714be738db66ef56d7eab81f0b4eb',
			'00000018419a23ff8bd556401e9af38d49eb27c0f3e9d4e9d254f757',
			'0000000c419a43ffb7ca223ee9890371',
			'00000007419a63ff00cf80',
		]!
		digest:         'f16092a04a43e7e4e7a717a5e2ec692f04df2557839d541cc12c3dbf7660a02a'
		p1_filter_diff: [
			162,
			32,
			16,
		]!
		p3_filter_diff: [
			162,
			32,
			16,
		]!
		p1_seam_diff:   [
			27,
			30,
		]!
	},
	CabacSplitFixture{
		name:           'residual_64x32'
		height:         32
		qp:             19
		config:         '0164000affe100156764000aacb422d08000000300800000050789135001000668ee07cb22c0fdf8f800'
		samples:        [
			'00000451658884ff667692c65e9c450d123b38fa13188c4f56dbbfff9eb26dfc423af5280442bb55a762fef4bc012c4b7fc508b1af8ccc63b3d75fe39a3583443d3988e8982b2db09b602fee3793724d1e144b9af57c0aa6ad31207927daa7dd16791687073b2afa6a72767e73555da271e54fc9829f7ed98bb1de8ae081a7f89e0fe15b5e8177799fb0bb946626027bd80c15fba7c3759e1b8c3f1057a721440302e1c4d339d4e0ab5a0ee532b32d65349f6841cd74887500b9db2e8ae9954d6d60e1a430c6c2c389e227f2989a44ad28bdf136bb834165d3d169acac585f6201152e2e11832438d586331ba96aa5e914e1431784fe7d339acf2f910757dd880aa534bd906dc7ccba69b6a720a691e293dd35d1eead2fd86af598864a0b61de4a9cbc5f0b24a4aace961aad201526fc35b7d572c13bd159c728f4bb87167c3c68a3c1812015ef2801a22da5812828ff415748d1e763613970fec7047f2e2c744031eb5132067fd5eb42aa5048d26f6988bd453230daf721a67484e03cf11e6ab9f251a3a0435f252da63fb83f5f7689f6c3e7cac6430af185e81370d6d05320711dbaaf6dbf8ee2bdb670eefb3e327d4fcbc7ac8a920182243415c77567c1e49fca01e92fef015adb3482964203b0eb0e94665fb03e52a76fde944279df996918660aba6cb49cd2000a17b5aa1a88202a33a2763b498448abba80d8b646e9c15a9fe2f75b9429dab9e5a077403e54daf42e0be39e846f4bbef42f4aaa7fff32ce64e0882994ffd799394b80b7c75bc08868a46c1436e5decae8b39fad17467d91e4401b3565341819945a170598ae7f04a28bcb26260dea234c12ad54a577fcb47dfa7a0973ee387f2164c8b822613ea6658f828832bbe9f31abc223919bb4461649c2825f8a3fd4b18440cbd534010c7bde557a88ca06865247175a2509dec61b10a61dce2d1a68aa003918b328aa29ba892080bc34deea41265f0c829bd0707dbe8f8a1dc258c53ebfc408df7c2721c886ba49937c95680743bf5b8544fa0d3e166d60339ffadd5d5e79a3866db3a3e9efd1a29475a0f199fc529c83f3e71fef8a71422c787daab84faea004c497e064b357d7c2d27fb301fc79b591be7cd0df8f0c2dd864edeb18a1c4c62a0a7ea166c8683a3016da2a14d701fbed5777c0bb7d636454308bc2b05698d1fdef3221c758fce210d547f7d26939903c4799131e8db39445cdcdc6d4bf531bd78176305e451234d9278dd56d8bdc9974ea3f3f934f08a6c9868863291de118a18ae4206fe6795f32caa22910f6732a33ae289242a220c498d95f073da88bf23131ea1cedece70128a999c5dee97d4da0e8cf302277a6eb08157601409882a7b48e01ef67babae8eef2cfcde5e11922b065211cd7f2ff0b719d69c28b2cb7671aac3ea721218f3e75f0ebac323aea129d91ec0f2bfa10fd47b34bd1b5488ecae818364e12197e6626f07d410ef68d368bf334c1b3673d1233f852bcecc162eae7307ae102c3672282aa65b100e796c61f47041df6a76f8b2edcb38d2c1959f0184d1da071eaf9893',
			'00000010419a23ffcba14ba166f20cbdbe87c97e',
			'00000014419a43ffcba12b984cad8030b3b58cf604de08f7',
			'00000007419a63fff3f780',
		]!
		digest:         '062f03b9f757eed91c1bfee391ccea7ec14508fcadf97a86c72136bcf2150239'
		p1_filter_diff: [
			0,
			0,
			2,
		]!
		p3_filter_diff: [
			4,
			0,
			1,
		]!
		p1_seam_diff:   [
			0,
			0,
		]!
	},
]!

fn test_cabac_native_split_partitions_and_filtered_references() ! {
	dir := os.getenv('NICO_AVC_CABAC_PARTITIONS_TESTDATA')
	for fixture in cabac_split_fixtures {
		track := Track{
			id:        1
			codec:     .avc
			timescale: 1200000
			config:    hex.decode(fixture.config)!
		}
		mut samples := []Sample{cap: fixture.samples.len}
		for i, raw in fixture.samples {
			samples << Sample{
				track_id:  track.id
				data:      hex.decode(raw)!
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
		for frame in 1 .. samples.len {
			fixture.check_p_syntax(decoder, samples[frame], frame)!
		}
		size := 64 * fixture.height * 3 / 2
		mut pixels := []u8{cap: 4 * size}
		for i, sample in samples {
			if i == 1 {
				// Reach slice decoding with a matching prefix and an incomplete NAL.
				mut short := sample.data[..sample.data.len - 1].clone()
				binary.big_endian_put_u32(mut short, u32(short.len - 4))
				if _ := decoder.decode(Sample{ ...sample, data: short }) {
					assert false, 'accepted a truncated split picture'
				}
			}
			frame := decoder.decode(sample)!
			assert frame.width == 64 && frame.height == fixture.height
			assert frame.pts == sample.pts && frame.timescale == sample.timescale
			pixels << frame.y
			pixels << frame.cb
			pixels << frame.cr
		}
		assert pixels.len == 4 * size
		assert pixels[..size] != pixels[size..2 * size]
		assert pixels[size..2 * size] != pixels[2 * size..3 * size]
		assert pixels[2 * size..3 * size] == pixels[3 * size..]
		assert sha256.sum(pixels).hex() == fixture.digest
		if dir != '' {
			assert pixels == os.read_bytes(os.join_path(dir, fixture.name + '.yuv'))!
			control := os.read_bytes(os.join_path(dir, fixture.name + '_unfiltered_p.yuv'))!
			fixture.check_filter_control(pixels, control, size)
		}
	}
}

fn (f CabacSplitFixture) check_filter_control(pixels []u8, control []u8, size int) {
	assert control.len == pixels.len && control[..size] == pixels[..size]
	luma := 64 * f.height
	for frame in [1, 3] {
		pos := frame * size
		mut diff := [3]int{}
		mut seam := [2]int{}
		for index, pixel in pixels[pos..pos + size] {
			if pixel != control[pos + index] {
				plane := if index < luma {
					0
				} else if index < luma * 5 / 4 {
					1
				} else {
					2
				}
				diff[plane]++
				if plane == 0 && frame == 1 {
					x, y := index % 64, index / 64
					// Count the pixels touching both internal seams away from MB edges.
					seam[0] += int(x > 16 && x < 31 && y % 16 in [7, 8])
					seam[1] += int(x in [39, 40] && y % 16 !in [0, 15])
				}
			}
		}
		for plane in 0 .. 3 {
			assert diff[plane] == if frame == 1 {
				f.p1_filter_diff[plane]
			} else {
				f.p3_filter_diff[plane]
			}
		}
		if frame == 1 {
			assert seam[0] == f.p1_seam_diff[0] && seam[1] == f.p1_seam_diff[1]
		}
	}
}

fn (f CabacSplitFixture) check_p_syntax(decoder AvcDecoder, sample Sample, frame int) ! {
	width := decoder.sps.mb_width
	height := decoder.sps.mb_height
	blocks := width * height
	nal := avc_sample_nal(sample, decoder.length_size)!
	mut header := avc_cabac_vcl_reader(nal)!
	qp, filter := avc_p_header(mut header, decoder.sps, decoder.pps, u32(frame))!
	assert qp == f.qp && filter == AvcDeblock{true, 0, 0}
	mut entropy := avc_cabac_start(header, avc_cabac_single_slice_budget(nal.len, blocks)!)!
	mut models := avc_cabac_p_models(qp)
	mut deltas := avc_motion_grid(width, height)
	mut motions := avc_motion_grid(width, height)
	mut states := []AvcCabacPState{len: blocks}
	mut counts := []u8{len: blocks * 16}
	split_picture := frame == 1 || (frame == 2 && f.height == 32)
	for pos in 0 .. blocks {
		col, row := pos % width, pos / width
		left := if col > 0 { states[pos - 1] } else { AvcCabacPState{} }
		above := if row > 0 { states[pos - width] } else { AvcCabacPState{} }
		mb := avc_cabac_p_macroblock(mut entropy, mut models, decoder.pps.transform8x8,
			AvcCabacPNeighbors{left, above}, 0, pos, mut deltas)!
		shape := if split_picture && col in [1, 2] { u32(col) } else { u32(0) }
		luma_flags := if frame == 2 {
			if f.height == 32 && pos == 1 {
				16
			} else if f.height == 64 && pos == 0 {
				1
			} else {
				0
			}
		} else {
			0
		}
		assert mb.mb_type == shape && mb.skipped == (shape == 0 && luma_flags == 0)
		assert mb.chroma_pattern == 0 && mb.qp_delta == 0
		assert mb.pattern == int(luma_flags != 0) && mb.luma_flags == luma_flags
		if luma_flags != 0 {
			i := if f.height == 32 { 4 } else { 0 }
			block := mb.luma_blocks[i]
			assert block.count == 3
			assert block.values[0] == 2 && block.values[avc_zigzag4[10]] == 1
				&& block.values[avc_zigzag4[15]] == 2
			counts[(row * 4 + i / 4) * width * 4 + col * 4 + i % 4] = block.count
		}
		part_count := 1 + int(shape != 0)
		for part_index in 0 .. part_count {
			part := avc_p_partition(pos, width, mb.mb_type, part_index)
			pred := motions.predict(part, mb.skipped)
			delta := mb.mvds[part_index]
			mv := AvcMotion{pred.x + delta.x, pred.y + delta.y}
			if shape == 1 {
				assert mv == if part_index == 0 {
					AvcMotion{}
				} else {
					AvcMotion{8, 0}
				}
				assert delta == if part_index == 1 {
					AvcMotion{8, 0}
				} else if row > 0 {
					AvcMotion{-8, 0}
				} else {
					AvcMotion{}
				}
			} else if shape == 2 {
				assert mv == if part_index == 0 {
					AvcMotion{0, 8}
				} else {
					AvcMotion{}
				}
				assert delta == if part_index == 0 {
					AvcMotion{0, 8}
				} else if row == 0 {
					AvcMotion{0, -8}
				} else {
					AvcMotion{}
				}
			} else {
				assert delta == AvcMotion{} && mv == AvcMotion{}
			}
			motions.store(part, mv)
		}
		states[pos] = mb.state()
		entropy.end_macroblock(pos + 1 == blocks)!
	}
	if split_picture {
		picture := AvcDeblockPicture{
			width:        width
			height:       height
			luma_counts:  counts
			motion_cells: motions.cells
		}
		// At y=8 in MB1, the upper 4x4 has a residual only in the smaller fixture's P2.
		assert picture.strength(1, 1, 20, 36) == if frame == 1 {
			1
		} else {
			2
		}
		assert picture.strength(2, 2, 9, 10) == 1 // Vertical seam at x=40 in MB2.
	}
}

fn test_cabac_split_uses_the_first_partition_mvd_per_component() ! {
	// From Tables 9-37, 9-39 and 9-41 and the arithmetic interval tables.
	// The second MVD starts with ctx41/49 after (-3,+33) in part zero.
	for index, raw in ['e4c4a4703b60', 'f124a4703b60'] {
		mut entropy := avc_cabac_start(Bits{ data: hex.decode(raw)! }, 60)!
		mut models := avc_cabac_p_models(24)
		mut deltas := avc_motion_grid(1, 1)
		mb := avc_cabac_p_macroblock(mut entropy, mut models, false, AvcCabacPNeighbors{},
			0, 0, mut deltas)!
		assert mb.mb_type == u32(index + 1) && !mb.skipped
		assert mb.mvds[0] == AvcMotion{-3, 33} && mb.mvds[1] == AvcMotion{-1, 2}
		assert mb.pattern == 0 && mb.chroma_pattern == 0
		entropy.end_macroblock(true)!
		assert entropy.bits.pos == 43
	}
}

fn test_cabac_split_rejects_p8x8_and_truncated_second_mvd() ! {
	// Independent ITU arithmetic vectors, with an empty 1x1 neighbour grid.
	for index, raw in ['c2c0', 'e3957e', 'f0cc34'] {
		mut entropy := avc_cabac_start(Bits{ data: hex.decode(raw)! }, 60)!
		mut models := avc_cabac_p_models(24)
		mut deltas := avc_motion_grid(1, 1)
		message := if _ := avc_cabac_p_macroblock(mut entropy, mut models, false, AvcCabacPNeighbors{},
			0, 0, mut deltas)
		{
			return error('accepted an unsupported or truncated split macroblock')
		} else {
			err.msg()
		}
		if index == 0 {
			assert message == 'High AVC CABAC P_8x8 is unsupported'
			assert entropy.bits.pos == 11 && !deltas.at(0, 0).ready
		} else {
			assert message == 'truncated or invalid codec bit field'
			assert entropy.bits.pos == 24
			assert deltas.at(0, 0).ready
			assert deltas.at(0, 0).vector == if index == 1 {
				AvcMotion{8, 0}
			} else {
				AvcMotion{3, 0}
			}
			x, y := if index == 1 { 0, 2 } else { 2, 0 }
			assert !deltas.at(x, y).ready
		}
	}
}
