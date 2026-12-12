module app

import niconico

pub struct Video {
pub:
	id          string
	title       string
	description string
	tags        []string
	posted_at   string
	thumbnail_url string
	publisher_label string
	publisher_videos ?niconico.Resource
	views ?i64
	comments ?i64
}

pub enum SearchMode {
	keyword
	tag
}

fn demo_catalog() []Video {
	return [
		Video{
			id:          'demo-001'
			title:       '夜明けのピアノ'
			description: 'I_PCM 静止画と AAC 無音の合成テスト。\nhttps://www.nicovideo.jp/watch/sm987650005 https://www.nicovideo.jp/mylist/987650001 https://example.invalid/watch/sm987650006'
			tags:        ['音楽', 'ピアノ']
		},
		Video{
			id:          'demo-002'
			title:       '春の街を歩く'
			description: '春の風景を題材にした散歩動画。'
			tags:        ['散歩', '風景']
		},
		Video{
			id:          'demo-003'
			title:       '紙で作る小さな星'
			description: '折り紙で星を作る手順を紹介。'
			tags:        ['工作', '折り紙']
		},
		Video{
			id:          'demo-004'
			title:       '雨の日の音楽室'
			description: '雨音とピアノを組み合わせた短い演奏。'
			tags:        ['音楽', '環境音']
		},
		Video{
			id:          'demo-005'
			title:       '合成 A/V デモ（48 kHz）'
			description: $if demo_earlier_b ? {
				'未来側の参照2枚を使うBを含む360p・30 fpsの8画像と48 kHzステレオを再生します。'
			} $else $if demo_reference_b ? {
				'参照Bとそれを使う後続Bを含む360p・30 fpsの4画像と 48 kHz ステレオを再生します。'
			} $else $if demo_b_preview ? {
				'360p・30 fps、非参照Bフレームを含む4画像と 48 kHz ステレオを再生します。'
			} $else $if demo_fourref ? {
				'360p・30 fps、短期参照4枚の映像と 48 kHz ステレオを約3.2秒再生します。'
			} $else $if demo_multiref ? {
				'短期参照2枚と frame_num の折り返しを含む、約0.6秒の合成素材です。'
			} $else $if demo_native_preview ? {
				'360p・30 fps の動く合成映像と左右で異なる合成音を約2秒再生します。'
			} $else $if demo_360p ? {
				'360p・30 fps の合成映像と左右で異なる合成音を約0.4秒再生します。'
			} $else {
				'動く図形と左右で異なる合成音を約3秒再生します。'
			}
			tags:        ['合成動画', 'HLS']
		},
		Video{
			id:          'demo-006'
			title:       '合成 A/V デモ（44.1 kHz）'
			description: $if demo_earlier_b ? {
				'未来側の参照2枚を使うBを含む360p・30 fpsの8画像と44.1 kHzステレオを再生します。'
			} $else $if demo_reference_b ? {
				'参照Bとそれを使う後続Bを含む360p・30 fpsの4画像と 44.1 kHz ステレオを再生します。'
			} $else $if demo_b_preview ? {
				'360p・30 fps、非参照Bフレームを含む4画像と 44.1 kHz ステレオを再生します。'
			} $else $if demo_fourref ? {
				'360p・30 fps、短期参照4枚の映像と 44.1 kHz ステレオを約3.2秒再生します。'
			} $else $if demo_multiref ? {
				'重み付き予測と短期参照2枚を含む、約0.13秒の合成素材です。'
			} $else $if demo_native_preview ? {
				'360p・30 fps の動く合成映像と 44.1 kHz ステレオの合成音を約2秒再生します。'
			} $else $if demo_360p ? {
				'360p・30 fps の合成映像と 44.1 kHz ステレオの合成音を約0.4秒再生します。'
			} $else {
				'別の配色と 44.1 kHz ステレオの合成音で再生します。'
			}
			tags:        ['合成動画', 'HLS']
		},
	]
}

fn matches(video Video, query string, mode SearchMode) bool {
	if mode == .tag {
		return query != '' && query in video.tags
	}
	return video.title.to_lower().contains(query) || video.description.to_lower().contains(query)
		|| video.tags.any(it.to_lower().contains(query))
}
