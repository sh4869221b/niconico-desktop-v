# fMP4 サンプルの寿命と V のデフォルト GC

基点は `43aab8e2d4f792409a866f109a3d7831e788f780` です。古い V の GC 設定では、フラグメントの一部分を指すスライスを `Sample.data` に保持したあと、元のフラグメントが GC で回収されるケースがありました。サンプルの入力範囲を検証してから個別にコピーし、返すサンプルがペイロードを所有するようにしました。

## 原因の切り分け

V 0.5.1 の配列スライスは、元の割り当ての途中を指す `data` と整数の `offset` を保持します。オフセットは GC のルートにはなりません。Boehm GC は設定を無効にしていてもスタックからの内部ポインターを認識しますが、ヒープ内の配列要素に残った任意の内部ポインターだけでは元の割り当てを保持できません。[V 0.5.1 array.slice](https://github.com/vlang/v/blob/0c3183c55b39534f9bb0d2f796bb575d39c9d229/vlib/builtin/array.v#L609) · [Boehm の内部ポインターの説明](https://github.com/vlang/v/blob/0c3183c55b39534f9bb0d2f796bb575d39c9d229/thirdparty/libgc/include/gc/gc.h#L872)

Codex Cloud の Debian 13 Linux x86-64、GCC `14.2.0`（Debian `14.2.0-19`）で `-prod -cc gcc`、デフォルト GC を使用しました。各バイナリで `GC_get_version()` は `0x80300`（Boehm GC 8.3.0）でした。

| V | コミット | デフォルトの `GC_get_all_interior_pointers()` | 単独のスライス再現 |
| --- | --- | ---: | ---: |
| 0.5.1 Linux リリース | `0c3183c55b39534f9bb0d2f796bb575d39c9d229` | 0 | 100回中100回失敗 |
| 0.5.2 Linux リリース | `7647ce1c6fad63b5578bc07883139906de74b2f8` | 1 | 100回中100回成功 |
| 0.5.2 開発版 | `26dcf9e474007a845354d4c428431639796864dd` | 1 | 100回中100回成功 |

0.5.1 の同じ単独バイナリで、スライスを `--copy` で個別にコピーした対照と、`GC_ALL_INTERIOR_POINTERS=1` を指定した診断はいずれも100回中100回成功しました。単独試験はメディアや復号器を使いません。アプリでは `Track.config` と参照フレームの各面は既に独立した配列です。今回再現した永続スライスはデマルチプレクサーの出力でした。

## アプリ側の修正と検証

`demux_fragment` は検証中に整数の開始位置・終了位置とサンプルメタデータを保持します。全ランで `mdat` の境界、タイミング、範囲の重複を検証したあと、元の入力から各ペイロードを複製します。拒否される重複ランのペイロードはコピーせず、受理するペイロードの複製総量は入力フラグメント長以下（最大32 MiB）です。GC 設定の変更はありません。

| V 0.5.1 の既定 GC で実行 | 修正前 | 修正後 |
| --- | ---: | ---: |
| 基点の通常 AVC Inter 最適化試験 | 100回中100回成功 | 100回中100回成功 |
| 歴史コミット `78ecd403aab845ce7d13fbb66070160e71841444` の通常 AVC Inter 最適化試験 | 50回中4回失敗 | 100回中100回成功 |
| 歴史コミット `78c8c9ace5a270487be4bb47efd1b5f76c5025b5` の通常 AVC Inter 最適化試験 | 50回中50回成功 | — |
| 基点の合成フラグメントを使った新しい GC 回帰試験 | 50回中50回失敗 | 100回中100回成功 |

歴史コミット `78ecd40` の4回の失敗は、`extra data after AVC RBSP` を期待するテストで `unsupported AVC picture NAL type` を返すものでした。歴史コミットの修正後計測ではデマルチプレクサーの変更だけを別の作業コピーに適用しました。新しい回帰試験は64個の合成フラグメントを読み、返されたサンプルだけを保持して明示的に GC を実行し、全ペイロードを照合します。修正後は V 0.5.2 の通常 AVC Inter と新しい回帰試験も各100回中100回成功しました。

`-d media_reference` のメディア試験は V 0.5.1 で7ファイルすべて成功しました。V 0.5.2 は6ファイル成功し、`avc_intra_test.v` は GCC の `request for member 'ret_arr' in something not a structure or union` でコンパイルに失敗しました。修正前の基点でも同じ C 生成エラーを確認しました。

後続の検証では固定長配列のテスト記述を調整し、両バージョンで全7ファイルが成功しました。[固定長配列の修正とサンプルコピーのメモリ計測](validation-0.5.2.md)

## 再現コマンド

単独の再現は、ファイルを1つ保存すれば実行できます。終了コード `1` はバイトの不一致、`2` は GC が無効な場合です。

```sh
env -u GC_ALL_INTERIOR_POINTERS v -prod -cc gcc -o /tmp/retained-view tools/gc-repro/retained_view.v
env -u GC_ALL_INTERIOR_POINTERS /tmp/retained-view
env -u GC_ALL_INTERIOR_POINTERS /tmp/retained-view --copy
GC_ALL_INTERIOR_POINTERS=1 /tmp/retained-view
```

アプリの検証は、以下を V 0.5.1 または V 0.5.2 で実行します。

```sh
env -u GC_ALL_INTERIOR_POINTERS v -prod -cc gcc test modules/media/media_test.v
env -u GC_ALL_INTERIOR_POINTERS v -prod -cc gcc -d media_reference test modules/media
```

各条件の反復は `-skip-running -o` で一度生成したテストバイナリを、新しいプロセスで個別に起動しました。
