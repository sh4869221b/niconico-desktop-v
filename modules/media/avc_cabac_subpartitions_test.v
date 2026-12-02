module media

import crypto.sha256
import encoding.binary
import encoding.hex
import os

struct CabacSubFixture {
	name                string
	width               int
	height              int
	qp                  int
	offset              int
	config              string
	samples             [4]string
	regions             [3][4]int
	signalled_transform [3]int
	inferred_transform  [3]int
	chroma_coded        [3]int
	skip                [3]int
	filter_first        [3]int
	filter_last         [3]int
	digest              string
}

// x264 produced every slice. Expected subtype counts and slice syntax
// were confirmed with a separate ITU table decoder.
const cabac_sub_fixtures = [
	CabacSubFixture{
		name:                'mixed_64x32'
		width:               64
		height:              32
		qp:                  26
		offset:              0
		config:              '0164000affe100156764000aacb422d08000000300800000050789135001000568ee32c8b0fdf8f800'
		samples:             [
			'0000020a658884ffd4ac816b2500c34bf81befec1b70946c5838e924a157a199ec25d70b8ced35df9aaf8baf60b0b5ec303574cfe64a0b86dff0e82622654c8869d27b58a94bda625aaced58a20779e5238ee8990c3a72844cb8d9d327e1ffb9f42b66b01012a983dced84b6044260c0173b8e72ad917c268a4646ec41adcabf3e5494ddfeeff8b8c868d2a99cbb1ac43e7b0c75f52e8b312d7ee10e99389536c84625fb0765fde739718326f0e003eff628040dec0766ee7ff783588549c2fb6b500e308e017925b16dbb5e92eae76e7836c274704a5a280d127af257feb3fed7ee02b3304fee1eb5e60437988d8d58a060688a7c4f19d3f08d5e926e0f969add67947bb1fc3ba44f38907fdf6c65d017970b590d79015bf5bb455ec98e2b3a27f86a5b410127859d176dd1e6505f0aa5ea18ae8300d5b1b0e8ce3fde811d59987446ea30664d10de895e9fe27e50002f23645cf45f06f01a03771973d10c143755071ae9b2701d2ec048bc9e57258c8ad06b47bf54b6cca4293e3cb62fed87dab4f76f0f268222f6b91726bd581787b147fa7e05319cd7f63035d6302a2b2d865787c0c83d5dd45f5624408487ef793c39fe43d27600fd051b7f37f715af7f99e234b8eabaefc168bba7f512eb803a8c57c10041ee27fca4496d54764f045c0263a00e197dcccc0bd73bdde6765e77ab8493adc0ef7b91ee0961dce93d16f66c6cf0c453f8ab1d1d8cdd922573',
			'00000065419a23ff8e2416fd1699973637df2d5f447b237e2355a11e2edb50a346194c1ae3ae9e7eba3a94bb2da8fdbb13c33de50041cebe163eea62be0344e7febe9821851d27f95b10e33e7a64d57c2deca73c5bebff4e231156e14af2259482ec2c83aac5e0c7c0',
			'0000004c419a43ff8e7afe4a6258b2a9a2a322669c7f933ce77c4af5d26cbf2b0cc98672e2b5beeb48933a583dbabc9911f99e9038fd44e17165fbb28cb591ac8908cb4b9d2caef4bcb7fc550827c797',
			'00000006419a63ff0c58',
		]!
		regions:             [
			[8, 3, 2, 3]!,
			[6, 4, 5, 1]!,
			[0, 0, 0, 0]!,
		]!
		signalled_transform: [
			0,
			0,
			0,
		]!
		inferred_transform:  [
			3,
			2,
			0,
		]!
		chroma_coded:        [
			4,
			2,
			0,
		]!
		skip:                [
			4,
			4,
			8,
		]!
		filter_first:        [
			472,
			45,
			46,
		]!
		filter_last:         [
			601,
			75,
			60,
		]!
		digest:              '84a4f2405210e33261f97dd3fb8b7f6f0d6ac05950ac23440ceb12a80e847daa'
	},
	CabacSubFixture{
		name:                'squares_64x64'
		width:               64
		height:              64
		qp:                  24
		offset:              0
		config:              '0164000affe100166764000aacb421342000000300200000030141e244d401000568ee0b2c8bfdf8f800'
		samples:             [
			'00000569658884ffca849d79058743e8733a2b82027166ff917c421743b71b3c7f9df3515aed41fd3f8da1c1a37d9028b31f4d21439b74419c5ee2620bf5d82ddf20a1984ed7a8c87b960e4a5ee14cb3d30052b99e0d4293c9a4a876d2e072b6bb300e76d984b065e493e44f9077f2aac9c58622fb3f3fd27157c98f817935659189b30b7771462682783b7167f85d31bfcff35cee8a63f61e248a6933a1acb546cb658b2f664778080b62cc027900c54f13fad09fa2fdbde499daa2e59ae4ba0b3b2be906b39fa3c2ac12f3ccb224f61871939f0b270c7398c5564214f79d2902df0f4aad98ed3ee379e8c2455dfe21c4f2a11d3039f81f6e6cbf3191958eecf5bab7d85ab8fb29efe293ac9ba032f41e33a36e73466d3df58c344ffaf0b26f419ffc75b7f767f2bb929d8015d55c83ed69f8d860da4550155323aea54a317728979875a01ac0360f345cdd2dc7875d9ce722fa186464ba6336d13290076187626458a55e4f8a19a3ea300f0afaf987a961196d984725558f59551eaa821fe4a2a35def82a794fd8e9a60762eb127077138da5750376486c709b639c9ac182a22306367c7983833c723a1430b76e302e2f52a1750a598165daba94a04742e0f728b335d59ace162e29de1df5bca814048b5117976f627c97c732ba9e8399237e569130e202aa42a3b054dc395d6e0bcfa816baec19ebca2e1d504a7aaa781c37e6560498567d437af64ca332bf1b7f97938072d53e82dfec169fb3b1c4c2261562865c4d7dbda006357e58b5b05fe45a5b5caabffb52f976828151163f5527cc53da90bf5492cd3bde6971025c75898825a56909732e5819627f5b68f82183d4e42fa3d8a31b0aebe4c437b7fd00c2fc6647dbff2c9636ebc88b2a9351b29a73252f13f651c4a9746c7071e1d43e350de1cf25c48c74dc4eb1cd8358787ab6594f0617f72f6951d77791499223c30486825caa7e2ecf5b542d116e44d820409c6fc115a96a52829dc5382dc1187dace4300001caa4189c38daca539d542f1d0654f09ffe844cc074fcce47bd3b6969f7daf6ac7428ec809167f68b3f13a3e28e8dc37b8fb91027ca0ee3506b56b993f156b7685da0ae5641ba8cbf84800bc07b6012302c38b4040e0bd74cc8d8565fb6e945fb878e286ee1f6e2087c7f5fcf37ab6d18660cb33fbc829a36b15dcaf39a5ad2e388be8bfd62ba73882523f86dfa1410bbc425367f328564df76ad982d4fc2ee6435c7952ef9afcb315b4ca683f9b13aedf0151a4b2ae6bc20f026818545f227f6dd7559e38ba52b27a5fc5a8672ff14bed76be96d08ac21c9668d541d01b19e9f5538f21e432a0ca7df8afacdbe1696761085946b94ad081b9cb2337ac7907b5d183141a45822caec311909cff8f3302ec818f5786ad65f37a156a081c17ac652b019ebbe3c917748348e97ec2c4f41089995b849f0dd225b6122aa4ddb2e92762a1f1dc1e1d4be0e55b9d5795d901c5022795f5840cb733c25dc9d53193d8366aac782216e66055306f35e0cc0fec6d00ee46962adb7275d1453588d49276e6dc25371057b5752a003fb2886f1d7e8c28714fd5be7f8d529cbba8ddce97d6cb3fe5f0f040ddb8412e9b6a1ddf93622cd07b8493c019192b8833bc86c596c2f88acea97618eeacaeee86ee89e4dfea4d63a3082e7d271eef046df0d070dcb1f57375bb50d31ddc52e36a8034dd59d20ad12f5b7b2579c1f0934fb1458da9567bb5fd2e3055fda8fd86a9b890f3e473c976000020846ab9c8e4b2d83f0c07ba973be4cb16e5196de70d4c37aa3466da0b7778c622521fb59979e2faba95a28d3095de13fb7b7579ffeb7660db13f1ecf343801fa682324be93275694a07dfbd5286c249019067953c8b814fab6be3fd532d5f0aa3bbd698f5b2b61371c43e73ce5ba905aa1850537cd3677ce714be738db66ef56d7eab81f0b4eb',
			'0000007c419a23ff73eb6feed6a055aebe49d695b7166b7f28311943feb06752dac9ab39fc0a54d20ebffab242daabd21b7da3e06e7dc169617ec1571a91fc5e8058dd6099f2d57af1bd632e5af9e435dd4837d022ade58137c8cf67604f32d3fcfa7f4229e835107e007a2362f2158cc3e2defdc3fca3c24507e6d9f36cca6e',
			'00000068419a43ff73eb6feedf406312655a457e6610ca534c1b1b7475f0d9c6e8c6b6f1ada5805f091df0f25cbdc18bcbea2ce0d9837efb65d16760fb14ffffe7236481312f1cc6318bb10760139760779aeab61b04d7edc5d0f228b5f6dff6cbefdf13f90933402f2f02df',
			'00000007419a63ff00cf80',
		]!
		regions:             [
			[32, 0, 0, 0]!,
			[32, 0, 0, 0]!,
			[0, 0, 0, 0]!,
		]!
		signalled_transform: [
			3,
			3,
			0,
		]!
		inferred_transform:  [
			0,
			0,
			0,
		]!
		chroma_coded:        [
			3,
			2,
			0,
		]!
		skip:                [
			8,
			8,
			16,
		]!
		filter_first:        [
			343,
			25,
			37,
		]!
		filter_last:         [
			497,
			31,
			47,
		]!
		digest:              '53755de2da73cca256bc2de15504eccc0da4ccfb835a7ddb8057279bf640f05f'
	},
	CabacSubFixture{
		name:                'edge_y4'
		width:               16
		height:              16
		qp:                  22
		offset:              6
		config:              '0164000affe100156764000aacb4f42000000300200000030141e244d401000668ee04cb22c0fdf8f800'
		samples:             [
			'0000004b658884cc6f5285d2c117d92fb3e49cd799a3ee9876d7a8a57366b241043bb60a606ab3ceceb065f3a03dff3a95b6384c3cd837051cc693b600e16d8d84f6d7285934edb74f2b1bf4d4c5ff',
			'0000000d419a2398dfb769a89ba1e1a538',
			'',
			'',
		]!
		regions:             [
			[0, 4, 0, 0]!,
			[0, 0, 0, 0]!,
			[0, 0, 0, 0]!,
		]!
		signalled_transform: [
			0,
			0,
			0,
		]!
		inferred_transform:  [
			0,
			0,
			0,
		]!
		chroma_coded:        [
			0,
			0,
			0,
		]!
		skip:                [
			0,
			0,
			0,
		]!
		filter_first:        [
			36,
			0,
			0,
		]!
		filter_last:         [
			36,
			0,
			0,
		]!
		digest:              'd8151e739cb64c4f9c39846bb8a7965ba02da2aa71db89ea24573954246b9ca6'
	},
	CabacSubFixture{
		name:                'edge_x4'
		width:               16
		height:              16
		qp:                  22
		offset:              6
		config:              '0164000affe100156764000aacb4f42000000300200000030141e244d401000668ee04cb22c0fdf8f800'
		samples:             [
			'0000004b658884cc6f5285d2c117d92fb3e49cd799a3ee9876d7a8a57366b241043bb60a606ab3ceceb065f3a03dff3a95b6384c3cd837051cc693b600e16d8d84f6d7285934edb74f2b1bf4d4c5ff',
			'0000000d419a2398dfa5ae3fe4bdffc420',
			'',
			'',
		]!
		regions:             [
			[0, 1, 3, 0]!,
			[0, 0, 0, 0]!,
			[0, 0, 0, 0]!,
		]!
		signalled_transform: [
			0,
			0,
			0,
		]!
		inferred_transform:  [
			0,
			0,
			0,
		]!
		chroma_coded:        [
			0,
			0,
			0,
		]!
		skip:                [
			0,
			0,
			0,
		]!
		filter_first:        [
			10,
			0,
			0,
		]!
		filter_last:         [
			10,
			0,
			0,
		]!
		digest:              '22da5b48161258cfa34b49317ce3153b1b2765397734310d7a1641b52d77d164'
	},
]!

fn test_cabac_native_subpartitions_and_filtered_references() ! {
	dir := os.getenv('NICO_AVC_CABAC_SUBPARTITIONS_TESTDATA')
	for fixture in cabac_sub_fixtures {
		track := Track{
			id:        1
			codec:     .avc
			timescale: 1200000
			config:    hex.decode(fixture.config)!
		}
		mut samples := []Sample{cap: 4}
		for i, raw in fixture.samples {
			if raw != '' {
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
		luma_size := fixture.width * fixture.height
		size := luma_size * 3 / 2
		mut pixels := []u8{cap: samples.len * size}
		for i, sample in samples {
			if i != 0 {
				fixture.verify_p(decoder, sample, i)!
			}
			if i == 1 {
				mut short := sample.data[..sample.data.len - 1].clone()
				binary.big_endian_put_u32(mut short, u32(short.len - 4))
				if _ := decoder.decode(Sample{ ...sample, data: short }) {
					assert false, 'accepted a truncated P_8x8 picture'
				}
			}
			frame := decoder.decode(sample)!
			assert frame.width == fixture.width && frame.height == fixture.height
			assert frame.pts == sample.pts && frame.timescale == sample.timescale
			pixels << frame.y
			pixels << frame.cb
			pixels << frame.cr
		}
		assert pixels.len == samples.len * size
		assert pixels[..size] != pixels[size..2 * size]
		if samples.len == 4 {
			assert pixels[size..2 * size] != pixels[2 * size..3 * size]
			assert pixels[2 * size..3 * size] == pixels[3 * size..]
		}
		assert sha256.sum(pixels).hex() == fixture.digest
		if dir != '' {
			assert pixels == os.read_bytes(os.join_path(dir, fixture.name + '.yuv'))!
			control := os.read_bytes(os.join_path(dir, fixture.name + '_unfiltered_p.yuv'))!
			assert control.len == pixels.len && control[..size] == pixels[..size]
			first := cabac_sub_changed_planes(pixels[size..2 * size], control[size..2 * size],
				luma_size)
			last := cabac_sub_changed_planes(pixels[pixels.len - size..], control[control.len - size..],
				luma_size)
			for plane in 0 .. 3 {
				assert first[plane] == fixture.filter_first[plane]
					&& last[plane] == fixture.filter_last[plane]
			}
		}
	}
}

fn cabac_sub_changed_planes(actual []u8, control []u8, luma int) [3]int {
	mut result := [3]int{}
	for i, pixel in actual {
		if pixel != control[i] {
			plane := if i < luma {
				0
			} else if i < luma * 5 / 4 {
				1
			} else {
				2
			}
			result[plane]++
		}
	}
	return result
}

fn (f CabacSubFixture) verify_p(decoder AvcDecoder, sample Sample, frame int) ! {
	width := decoder.sps.mb_width
	height := decoder.sps.mb_height
	count := width * height
	nal := avc_sample_nal(sample, decoder.length_size)!
	mut header := avc_cabac_vcl_reader(nal)!
	p_slice := avc_p_header(mut header, decoder.sps, decoder.pps, u32(frame))!
	qp := p_slice.qp
	filter := p_slice.deblock
	assert qp == f.qp && filter == AvcDeblock{true, f.offset, f.offset}
	assert decoder.pps.transform8x8
	mut entropy := avc_cabac_start(header, avc_cabac_single_slice_budget(nal.len, count)!)!
	mut models := avc_cabac_p_models(qp)
	mut deltas := avc_motion_grid(width, height)
	mut motion := avc_motion_grid(width, height)
	mut states := []AvcCabacPState{len: count}
	mut previous_delta := 0
	mut skip := 0
	mut signalled := 0
	mut inferred := 0
	mut chroma := 0
	mut regions := [4]int{}
	for pos in 0 .. count {
		left := if pos % width > 0 { states[pos - 1] } else { AvcCabacPState{} }
		above := if pos >= width { states[pos - width] } else { AvcCabacPState{} }
		mb := avc_cabac_p_macroblock(mut entropy, mut models, decoder.pps.transform8x8,
			AvcCabacPNeighbors{left, above}, previous_delta, pos, mut deltas, 1)!
		skip += int(mb.skipped)
		chroma += int(mb.chroma_pattern != 0)
		if mb.mb_type == 3 && mb.pattern != 0 {
			signalled += int(mb.part_count == 4)
			inferred += int(mb.part_count > 4)
		}
		for piece in mb.parts[..mb.part_count] {
			part := piece.geometry
			if mb.mb_type == 3 && part.x % 8 == 0 && part.y % 8 == 0 {
				shape := 2 * int(part.width == 4) + int(part.height == 4)
				regions[shape]++
			}
			if count == 1 {
				prediction := motion.predict(part, mb.skipped, 0)
				mv := AvcMotion{prediction.x + piece.mvd.x, prediction.y + piece.mvd.y}
				expected := if f.name == 'edge_y4' && part.y == 0 {
					AvcMotion{0, 8}
				} else if f.name == 'edge_x4' && part.x == 0 {
					AvcMotion{8, 0}
				} else {
					AvcMotion{}
				}
				assert mv == expected
				motion.store(part, mv)
			}
		}
		previous_delta = mb.qp_delta
		states[pos] = mb.state()
		entropy.end_macroblock(pos + 1 == count)!
	}
	for shape in 0 .. 4 {
		assert regions[shape] == f.regions[frame - 1][shape]
	}
	assert signalled == f.signalled_transform[frame - 1]
	assert inferred == f.inferred_transform[frame - 1]
	assert chroma == f.chroma_coded[frame - 1] && skip == f.skip[frame - 1]

	if count == 1 {
		assert states[0].luma_flags == 0
		picture := AvcDeblockPicture{
			luma_counts:  []u8{len: 16}
			motion_cells: motion.cells
		}
		for y in 0 .. 4 {
			for x in 0 .. 4 {
				cell := y * 4 + x
				if x != 0 {
					assert picture.strength(0, 0, cell - 1, cell) == int(f.name == 'edge_x4'
						&& x == 1)
				}
				if y != 0 {
					assert picture.strength(0, 0, cell - 4, cell) == int(f.name == 'edge_y4'
						&& y == 1)
				}
			}
		}
	}
}

fn test_cabac_p8x8_motion_with_unavailable_future_c() ! {
	// Independent ITU arithmetic vector: 8x8, 8x4, 4x4, 4x8 in region order.
	raw := hex.decode('d2a78625e0d45974da236d8064c81b4b60')!
	mut entropy := avc_cabac_start(Bits{ data: raw }, 256)!
	mut models := avc_cabac_p_models(24)
	mut deltas := avc_motion_grid(1, 1)
	mut motion := avc_motion_grid(1, 1)
	mb := avc_cabac_p_macroblock(mut entropy, mut models, true, AvcCabacPNeighbors{},
		0, 0, mut deltas, 1)!
	assert mb.mb_type == 3 && mb.part_count == 9 && mb.pattern == 0
	expected := [AvcMotion{-3, 33}, AvcMotion{-1, 31}, AvcMotion{6, 29},
		AvcMotion{-4, 36}, AvcMotion{-2, 32}, AvcMotion{0, 36},
		AvcMotion{5, 45}, AvcMotion{10, 31}, AvcMotion{-2, 25}]!
	for i, part in mb.parts[..mb.part_count] {
		if i == 6 {
			assert part.geometry == AvcPartition{4, 12, 4, 4}
			assert !motion.at(2, 2).ready && motion.at(0, 2).ready // C is future, D is available.
		}
		prediction := motion.predict(part.geometry, false, 0)
		mv := AvcMotion{prediction.x + part.mvd.x, prediction.y + part.mvd.y}
		assert mv == expected[i]
		motion.store(part.geometry, mv)
	}
	entropy.end_macroblock(true)!
}

fn test_cabac_p8x8_sixteen_4x4_partitions_fill_macroblock() ! {
	// Four P_L0_4x4 regions, sixteen zero MVDs, and a zero coded block pattern.
	mut entropy := avc_cabac_start(Bits{ data: hex.decode('dbd488002d62')! }, 90)!
	mut models := avc_cabac_p_models(24)
	mut deltas := avc_motion_grid(1, 1)
	mb := avc_cabac_p_macroblock(mut entropy, mut models, true, AvcCabacPNeighbors{},
		0, 0, mut deltas, 1)!
	assert mb.mb_type == 3 && mb.part_count == 16
	assert deltas.cells.all(it.ready && it.vector == AvcMotion{})
	for i, piece in mb.parts {
		x, y := avc_block_position(i, 4)
		assert piece.geometry == AvcPartition{x * 4, y * 4, 4, 4}
		assert piece.mvd == AvcMotion{}
	}
	entropy.end_macroblock(true)!
	assert entropy.bits.pos == 47
}

fn test_cabac_p8x8_rejects_truncated_type_and_8x8_residual() ! {
	for i, raw in ['dbd481', 'c4d38420'] {
		mut entropy := avc_cabac_start(Bits{ data: hex.decode(raw)! }, 60)!
		mut models := avc_cabac_p_models(24)
		mut deltas := avc_motion_grid(1, 1)
		message := if _ := avc_cabac_p_macroblock(mut entropy, mut models, true, AvcCabacPNeighbors{},
			0, 0, mut deltas, 1)
		{
			return error('accepted a truncated P_8x8 picture')
		} else {
			err.msg()
		}
		if i == 0 {
			assert message == 'truncated or invalid codec bit field'
			assert entropy.bits.pos == 23 && deltas.cells.all(!it.ready)
		} else {
			assert message == 'truncated or invalid codec bit field'
			assert entropy.bits.pos == 32 && deltas.cells.all(it.ready)
		}
	}
}
