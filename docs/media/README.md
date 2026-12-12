# HLS と fMP4 の解析

`modules/media` はバイト列を受け取り、HLS のプレイリストと fMP4 の初期化・フラグメントを解析します。圧縮サンプルと DTS・PTS・継続時間を返します。ファイルやネットワークへのアクセスは呼び出し側が担当します。

Windows x64 のアプリ再生は `modules/playback.Factory` と `Session` を通して Media Foundation を使用します。従来の独自 AVC／AAC 復号、対応表と専用フィクスチャは [移行前のリビジョン](https://github.com/sh4869221b/niconico-desktop-v/tree/7ec2c3b2f3c50b006c04a70b255dfaa258319b9e) に記録があります。 [現在の再生経路](windows-media-foundation.md)

```sh
python3 -B tools/toolchain/development.py v -- -cc gcc test modules/media
```
