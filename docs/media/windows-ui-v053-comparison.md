# Windows の実時間 GUI における V 0.5.2 と V 0.5.3 の比較

固定したアプリソースは `c5c537e05383c40fbe1c77cba8d8c803a5dbd3b8`。比較は Windows Server 2022 x64 の単一ジョブで行う。V 0.5.2 (`7647ce1`) と公式 V 0.5.3 (`c53fad0`) の Windows ZIP を別ディレクトリに展開し、`VMODULES`、`VCACHE`、`VTMP` を分離する。両版で同じ MinGW GCC、公式 UI の `2f6fd14e67cf3da8cae1dff162493b762ffc8289`、Noto Sans CJK JP、D3D11 と最適化フラグを使用する。 [V 0.5.3 リリース](https://github.com/vlang/v/releases/tag/0.5.3)

各レートの32秒素材は1回だけ生成し、両版に同じファイルを指定する。マニフェストと断片の SHA-256 から作った集約値をログに残し、各レートの測定終了時に照合する。25 fps は 0.5.2→0.5.3、次に逆順で測定する。30 fps は最初から逆順にする。検証専用のソフトウェア時計を両版で使用する。固定元の Windows ランナーでは WASAPI の初期化が失敗しており、今回の比較に実デバイス出力は含まれない。既定の OpenGL 経路で描画に到達しなかった記録も固定元の検証にある。 [固定元の Windows 計測](https://github.com/sh4869221b/niconico-desktop-v/actions/runs/48241284102)

計測器は固定元と同じ `windows_presentation.py` を呼び出す。キャンバス提出、提出期限で見送った画像、デスクトップ上で抜き取り観測した画像数の下限、遅延、再生時計、一時停止と再開を版・試行ごとに記録する。デスクトップで観測できなかった提出済み画像は、未提出と区別する。一方のビルドが失敗した場合も動作する版で計測し、失敗した版のコンパイラ、入力、最初の診断を CI ログに残す。 [計測器の定義](windows-local-presentation.md)

再現手順は `.github/workflows/v-windows-ui-v053.yml` にある。各 `v.exe` は専用ディレクトリから、`-prod -arch amd64 -cc gcc -cflags -fno-lto -d demo_audio -d local_vod_ci -d local_vod_ui_probe -d sokol_d3d11` と同じモジュール探索設定を使って起動する。比較スクリプトは各版の下に置いた `NiconicoDesktopV.exe` を読み込む。FFmpeg は合成素材の生成に使い、アプリの実時間再生は純 V の既存経路を使用する。
