# V 0.5.3 の AVC 復号性能

固定対照は `d56b74c4426609e8f61ed85c80de6d6f35159aac`。公式 V 0.5.2 `7647ce1` と V 0.5.3 `c53fad065b549fcb50406f59aeea1b1c320541af`、GCC 14.2.0、FFmpeg 7.1.5 を使用しました。Linux x86-64 の AMD EPYC 9V74 で論理 CPU 0 に復号を固定し、ビルドごとにキャッシュを分離しました。合成入力・デコーダーのソース・境界検査・既定 GC は各比較で同じです。 [コンパイラの固定方法と合成素材の生成](v053-decoder-validation.md)

## 再計測

20画像の1080pに加え、360pの `corpus_testsrc2_default.mp4` 12画像と720pの `medium.mp4` 24画像を使いました。どの系列も既存の最終整列オプションを指定し、720p・1080pは既存の寸法オプションを指定しました。各プロセスでウォームアップ1回と計測3回を実行し、先に実行する版を交換しながら3組を測りました。同じ V 0.5.2 バイナリ同士の組を交互に挟みました。

| 素材 | 系列1回の実時間 ms 0.5.2 → 0.5.3 | フレーム p50 ms | フレーム p95 ms | 同一バイナリの組内実時間差 |
| --- | ---: | ---: | ---: | ---: |
| 360p `testsrc2` 12画像 | 79.87 → 139.82 | 5.33 → 12.16 | 10.38 → 14.51 | −21.8〜+3.8% |
| 720p `testsrc2` 24画像 | 412.81 → 1,147.91 | 16.03 → 44.32 | 24.66 → 60.43 | +3.5〜+8.7% |
| 1080p スクロール 20画像 | 635.05 → 2,382.05 | 30.14 → 112.16 | 39.56 → 162.05 | −3.7〜+3.9% |
| 1080p `testsrc2` 20画像 | 771.22 → 2,131.17 | 42.85 → 99.96 | 48.45 → 126.68 | −22.2〜−3.8% |

値は各組の中央値です。全12組で V 0.5.3 の実時間が増えました。共有環境の cgroup には CPU スロットリングがあり、スレッド CPU 時計で確認しても、素材順に 79.84 → 139.80、412.82 → 1,147.90、630.28 → 2,358.76、770.90 → 2,123.00 ms でした。

## コンパイル方式の対照

V 0.5.3 内で、既定の分割コンパイルと `-nocache` による単一 C 翻訳単位を3組ずつ交互に計測しました。オプションはこの診断のビルドだけに使用しました。

| 素材 | 実時間 ms 既定 → `-nocache` | フレーム p50 ms | フレーム p95 ms |
| --- | ---: | ---: | ---: |
| 360p `testsrc2` | 152.27 → 56.06 | 11.89 → 4.53 | 28.33 → 6.99 |
| 720p `testsrc2` | 1,261.50 → 419.48 | 44.15 → 17.07 | 88.11 → 25.82 |
| 1080p スクロール | 2,333.37 → 693.47 | 112.95 → 33.85 | 159.26 → 49.24 |
| 1080p `testsrc2` | 2,164.48 → 792.40 | 102.14 → 39.36 | 131.41 → 50.68 |

Astra の CPU 2 での独立計測でも、1080pのスレッド CPU 時間はスクロールで 2,331.77 → 667.36 ms、`testsrc2` で 2,158.19 → 841.16 ms でした。

GCC の表示上は両版の最終リンクに `-O3 -flto` が含まれます。V 0.5.3 の既定ビルドがリンクする `media.o` と `builtin.o` に `.gnu.lto_*` セクションはありません。公式ドライバーはキャッシュする個別オブジェクトのフラグから `-flto` を取り除きます。既定ビルドの逆アセンブルでは、画素の動的配列読み取りと固定長テーブル参照で `array__get` と `v_fixed_index` の呼び出しが残ります。単一翻訳単位では、このような呼び出しと構造体コピーをインライン化で省ける箇所を確認しました。生成 C の `avc_cabac_renorm` や動き補償の座標は、0.5.2 の32ビット `int` から0.5.3の `i64` になっています。同じ `i64` の0.5.3同士で大半の差が解消するため、型幅だけの影響は分離していません。 [V 0.5.3 の C ドライバー](https://github.com/vlang/v/blob/c53fad065b549fcb50406f59aeea1b1c320541af/vlib/v/driver/driver.v)

Astra が復号器から独立した別モジュールに、動的配列と固定長配列を1回ずつ読むループを置きました。33,554,432回の反復のスレッド CPU 時間は0.5.2で27.47 ms、0.5.3の既定で145.54 ms、0.5.3の `-nocache` で36.47 msでした。各条件2プロセス×3回のチェックサムはすべて `3935870976`。反復内に配列の割当はありません。この条件でも、0.5.3の既定生成物だけが2種の境界検査関数を毎反復呼びます。公開するコードを使った再実行でもチェックサムが一致し、各条件3回の中央値は順に28.12、123.22、27.95 msでした。

## 1080p の処理区間

合成映像ごとに、区間タイマーを入れた2プロセス×3回の20画像の中央値です。構文は CABAC マクロブロック構文と係数の一部を含み、動き補償は MV 予測・画素補間・B 合成を含みます。再構成はイントラ予測と逆変換を含みます。ヘッダー、算術終端、参照更新など計時区間外の処理もあるため、各列の合計は総時間と一致しません。タイマー計装は総時間測定と分けました。

| 素材・コンパイラ | 構文 ms | 再構成 ms | 動き補償 ms | デブロック ms | クロップ ms | 画像バッファ初期化 ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| スクロール・0.5.2 | 66.9 | 39.7 | 365.0 | 129.9 | 9.2 | 17.0 |
| スクロール・0.5.3 既定 | 104.9 | 89.7 | 1,617.8 | 462.3 | 16.1 | 37.3 |
| スクロール・0.5.3 単一 | 80.8 | 47.0 | 319.4 | 121.6 | 8.6 | 24.2 |
| `testsrc2`・0.5.2 | 226.5 | 114.0 | 350.9 | 161.5 | 10.9 | 17.1 |
| `testsrc2`・0.5.3 既定 | 238.8 | 175.0 | 1,040.5 | 474.5 | 8.0 | 22.7 |
| `testsrc2`・0.5.3 単一 | 193.1 | 91.8 | 314.5 | 135.8 | 8.3 | 23.9 |

既定の分割ビルドの `gprof` サンプルでも、画素補間・B 合成とデブロックが上位です。0.5.3の `Complete collection took` の合計は、ウォームアップを含む80画像でスクロール43.3 → 39.3 ms、`testsrc2` 16.6 → 19.0 ms（既定 → 単一）でした。完全回収のログで得た時間であり、割当関数やすべての GC コストの測定値ではありません。ログに記録された配分量も両ビルドで近く、速度差の最大部分は動き補償とデブロックで観測されました。

V 0.5.3既定のデブロックでは、4画素の境界強度計算ごとに352バイトのメタデータを値渡ししていました。読み取り専用参照に変えるAstraの試案でコピーは消えましたが、スレッド CPU 時間の改善は中央値で4.75%／6.59%、スクロールの一組では逆転しました。この試案の全画素試験は未実施です。検証ブランチの差分は計測コードと記録です。

## 復号結果の照合

同じ合成素材で Linux の最適化メディア試験を両版で実行し、各19ファイルが合格しました。0.5.3 の `-nocache` ではアクセスユニット、ネイティブ360p、HLSの映像・音声比較の3ファイルが合格しました。FFmpeg と受理画素を比較し、1080p の符号化面と表示面、複数スライスの参照連鎖と帯内フィルター、拒否と再試行を確認しました。360p の104画像では、3ビルドすべての DTS・PTS・表示順を FFprobe と照合しました。720p・1080p の時刻はアクセスユニット試験で照合しました。Windowsアプリでの性能は未検証です。

## 再現

[前回の手順](v053-decoder-validation.md) の `v052`、`v053`、`work`、`set_caches` とフィクスチャ環境変数を使います。以下はアプリから独立した Linux 用測定です。

```bash
probe=modules/media/testdata/avc_cabac_1080p
profile=modules/media/testdata/avc_v053_profile
for variant in v052 v053 mono; do
  set_caches "decoder-profile-$variant"
  compiler="$v053"
  options=()
  case "$variant" in
    v052) compiler="$v052" ;;
    mono) options=(-nocache) ;;
  esac
  "$compiler" -path "$PWD/modules|@vlib|@vmodules" -prod -cc gcc -showcc \
    "${options[@]}" -o "$work/$variant-decoder" "$probe/bench.v"
done

mkdir -p "$work/profile-360"
ln -s "$NICO_AVC_ACCESS_UNIT_TESTDATA/corpus_testsrc2_default.mp4" "$work/profile-360/medium.mp4"
for side in v052 mono; do
  python3 -B "$probe/compare.py" "$work/$side-decoder" "$work/v053-decoder" "$work/profile-360" \
    --core 0 --pairs 3 --interleave-control --picture-types --clip medium --dimensions 640 360 --frames 12
  python3 -B "$probe/compare.py" "$work/$side-decoder" "$work/v053-decoder" "$NICO_AVC_CABAC_720P_TESTDATA" \
    --core 0 --pairs 3 --interleave-control --picture-types --clip medium --dimensions 1280 720 --frames 24
  python3 -B "$probe/compare.py" "$work/$side-decoder" "$work/v053-decoder" "$NICO_AVC_CABAC_1080P_TESTDATA" \
    --core 0 --pairs 3 --interleave-control --picture-types
done

mkdir "$work/profile-src"
git archive d56b74c4426609e8f61ed85c80de6d6f35159aac | tar -x -C "$work/profile-src"
python3 -B "$profile/stages.py" "$work/profile-src" "$probe/bench.v" "$work/stage-bench.v"
set_caches decoder-profile-stages
"$v053" -path "$work/profile-src/modules|@vlib|@vmodules" -prod -cc gcc -enable-globals \
  -showcc -o "$work/stage-bench" "$work/stage-bench.v"
taskset -c 0 "$work/stage-bench" "$NICO_AVC_CABAC_1080P_TESTDATA/medium.mp4" final
GC_PRINT_STATS=1 taskset -c 0 "$work/v053-decoder" "$NICO_AVC_CABAC_1080P_TESTDATA/medium.mp4" final

set_caches decoder-profile-bounds
"$v053" -path "$PWD/$profile|@vlib|@vmodules" -prod -cc gcc -showcc \
  -o "$work/bounds" "$profile/bounds.v"
taskset -c 0 "$work/bounds" 11
```

区間計測と読み取りループもコンパイラ・`-nocache` ごとに別のキャッシュを指定します。`-keepc` 自体も0.5.3の単一翻訳単位を選ぶため、既定ビルドの解析には `V3CACHE` の `media_*.c` と `media_*.o` を使用します。`readelf -SW` と `objdump -d` でオブジェクトの LTO セクションと呼び出しを確認できます。`gprof` を再現する場合は別ビルドに `-cflags -pg` を指定します。 [V 0.5.3 の C ドライバー](https://github.com/vlang/v/blob/c53fad065b549fcb50406f59aeea1b1c320541af/vlib/v/driver/driver.v)
