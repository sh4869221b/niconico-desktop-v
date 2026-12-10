# 分離fMP4 HLSの読み込みと末尾AAC提示時間

## 公開ゲスト経路

この検証のアプリでは、通常画面の検索と詳細が公式スナップショット検索を使う。公開画面では再生ボタンが無効で、`play_selection` は配信サービスを呼ぶ前に戻る。既存の公開検索スモークが使う公式企画の動画について、同じ `Client.snapshot_video` を匿名で一度呼んだところ、HTTP応答前に `transport` で終了した。配信のコンテナ、画質、H.264/AACプロファイルは未確認。公式ブラウザのゲスト再生案内は、このネイティブクライアントの配信取得契約を提示していない。 [公式企画](https://chokaigi.jp/2025/plan/odottemita/) · [ドワンゴのゲスト視聴案内](https://dwango.co.jp/news/6952315457164751125/) · [既存の接続状況](../guest-playback-readiness.md)

## 実エンコーダーで生成した合成HLS

チェックイン済みのstock x264 veryfast素材をFFmpeg 7.1.5で分離fMP4 HLSに多重化した。映像は854×480・30 fps・High Level 3.1の `avc1.64001f`、音声は48 kHz・2chのAAC-LC `mp4a.40.2`。映像は2断片、音声は3断片。32件の映像パケットは、多重化の前後でFFprobeのSHA-256が一致した。対応する試験では従来の明示480p・x264末尾互換を使う。

| 合成出力 | 既存ポリシー | AAC末尾オプション |
|---|---|---|
| 既定のFFmpeg HLS | MP4初期化の `edts` で拒否 | 同じ拒否 |
| 編集リストなし、末尾が16サンプル、PNS無効 | 最終音声断片で拒否 | 32映像・52音声AU、52,240ステレオPCMフレーム |
| 編集リストなし、音声入力を1024サンプルにパディング、PNS無効 | 32映像・52音声AU、53,248ステレオPCMフレーム | 変更不要 |

既定HLSの編集リストには空編集と、映像クロックで1024ティックから始める編集が含まれる。無視するとA/Vの開始位置や音声のプライミングを正しく比較できなくなるため、今回は受理しない。編集リストを出力しない対照はFFmpegの設定で生成し、生成後のメディアは変更しない。

候補の `SplitVodStreamOptions.allow_short_final_aac` は線形再生専用。メディアの時間尺度がサンプルレートと等しい最終音声断片の最後の1 AUに限り、1〜1023サンプルの提示時間を許す。AACは通常どおりAU全体を検証・復号し、PCM出力を宣言された先頭区間に切る。途中の短いAU、別の時間尺度、シーク、既存の呼び出しでは従来の全AU条件を使う。

独立比較では、映像の全画素、DTS/PTS、表示順、音声DTS/PTSが一致した。FFprobeは最終AACパケットの復号長を1024と報告するため、最終 `trun` の提示時間16を別途確認し、FFmpeg参照PCMを52,240フレームで切って比較した。PNSを無効にした対照は最大1 LSB差。AACの既定設定でも映像・時刻・PCM長は一致したが、PCMの最大差は110 LSBで、1 LSBを超えた成分は1,443件。診断で既定素材の15 AUにPNSを観測した。PNSによるノイズ波形の一致は今回の検証範囲外。

## 再現

```sh
work=$(mktemp -d)
python3 -B tools/toolchain/development.py v -- -prod -cc gcc \
  -o "$work/probe" tests/standard_vod/probe
python3 -B tests/standard_vod/native_aac_tail.py "$work/probe"
python3 -B tests/standard_vod/verify.py --stream "$work/probe"
python3 -B tests/standard_vod/verify_formats.py "$work/probe"
python3 -B tests/standard_vod/verify_seek.py "$work/probe"
```
