# ローカル分離 fMP4 HLS の検証再生

Linux または Windows x64 で `NiconicoDesktopV --local-split-vod` を起動し、公式 V UI の入力欄に手元のマスター `.m3u8` の絶対パスを入れ、**開く** または Enter を押す。先頭から再生する。別のマスターを指定すると旧ワーカーと音声出力を終了してから切り替える。選んだパスはライブラリーや通常検索の設定に保存されない。

x264 の整列ビットで止まるローカル素材用に、`--local-split-vod --x264-tail-compat` で既存の限定互換を選べる。通常起動の厳格判定を維持する。検証済み素材と残っている制限は [360p AVCのx264末尾互換](v053-avc360-coverage.md) を参照。

`--local-split-vod --flat-b-pair` は、同じ2枚の参照画像の間に POC 順で並ぶ非参照Bを2枚まで許可する実験用オプション。末尾互換も必要な素材では両方を明示する。[試験素材と受理範囲](v053-avc360-flat-b-pair.md)

## 入力条件

- 映像のバリアントと、それが指定する外部ステレオ音声が各 1 系統のマスター。両トラックは終了タグつき VOD プレイリストで、各 1 つの初期化 `.mp4` と `.m4s` 断片を使用する。参照は記載元のプレイリストの場所を基準とし、選択したマスターの親ディレクトリ以下に収める。参照名は ASCII 英数字・ハイフン・アンダースコア・ピリオドの要素を `/` で区切る形式に限定する。
- 既存分離プレイヤーが扱える 640×360 AVC と 48 kHz ステレオ AAC-LC。対応するプロファイルや厳格な CABAC 末尾、DTS/PTS の制約は既存の復号・再生経路と共通。プレイリスト 8 KiB、初期化 64 KiB、断片 256 KiB、各トラック 40 断片、提示画像 12 枚、PCM キュー 230,400 ステレオフレームの上限を維持する。
- URL、親への相対参照、曖昧な区切り・エスケープ、シンボリックリンク、複数リンクを持つファイル、特殊ファイル、親の下のマウント境界、暗号化・保護指定、バイト範囲、未知の HLS タグや使用するタグの未知属性を拒否する。配信、検索結果からの再生、編集リストによるトリム、シークはこの検証モードの対象外。各トラックの初期時刻・終端は既存分離プレイヤーの制約に従う。 [RFC 8216](https://datatracker.ietf.org/doc/html/rfc8216)
- Linux 5.6 以降の `openat2` とプロセス自身の `procfs` を使用する。選択した親ディレクトリを固定し、そこから参照先のパス全体をカーネルで検査する。通常ファイルと確認した inode を固定したまま読み込み用に開く。許可するファイルシステムの種類は ext 系、tmpfs、overlayfs、Btrfs、XFS。実行確認は Cloud Linux の overlayfs で実施した。種類の検査は overlayfs の下層媒体や OS によるディスク同期の中断を保証しない。再生中に素材を編集する運用は対象外。Windows 版の条件は後述する。 [Linux `openat2(2)`](https://man7.org/linux/man-pages/man2/openat2.2.html)

AVC のアクセスユニットでは、既存の単一スライスの直後に限って、規格に合う type 12 NAL の詰め物を受理する。元のスライスをそのまま厳格復号へ渡し、NAL 数とサイズの上限を保つ。

## 再現

[V 0.5.3 の隔離セットアップ](../development.md)を使用する。Linux のビルドは通常の UI/ALSA 開発ヘッダーと、`linux/openat2.h` を含む Linux UAPI ヘッダーが必要。GUI 照合は追加で FFmpeg、ffprobe、Python 3 と NumPy、Xvfb、xdotool、日本語フォントを使用する。

```sh
python3 -B tools/toolchain/development.py v -- -cc gcc test modules/localvod modules/media/local_hls_test.v modules/media/avc_access_unit_test.v
python3 -B tools/toolchain/development.py build --output /tmp/NiconicoDesktopV -- -d stream_trace -d builtin_writeln_should_write_at_once
python3 -B tests/standard_vod/local_gui.py --player /tmp/NiconicoDesktopV \
  --font /path/to/NotoSansCJKjp-Regular.otf --output /tmp/nico-local-gui-check
```

ハーネスは既存の合成 AVC を素材に、25 fps の 4 参照 I/P と 30 fps の I/P/B から、それぞれ新しい音声、マスター、レンディション、断片境界を持つ 2 本を生成する。30 fps には元の VCL を変更せず詰め物 NAL を付ける。マスターの名前、階層、音声レンディション名は固定素材モードと異なる。合成25 fps の 64 画像・122,880 PCM フレーム、合成30 fps の 48 画像・76,800 PCM フレームについて、公式 UI の画像提出を FFmpeg 参照の PTS/RGBA、仮想 ALSA の全PCMを ±1 LSB で照合する。画面が期限を過ぎて見送った PTS も数え、`--require-complete-images` を追加すると見送りを失敗として扱う。HTTP URL、親参照、保護、切断された断片、リンク、FIFO を同じ画面で拒否する。FFmpeg、仮想出力のトレースと素材生成ツールは検証時だけ使用する。

## Windows x64 のローカル読み込み

Windows では例として `C:\Selected media\master.m3u8` のように、実際の大文字・小文字と一致するドライブ文字つき絶対パスを入力する。パス要素は半角英数字、`-`、`_`、`.` と要素内部の半角空白に限定する。UNC、ドライブ相対、デバイス／拡張名前空間、予約名、代替データストリーム、短縮名、曖昧な末尾の空白・ピリオドは受理しない。選択先には直接割り当てられた固定のローカル NTFS ボリュームが必要。SUBST・ネットワーク共有・他のファイルシステムは対象外。 [QueryDosDeviceW](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/nf-fileapi-querydosdevicew)

ドライブ文字から確認したカーネルボリュームを直接開き、開いたハンドルからデバイス種別と NTFS を確認する。各パス要素を直前のディレクトリハンドルから単独で開く。再解析ポイントには入らず、ジャンクション、シンボリックリンク、マウントポイント、オンデマンド属性を拒否する。正規の絶対位置をハンドルから照合し、その文字列を読み取り用に開き直さない。削除共有なしで祖先のハンドルを保持したまま、通常ファイル、単一リンクとサイズを確認した同じハンドルから読む。Windows では使用中の選択先の改名を拒否する。Linux は選択先が改名されても、開いているディレクトリFDから元の内容を読む。どちらも再生中に素材を編集して使う運用は対象外。 [NtCreateFile](https://learn.microsoft.com/en-us/windows/win32/api/winternl/nf-winternl-ntcreatefile) · [GetFinalPathNameByHandleW](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/nf-fileapi-getfinalpathnamebyhandlew)

Windows Server 2022 の CI は、`-d local_vod_ci` を指定したアプリ内の非対話入口から、公式 UI と共通の再生ワーカー、提示キュー、RGBA 変換、PCM コールバック処理を使用する。Linux GUI と同じ2本の合成素材を FFmpeg と照合し、上限、親の改名、UNC 構文、ジャンクション、ハードリンクと HLS の拒否例を確認する。非対話試験では描画デバイスや音声デバイスを開かない。ウィンドウ起動確認はデスクトップが利用できるランナーで、固定した Noto Sans CJK JP の OTF を使う。実時間の表示、操作入力、物理機器の音声出力は別途確認が必要。
