# Baseline 最適化試験でのサンプルデータ保持

Linux x86-64、V 0.5.1 (`0c3183c`)、GCC 14.2.0 のデフォルト GC で、`v -prod -cc gcc -d media_reference test modules/media/avc_inter_test.v` が断続的に失敗します。期待値は `extra data after AVC RBSP` で、実測した失敗には `unsupported AVC picture NAL type` がありました。基点 `78ecd403aab845ce7d13fbb66070160e71841444` と `78c8c9ace5a270487be4bb47efd1b5f76c5025b5` の両方で再現しました。この問題は未解決です。

復号を外した試験では、ファイルを読み、`demux_fragment` が返した `[]Sample` だけを保持して GC を実行すると、保存済み NAL のヘッダーが変化しました。デフォルト GC で50回中50回再現し、一時的に `Sample.data` のスライスを複製した対照では50回とも元の値を保持しました。

次のスタンドアロン試験は、要素に保存したスライスが元のローカル配列より長く使われる状況を、メディア入力なしで再現します。`retained_view_test.v` に保存して `v -prod -cc gcc test retained_view_test.v` を実行します。

```v
module main

struct Fragment {
	data []u8
}

fn views() []Fragment {
	parent := []u8{len: 4096, init: 0x41}
	mut fragments := []Fragment{}
	for offset in [700, 1800, 3000] {
		fragments << Fragment{data: parent[offset..offset + 32]}
	}
	return fragments
}

fn test_retained_view() {
	mut all := [][]Fragment{}
	for _ in 0 .. 128 {
		all << views()
	}
	gc_collect()
	for fragments in all {
		for fragment in fragments {
			assert fragment.data[4] == 0x41
		}
	}
}
```

デフォルト GC を使う最適化ビルドの反復では100回中100回失敗しました。同じ実行ファイルに `GC_ALL_INTERIOR_POINTERS=1` を与えた診断と、配列を複製する対照はそれぞれ100回成功しました。デフォルト設定で配列内のアドレスを指すスライスの寿命が疑われます。原因と修正は未確定です。

4枚参照の回帰検証では、既存の `avc_cabac_360p_test.v` のクロップ対照でも、最適化時に `expected one complete AVC slice NAL` が出ました。360pの試験ヘルパーが返す `Sample.data` を複製して保持します。試験は既定のGC設定で実行します。
