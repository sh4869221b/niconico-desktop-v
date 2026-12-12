# 分離トラックの fMP4 VOD 検証

既存の HLS パーサーは `EXT-X-STREAM-INF` の `AUDIO` と `EXT-X-MEDIA` の音声グループを読み取れる。fMP4 デマルチプレクサーも単一トラックの初期化セグメントと断片を処理できる。一方、既存プレイヤーのループバック入口は `clip.m3u8` と共通の `init.mp4` を取得し、各応答の AVC と AAC をまとめて処理する。最初に必要なのは、2 本のプレイリストを個別に解決して、同じ提示時刻に載せる経路だった。

RFC 8216 §4.3.4.1–2 ではマスターの `AUDIO` が別のメディアプレイリストを参照できる。§4.3.3.2 と §6.3.2 はプレイリスト間のメディアシーケンス番号を同期に使えないとしている。§3.3 の fMP4 ではトラック断片に `tfdt` があり、§6.2.4 は対応する内容に同じ時刻と不連続シーケンスを求める。この試作はソースが共通の時刻原点を持つことを前提に、DTS と PTS を各トラックのタイムスケールで維持する。 [RFC 8216 §3.3](https://datatracker.ietf.org/doc/html/rfc8216#section-3.3) · [§4.3.4.1](https://datatracker.ietf.org/doc/html/rfc8216#section-4.3.4.1) · [§6.2.4](https://datatracker.ietf.org/doc/html/rfc8216#section-6.2.4) · [§6.3.2](https://datatracker.ietf.org/doc/html/rfc8216#section-6.3.2)

## メディア API

1. マスターを `media.parse_split_vod_playlist` で読み、`select_split_vod` にバリアントの添字と音声レンディション名を渡す。呼び出し側がマスターを基準に両 URI を解決する。
2. 各プレイリストを同じパーサーで読み、`split_vod_init_uri` で `ENDLIST` と初期化マップを確認する。各マップをそのプレイリスト基準で解決し、`new_split_vod_rendition` に初期化バイト列と映像・音声の種別を渡す。トラック ID は各初期化セグメントに属する。
3. `next_segment` の順に `demux_next` を呼ぶ。返すサンプルは DTS 順で、映像・音声それぞれの既存デコーダーを断片境界でも保持する。断片の検査に失敗した場合、カーソルと検査済みの時刻は進まない。復号失敗後のデコーダー復旧は呼び出し側の責任になる。
4. EOF で `completed_span` が各トラックの半開提示区間を返し、`split_vod_overlap` がその共通区間を厳密な有理数比較で求める。先行・後続サンプルは元の時刻で残る。共通区間は提示素材の同一性を証明するものではない。

対象は各プレイリストが同じ初期化マップを使うクリアな単一トラック構成で、映像断片は同期サンプルから始まり、並べ替え後の PTS 区間が断片内で閉じて連続する。DTS は断片をまたいで連続し、AAC の PTS は DTS と等しい。時刻の比較に `EXTINF`、断片番号、丸めたミリ秒は使わない。既存の fMP4 パーサー、AVC の厳格モード、参照画像の上限を使う。プローブは 8 KiB のプレイリスト、64 KiB の初期化セグメント、256 KiB の断片、合計 96 枚と 150 AAC AU に制限する。映像の提示順確認には断片ごとの PTS とハッシュを保持する。

不連続、途中のマップ変更、I フレーム専用プレイリスト、編集リストと AAC のプライミング／末尾トリム、暗号化、ライブ、ABR、任意 URL は対象外。GUI への組み込み、シーク、実時間の同時出力、Windows ホストでの実行はこの試作では未検証。

## ローカルでの再現

V 0.5.2、GCC、Python 3、比較用の `ffmpeg` と `ffprobe` が必要。リポジトリ直下で実行する。

```sh
probe_dir=$(mktemp -d)
v -prod -cc gcc -path "$PWD/modules|@vlib|@vmodules" \
  -o "$probe_dir/standard_vod_probe" tests/standard_vod/probe
python3 -B tests/standard_vod/verify.py "$probe_dir/standard_vod_probe"
VJOBS=3 v -cc gcc -d media_reference test modules/app modules/niconico modules/media modules/danmaku
```

`verify.py` は既存の合成素材 `earlier-b/48000` の8枚の閉じた AVC GOP を6回使用し、`fixtures/48000` の先頭75 AAC AUを連続したまま再梱包する。変更するのは fMP4 の箱と時刻情報で、エンコード済み AU はそのまま使う。映像は 640×360/30 fps で0.8秒を2断片、音声は48 kHzステレオで約0.533秒を3断片とし、メディアシーケンスを別々にする。両トラックは ID 1 を使用する。映像と音声の共通 PTS は `[74/30, 122/30)` 秒で、映像の先頭 DTS は `72/30` 秒。V プローブはローカルの通常ファイルからプレイリストをたどり、新規の専用ディレクトリに診断結果を出す。

FFmpeg 7.1.5 と ffprobe を比較用にだけ使用した。初期化セグメントと断片をトラックごとに連結して独立に解析・復号し、全123パケットの DTS・PTS・長さを照合した。ffprobe が省略する最初の AAC パケットの長さは、同じ PTS の復号フレームのサンプル数で確認した。提示順の48枚の YUV420p 全16,588,800バイトがフレームの SHA-256 で一致した。PCM は76,800ステレオフレームの153,600成分中18成分に差があり、最大1 LSBだった。

音声の中央断片の DTS を1 tick 進める入力は拒否した。音声全体を1,024 tick 進めた連続入力は、共通区間の開始が `119424/48000` 秒となり、元のオフセットを維持した。
