# V 0.5.1 と 0.5.2 のメディア検証

基点は `5aaa79db550be508f8306d0d056e2fb0b840a05b` です。

## 固定長配列のテスト

`avc_predict4` の戻り値 `![16]int` を `!` で取り出すと、V 0.5.2 は `top_only` と `left_only` を C の固定長配列として宣言します。ところが直接の `for pixel in top_only` は `top_only.ret_arr[index]` と生成されます。固定長配列にそのメンバーがないため、GCC は `request for member 'ret_arr' in something not a structure or union` を返します。

テストの2ループを `0 .. array.len` と添字アクセスに置き換えました。生成 C は固定長配列を直接参照し、上辺のみと左辺のみの全16画素ずつを従来と同じ値で検証します。9予測モードの期待値、外部参照と比較する合成サンプル、デフォルト GC は従来どおりです。

## 試験結果

Codex Cloud の Debian 13 Linux x86-64、GCC 14.2.0、FFmpeg 7.1.5 の参照試験で、次の両方が全7メディアテストファイルに成功しました。FFmpeg は参照試験で使用します。

| V | コミット | Linux `-prod -cc gcc -d media_reference` |
| --- | --- | ---: |
| 0.5.1 | `0c3183c55b39534f9bb0d2f796bb575d39c9d229` | 7/7 |
| 0.5.2 | `7647ce1c6fad63b5578bc07883139906de74b2f8` | 7/7 |

V 0.5.2 と MinGW-w64 GCC `14-posix` では、同じ7ファイルを `-prod -os windows -d media_reference -skip-running` でクロスビルドし、PE32+ x86-64 を確認しました。Windows 上での実行は未検証です。

```sh
env -u GC_ALL_INTERIOR_POINTERS v -prod -cc gcc -d media_reference test modules/media

for src in modules/media/*_test.v; do
  name=${src##*/}
  env -u GC_ALL_INTERIOR_POINTERS v -prod -os windows -cc /path/to/x86_64-w64-mingw32-gcc-posix \
    -cflags '-static' -d media_reference -skip-running -o "/tmp/${name%.v}.exe" "$src"
done
```

## サンプルコピーのメモリ比較

読み込みから1回のデマルチプレクスまでを、256サンプルの合成 fMP4 で計測しました。V 0.5.2 のデフォルト GC で、コピー前の `43aab8e` と所有コピー版を別々にビルドしました。コピー前の計測では元のフラグメントを参照し続けます。コピー版では元データを保持する場合と、デマルチプレクス後に参照を手放す場合を比較しました。

各条件を新しいプロセスで6回ずつ実行し、条件順を交互に反転しました。GC ブロック使用量は明示的な GC 後の `GC_get_memory_use()`、ピーク RSS は Linux の `VmHWM` です。測定にはメタデータとアロケーターの丸めが含まれます。入力フラグメントは最大32 MiB で、受理した全サンプルのコピー対象バイトの合計はその入力の長さ以下です。この上限にはプロセス RSS やアロケーターの余剰分は含まれません。

| 有効なペイロードとパディング | 条件 | 入力とサンプル保持時の GC 使用量 | 呼び出し元に戻った後の GC 使用量 | ピーク RSS | デマルチプレクス |
| --- | --- | ---: | ---: | ---: | ---: |
| 1 MiB | ビュー、入力を保持 | 1.066 MiB | 1.051 MiB | 2.459 MiB | 0.060 ms |
| 1 MiB | コピー、入力を保持 | 3.051 MiB | 3.047 MiB | 4.477 MiB | 0.929 ms |
| 1 MiB | コピー、入力を解放 | 3.051 MiB | 2.043 MiB | 4.223 MiB | 1.030 ms |
| 8 MiB | ビュー、入力を保持 | 8.066 MiB | 8.051 MiB | 9.484 MiB | 0.070 ms |
| 8 MiB | コピー、入力を保持 | 17.051 MiB | 17.047 MiB | 18.547 MiB | 5.573 ms |
| 8 MiB | コピー、入力を解放 | 17.051 MiB | 9.043 MiB | 18.545 MiB | 5.609 ms |
| 1 MiB + 4 MiB | ビュー、入力を保持 | 5.066 MiB | 5.051 MiB | 6.471 MiB | 0.065 ms |
| 1 MiB + 4 MiB | コピー、入力を保持 | 7.051 MiB | 7.047 MiB | 8.533 MiB | 1.013 ms |
| 1 MiB + 4 MiB | コピー、入力を解放 | 7.051 MiB | 2.043 MiB | 8.531 MiB | 1.044 ms |

表は各測定の中央値です。8 MiB のケースではサンプルの所有コピーによりピーク RSS は約9.06 MiB 増えました。コピー後に不要となった元フラグメントの参照を外すと、呼び出し後の GC 使用量は17.047 MiBから9.043 MiB、パディングありでは7.047 MiBから2.043 MiBに下がりました。入力を保持する呼び出し側がある場合、後続処理で不要になったフラグメントへの参照を早く解放するのが測定で効果の出た次の候補です。コピー時のピークへの効果は確認できていません。統合アプリの保持量は今回の計測範囲外です。

再現時は Python 3.12 以降と、履歴に `43aab8e` を含むクローンを使用します。

```sh
python3 tools/media-copy-profile/compare.py --v /path/to/v-0.5.2/v --trials 6
```
