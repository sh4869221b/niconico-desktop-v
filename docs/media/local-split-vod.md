# ローカル分離 fMP4 HLS の検証再生

Linux で `NiconicoDesktopV --local-split-vod` を起動し、公式 V UI の入力欄に手元のマスター `.m3u8` の絶対パスを入れ、**開く** または Enter を押す。先頭から再生する。別のマスターを指定すると旧ワーカーと音声出力を終了してから切り替える。選んだパスはライブラリーや通常検索の設定に保存されない。

## 入力条件

- 映像のバリアントと、それが指定する外部ステレオ音声が各 1 系統のマスター。両トラックは終了タグつき VOD プレイリストで、各 1 つの初期化 `.mp4` と `.m4s` 断片を使用する。参照は記載元のプレイリストの場所を基準とし、選択したマスターの親ディレクトリ以下に収める。参照名は ASCII 英数字・ハイフン・アンダースコア・ピリオドの要素を `/` で区切る形式に限定する。
- 既存分離プレイヤーが扱える 640×360 AVC と 48 kHz ステレオ AAC-LC。対応するプロファイルや厳格な CABAC 末尾、DTS/PTS の制約は既存の復号・再生経路と共通。プレイリスト 8 KiB、初期化 64 KiB、断片 256 KiB、各トラック 40 断片、提示画像 12 枚、PCM キュー 230,400 ステレオフレームの上限を維持する。
- URL、親への相対参照、曖昧な区切り・エスケープ、シンボリックリンク、複数リンクを持つファイル、特殊ファイル、親の下のマウント境界、暗号化・保護指定、バイト範囲、未知の HLS タグや使用するタグの未知属性を拒否する。配信、検索結果からの再生、編集リストによるトリム、シークはこの検証モードの対象外。各トラックの初期時刻・終端は既存分離プレイヤーの制約に従う。 [RFC 8216](https://datatracker.ietf.org/doc/html/rfc8216)
- Linux 5.6 以降の `openat2` とプロセス自身の `procfs` を使用する。選択した親ディレクトリを固定し、そこから参照先のパス全体をカーネルで検査する。通常ファイルと確認した inode を固定したまま読み込み用に開く。許可するファイルシステムの種類は ext 系、tmpfs、overlayfs、Btrfs、XFS。実行確認は Cloud Linux の overlayfs で実施した。種類の検査は overlayfs の下層媒体や OS によるディスク同期の中断を保証しない。再生中に素材を編集する運用は対象外。Windows とその他の OS ではこの起動オプションを拒否する。 [Linux `openat2(2)`](https://man7.org/linux/man-pages/man2/openat2.2.html)

AVC のアクセスユニットでは、既存の単一スライスの直後に限って、規格に合う type 12 NAL の詰め物を受理する。元のスライスをそのまま厳格復号へ渡し、NAL 数とサイズの上限を保つ。

## 再現

V 0.5.2 (`7647ce1`) と公式 `vlang/ui` の `2f6fd14e67cf3da8cae1dff162493b762ffc8289` を使用する。Linux のビルドは通常の UI/ALSA 開発ヘッダーと、`linux/openat2.h` を含む Linux UAPI ヘッダーが必要。GUI 照合は追加で FFmpeg、ffprobe、Python 3 と NumPy、Xvfb、xdotool、日本語フォントを使用する。

```sh
v -cc gcc test modules/localvod modules/media/local_hls_test.v modules/media/avc_access_unit_test.v
v -prod -cc gcc -cflags '-fno-lto' -d demo_audio -d stream_trace \
  -d builtin_writeln_should_write_at_once -path "$PWD/modules|@vlib|@vmodules" \
  -o /tmp/NiconicoDesktopV cmd/niconico-desktop-v
python3 -B tests/standard_vod/local_gui.py --player /tmp/NiconicoDesktopV \
  --font /path/to/NotoSansCJKjp-Regular.otf --output /tmp/nico-local-gui-check
```

ハーネスは既存の合成 AVC を素材に、25 fps の 4 参照 I/P と 30 fps の I/P/B から、それぞれ新しい音声、マスター、レンディション、断片境界を持つ 2 本を生成する。30 fps には元の VCL を変更せず詰め物 NAL を付ける。マスターの名前、階層、音声レンディション名は固定素材モードと異なる。合成25 fps の 64 画像・122,880 PCM フレーム、合成30 fps の 48 画像・76,800 PCM フレームについて、公式 UI の画像提出を FFmpeg 参照の PTS/RGBA、仮想 ALSA の全PCMを ±1 LSB で照合する。画面が期限を過ぎて見送った PTS も数え、`--require-complete-images` を追加すると見送りを失敗として扱う。HTTP URL、親参照、保護、切断された断片、リンク、FIFO を同じ画面で拒否する。FFmpeg、仮想出力のトレースと素材生成ツールは検証時だけ使用する。
