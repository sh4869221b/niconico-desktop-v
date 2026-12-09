#!/usr/bin/env bash
# Build the public fixture-generation tools in the runner's temporary directory.
set -euo pipefail

ffmpeg_sha=de668509caf9e35e3cd162473441fdb29538c6d96ed080292b3cf9e6fc5d558f
x264_revision=31e19f92f00c7003fa115047ce50978bc98c3a0d
root=$1
mkdir -p "$root"
cd "$root"
install_root="$PWD/install"
prefix="$install_root"
target=()
case "$(uname -s)" in
    MSYS*|MINGW*)
        target=(--target-os=mingw32)
        # gcc-ranlib launches a native child that expects a drive path.
        prefix="$(cygpath -m "$install_root")"
        ;;
esac

curl --fail --silent --show-error --location \
    https://ffmpeg.org/releases/ffmpeg-7.1.5.tar.xz -o ffmpeg.tar.xz
printf '%s  ffmpeg.tar.xz\n' "$ffmpeg_sha" | sha256sum -c -
tar -xf ffmpeg.tar.xz

git init -q x264
git -C x264 -c core.autocrlf=false fetch -q --depth 1 https://github.com/mirror/x264.git "$x264_revision"
git -C x264 -c core.autocrlf=false checkout -q --detach FETCH_HEAD
test "$(git -C x264 rev-parse HEAD)" = "$x264_revision"

# This is the isolated encoder used in the public fixture recipe. Remove
# only the documented frame-index marker before encoding ordinary testsrc2.
marker='    cb->i_low |= (0x35a4e4f5 >> (h->i_frame & 31) & 1) << 10;'
test "$(grep -Fxc "$marker" x264/common/cabac.c)" -eq 1
sed -i '/0x35a4e4f5/d' x264/common/cabac.c
printf 'Fixture encoder x264 %s\n' "$x264_revision"
(
    cd x264
    ./configure --prefix="$prefix" --enable-static --disable-cli --disable-asm \
        --bit-depth=8 --chroma-format=420
    if (( ${#target[@]} )); then
        # The r3108 dependency recipe joins many compiler calls into one
        # command, which exceeds the Windows process command-line limit.
        # This is a fresh source checkout, so only generated inputs need
        # to exist before the independent per-object compile commands.
        if grep -Fxq 'HAVE_OPENCL=yes' config.mak; then
            make common/oclobj.h
        fi
        touch .depend
    fi
    make -j4 > "$root/x264-build.log" 2>&1 || { tail -60 "$root/x264-build.log"; exit 1; }
    make install-lib-static > "$root/x264-install.log" 2>&1 || { tail -60 "$root/x264-install.log"; exit 1; }
)
(
    cd ffmpeg-7.1.5
    export PKG_CONFIG_PATH="$install_root/lib/pkgconfig"
    ./configure "${target[@]}" --prefix="$prefix" --cc="${CC:-gcc}" --pkg-config-flags=--static \
        --disable-autodetect --disable-everything --disable-doc --disable-debug \
        --disable-network --disable-ffplay \
        --enable-gpl --enable-libx264 \
        --enable-ffmpeg --enable-ffprobe --enable-indev=lavfi \
        --enable-protocol=file,pipe --enable-demuxer=mov \
        --enable-muxer=mp4,adts,rawvideo,pcm_s16le \
        --enable-filter=testsrc2,aevalsrc,scale,format,aformat,aresample,anull,trim,atrim,null \
        --enable-encoder=libx264,aac,rawvideo,pcm_s16le,wrapped_avframe \
        --enable-decoder=h264,aac,rawvideo,wrapped_avframe,pcm_f64le,pcm_f64le_planar \
        --enable-parser=h264,aac \
        || { tail -70 ffbuild/config.log; exit 1; }
    make -j4 > "$root/ffmpeg-build.log" 2>&1 || { tail -60 "$root/ffmpeg-build.log"; exit 1; }
    make install-progs > "$root/ffmpeg-install.log" 2>&1 || { tail -60 "$root/ffmpeg-install.log"; exit 1; }
)
