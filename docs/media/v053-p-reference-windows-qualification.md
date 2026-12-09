# Windows x64 の 360p CABAC P 参照枠検証

候補は `f43795d1ac5be5f86e5ee396b4f9dd2423404537`、固定対照は `bcee47ca1ea5bdaf90606f3106c4f7581c6ca416`。CI は候補の `cmd`、`modules`、`tools/toolchain` を照合し、固定対照は別の作業ツリーとキャッシュで、同じ公式 V 0.5.3 と UI ピンからビルドする。比較には生成元と SHA-256 を記録した合成 640×360・25 fps・medium・`bframes=0` の16画像を使う。

Windows の固定対照で厳格モードとローカル末尾互換モードの両方を呼び、互換モードの参照枠拒否を確認する。別の小さな逐次プローブが同じ HLS 初期化・断片を固定対照のデコーダーに渡し、第1～3画像の復号と第4画像のエラーを記録する。候補の互換モードは同じ素材で全16画像の PTS・表示順・RGBA と合成 PCM を FFmpeg に照合する。

r3108 では `NICO_AVC_CABAC_P_SLOTS_TESTDATA` に正例の `native.mp4`、表示面と符号化面の YUV、DTS/PTS を指定して `test_avc_au_native_p_uses_four_slots_with_three_stored_pictures` を明示実行する。第4枠だけが指す参照画像が変わると出力画素が変わること、保持枚数3、5枠・無変更4枠・未解決・空きのあるリストの拒否と同じ正常パケットでの復帰を試験する。既存の複数参照試験も実行する。r3223 は別ジョブの同じアプリ入口で比較し、素材の版と判定を別々に記録する。

Windows の通常 D3D11 色採取では初回の色と全白サンプル数を記録する。初回の試行が失敗した場合は診断用の再試行を別に記録し、初回の失敗を CI の結論に残す。短い実画面の確認はソフトウェア時計によるフレーム番号の観測。PCM の照合は非対話試験で行う。

再現は `.github/workflows/v053-avc360-coverage-validation.yml` と `tests/standard_vod/windows_x264_coverage.py` を参照。
