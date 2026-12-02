module app

pub struct Video {
pub:
	id          string
	title       string
	description string
	tags        []string
	posted_at   string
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
			description: '静かな朝をイメージした短い演奏。'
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
	]
}

fn matches(video Video, query string, mode SearchMode) bool {
	if mode == .tag {
		return query != '' && query in video.tags
	}
	return video.title.to_lower().contains(query) || video.description.to_lower().contains(query)
		|| video.tags.any(it.to_lower().contains(query))
}
