#!/usr/bin/env bash
set -euo pipefail

target="${1:?usage: build.sh linux-x86_64|windows-x86_64|android-aarch64|android-armv7|android-x86_64|macos-arm64|macos-x86_64|macos-universal}"
root="$(cd "$(dirname "$0")" && pwd)"
. "$root/versions.sh"

if [ "$target" = macos-universal ]; then
  bash "$0" macos-arm64
  bash "$0" macos-x86_64
  package="$root/work/$target/package/libmpv"
  rm -rf "$root/work/$target"
  mkdir -p "$package/lib"
  cp -R "$root/work/macos-arm64/package/libmpv/include" "$root/work/macos-arm64/package/libmpv/SOURCES.txt" "$package/"
  lipo -create "$root/work/macos-arm64/package/libmpv/lib/libmpv.2.dylib" "$root/work/macos-x86_64/package/libmpv/lib/libmpv.2.dylib" -output "$package/lib/libmpv.2.dylib"
  ln -s libmpv.2.dylib "$package/lib/libmpv.dylib"
  lipo -info "$package/lib/libmpv.2.dylib"
  archive="$root/dist/libmpv-$MPV_VERSION-$target.tar.xz"
  tar -C "$root/work/$target/package" -cJf "$archive" libmpv
  (cd "$root/dist" && shasum -a 256 "${archive##*/}" > "${archive##*/}.sha256")
  ls -la "$archive"
  exit 0
fi
work="$root/work/$target"
prefix="$work/prefix"
dist="$root/dist"
jobs="$(getconf _NPROCESSORS_ONLN)"
rm -rf "$prefix" "$work/build"
mkdir -p "$work/src" "$work/build" "$prefix/lib/pkgconfig" "$prefix/include" "$dist"

decoders=(
  h264 hevc mpeg1video mpeg2video mpeg4 h263 msmpeg4v3 vp8 vp9 av1 libdav1d theora mjpeg png bmp webp rawvideo wrapped_avframe
  aac aac_fixed aac_latm mp3 mp3float mp2 mp2float ac3 ac3_fixed eac3 dca truehd mlp opus vorbis flac alac
  pcm_s16le pcm_s16be pcm_s24le pcm_s24be pcm_s32le pcm_f32le pcm_u8 pcm_alaw pcm_mulaw pcm_dvd pcm_bluray
  wmav1 wmav2 wmapro amrnb amrwb
  ass ssa srt subrip webvtt mov_text dvbsub dvdsub pgssub text ccaption microdvd subviewer
)
demuxers=(
  hls mpegts mpegps mpegvideo mov matroska flv live_flv avi asf aac ac3 eac3 dts truehd mp3 flac ogg wav aiff
  h264 hevc m4v concat data ass srt webvtt microdvd subviewer rtsp rtp sdp
)
protocols=(file http https httpproxy tcp tls udp rtp rtmp rtmps rtmpt rtmpts srtp crypto data hls mmsh mmst pipe subfile cache async)
parsers=(aac aac_latm ac3 av1 dca dvbsub dvdsub flac h263 h264 hevc mjpeg mlp mpeg4video mpegaudio mpegvideo opus png vorbis vp8 vp9 webp)
filters=(
  buffer buffersink abuffer abuffersink format aformat null anull scale aresample bwdif yadif hflip vflip
  transpose rotate crop bbox pad setsar setdar volume atempo asetrate pan amix testsrc
)
list() {
  local IFS=,
  echo "$*"
}

fetch() {
  set -e
  local name=$1 url=$2 sum=$3
  local archive="$work/src/${url##*/}"
  [ -f "$archive" ] || curl -fL --retry 3 -o "$archive" "$url"
  echo "$sum  $archive" | shasum -a 256 -c - >&2
  rm -rf "$work/src/$name"
  mkdir -p "$work/src/$name"
  tar -xf "$archive" -C "$work/src/$name" --strip-components=1
  echo "$work/src/$name"
}

static_pkg_config="$work/pkg-config"
cat > "$static_pkg_config" <<EOF
#!/bin/sh
for argument in "\$@"; do
  case "\$argument" in
    -*) ;;
    *) [ -f "$prefix/lib/pkgconfig/\$argument.pc" ] && exec pkg-config --static "\$@" ;;
  esac
done
exec pkg-config "\$@"
EOF
chmod +x "$static_pkg_config"
export PKG_CONFIG="$static_pkg_config"
export PKG_CONFIG_PATH="$prefix/lib/pkgconfig"
export CFLAGS="-O2 -fPIC -I$prefix/include"
export CXXFLAGS="$CFLAGS"
export LDFLAGS="-L$prefix/lib"

meson_args=(--prefix="$prefix" --libdir=lib --buildtype=release --default-library=static --wrap-mode=nofallback)
cmake_args=(-G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DBUILD_SHARED_LIBS=OFF)
ffmpeg_args=()
mpv_args=()
mpv_link="-L$prefix/lib"

case "$target" in
  linux-x86_64)
    ffmpeg_args+=(--enable-mbedtls --enable-version3 --enable-zlib)
    mpv_args+=(-Dpulse=enabled -Dalsa=enabled -Diconv=enabled -Dzlib=enabled)
    mpv_link="$mpv_link -lstdc++ -Wl,--exclude-libs,ALL -Wl,-Bsymbolic"
    ;;
  windows-x86_64)
    host=x86_64-w64-mingw32
    export CC="$host-gcc-posix" CXX="$host-g++-posix" AR="$host-ar" RANLIB="$host-ranlib" STRIP="$host-strip" NM="$host-nm" WINDRES="$host-windres"
    export PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig"
    cat > "$work/cross.txt" <<EOF
[binaries]
c = '$CC'
cpp = '$CXX'
ar = '$AR'
strip = '$STRIP'
windres = '$WINDRES'
dlltool = '$host-dlltool'
pkg-config = '$static_pkg_config'
nasm = 'nasm'

[host_machine]
system = 'windows'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'
EOF
    meson_args+=(--cross-file "$work/cross.txt")
    cmake_args+=(-DCMAKE_SYSTEM_NAME=Windows -DCMAKE_C_COMPILER="$CC" -DCMAKE_CXX_COMPILER="$CXX" -DCMAKE_RC_COMPILER="$WINDRES")
    hwaccels=()
    for codec in h264 hevc vp9 av1 mpeg2; do
      hwaccels+=("${codec}_d3d11va" "${codec}_d3d11va2" "${codec}_dxva2")
    done
    ffmpeg_args+=(
      --target-os=mingw32 --arch=x86_64 --cross-prefix="$host-" --enable-cross-compile --cc="$CC" --cxx="$CXX"
      --enable-schannel --enable-zlib --enable-d3d11va --enable-dxva2 --enable-hwaccel="$(list "${hwaccels[@]}")"
    )
    mpv_args+=(-Dwasapi=enabled -Dwin32-threads=enabled -Diconv=enabled -Dzlib=enabled)
    mpv_link="$mpv_link -lstdc++ -static -static-libgcc -static-libstdc++"
    ;;
  android-*)
    ndk="${ANDROID_NDK_HOME:?set ANDROID_NDK_HOME}"
    api=26
    case "$target" in
      android-aarch64) clang=aarch64-linux-android family=aarch64 cpu=armv8-a abi=arm64-v8a ;;
      android-armv7) clang=armv7a-linux-androideabi family=arm cpu=armv7-a abi=armeabi-v7a ;;
      android-x86_64) clang=x86_64-linux-android family=x86_64 cpu=x86-64 abi=x86_64 ;;
      *) echo "unknown target: $target" >&2; exit 1 ;;
    esac
    bin="$ndk/toolchains/llvm/prebuilt/linux-x86_64/bin"
    export CC="$bin/$clang$api-clang" CXX="$bin/$clang$api-clang++" AR="$bin/llvm-ar" RANLIB="$bin/llvm-ranlib" STRIP="$bin/llvm-strip" NM="$bin/llvm-nm"
    export PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig"
    [ "$family" = arm ] && export CFLAGS="$CFLAGS -mfpu=neon" CXXFLAGS="$CXXFLAGS -mfpu=neon"
    cat > "$work/cross.txt" <<EOF
[binaries]
c = '$CC'
cpp = '$CXX'
ar = '$AR'
strip = '$STRIP'
pkg-config = '$static_pkg_config'
nasm = 'nasm'

[host_machine]
system = 'android'
cpu_family = '$family'
cpu = '$family'
endian = 'little'
EOF
    meson_args+=(--cross-file "$work/cross.txt")
    cmake_args+=(-DCMAKE_TOOLCHAIN_FILE="$ndk/build/cmake/android.toolchain.cmake" -DANDROID_ABI="$abi" -DANDROID_PLATFORM="$api")
    mediacodec=()
    for codec in h264 hevc vp8 vp9 av1 mpeg2 mpeg4; do
      mediacodec+=("${codec}_mediacodec")
    done
    ffmpeg_args+=(
      --target-os=android --arch="$family" --cpu="$cpu" --enable-cross-compile --cc="$CC" --cxx="$CXX" --ar="$AR" --nm="$NM" --ranlib="$RANLIB" --strip="$STRIP"
      --enable-mbedtls --enable-version3 --enable-zlib --enable-jni --enable-mediacodec --enable-decoder="$(list "${mediacodec[@]}")"
    )
    mpv_args+=(-Daaudio=enabled -Dopensles=enabled -Dzlib=enabled)
    mpv_link="$mpv_link -lc++_static -lc++abi -Wl,--exclude-libs,ALL"
    ;;
  macos-arm64 | macos-x86_64)
    arch="${target#macos-}"
    export MACOSX_DEPLOYMENT_TARGET=11.0
    export CC=clang CXX=clang++
    export PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig"
    family="$arch"
    [ "$arch" = arm64 ] && family=aarch64
    cat > "$work/cross.txt" <<EOF
[binaries]
c = ['clang', '-arch', '$arch']
cpp = ['clang++', '-arch', '$arch']
objc = ['clang', '-arch', '$arch']
ar = 'ar'
strip = 'strip'
pkg-config = '$static_pkg_config'
nasm = 'nasm'

[host_machine]
system = 'darwin'
cpu_family = '$family'
cpu = '$family'
endian = 'little'
EOF
    meson_args+=(--cross-file "$work/cross.txt")
    cmake_args+=(-DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOSX_DEPLOYMENT_TARGET")
    toolbox=()
    for codec in h264 hevc vp9 av1 mpeg2; do
      toolbox+=("${codec}_videotoolbox")
    done
    ffmpeg_args+=(
      --target-os=darwin --arch="$arch" --enable-cross-compile --cc="$CC" --cxx="$CXX" --extra-cflags="-arch $arch" --extra-cxxflags="-arch $arch" --extra-ldflags="-arch $arch"
      --enable-mbedtls --enable-version3 --enable-zlib --enable-videotoolbox --enable-hwaccel="$(list "${toolbox[@]}")"
    )
    mpv_args+=(-Dcoreaudio=enabled -Diconv=enabled -Dzlib=enabled)
    mpv_link="$mpv_link -arch $arch -lc++ -Wl,-dead_strip"
    ;;
  *)
    echo "unknown target: $target" >&2
    exit 1
    ;;
esac

meson_build() {
  local source=$1
  shift
  meson setup "$work/build/${source##*/}" "$source" "${meson_args[@]}" "$@"
  meson install -C "$work/build/${source##*/}"
}

font_stack() {
  meson_build "$(fetch freetype "$FREETYPE_URL" "$FREETYPE_SHA256")" -Dharfbuzz=disabled -Dpng=disabled -Dbrotli=disabled -Dbzip2=disabled -Dzlib=disabled
  meson_build "$(fetch fribidi "$FRIBIDI_URL" "$FRIBIDI_SHA256")" -Ddocs=false -Dtests=false -Dbin=false
  meson_build "$(fetch harfbuzz "$HARFBUZZ_URL" "$HARFBUZZ_SHA256")" -Dfreetype=enabled -Dglib=disabled -Dgobject=disabled -Dcairo=disabled -Dicu=disabled -Dtests=disabled -Ddocs=disabled -Dutilities=disabled -Dcoretext=disabled
  meson_build "$(fetch libass "$LIBASS_URL" "$LIBASS_SHA256")" -Dfontconfig=disabled -Dlibunibreak=disabled -Dtest=disabled -Dcompare=disabled -Dprofile=disabled -Dfuzz=disabled -Dcheckasm=disabled "$@"
}

mbedtls_build() {
  local mbedtls
  mbedtls="$(fetch mbedtls "$MBEDTLS_URL" "$MBEDTLS_SHA256")"
  cmake -S "$mbedtls" -B "$work/build/mbedtls" "${cmake_args[@]}" -DENABLE_PROGRAMS=OFF -DENABLE_TESTING=OFF
  cmake --build "$work/build/mbedtls"
  cmake --install "$work/build/mbedtls"
}

if [ "$target" = windows-x86_64 ]; then
  zlib="$(fetch zlib "$ZLIB_URL" "$ZLIB_SHA256")"
  make -C "$zlib" -f win32/Makefile.gcc PREFIX="$host-" -j"$jobs" libz.a
  install -m644 "$zlib/libz.a" "$prefix/lib/"
  install -m644 "$zlib/zlib.h" "$zlib/zconf.h" "$prefix/include/"
  cat > "$prefix/lib/pkgconfig/zlib.pc" <<EOF
prefix=$prefix
Name: zlib
Description: zlib
Version: $ZLIB_VERSION
Libs: -L\${prefix}/lib -lz
Cflags: -I\${prefix}/include
EOF

  iconv="$(fetch libiconv "$LIBICONV_URL" "$LIBICONV_SHA256")"
  (cd "$iconv" && ./configure --host="$host" --prefix="$prefix" --enable-static --disable-shared --disable-nls && make -j"$jobs" && make install)

  font_stack -Ddirectwrite=enabled
else
  mbedtls_build
fi
case "$target" in
  android-*) font_stack -Drequire-system-font-provider=false ;;
  macos-*) font_stack -Dcoretext=enabled ;;
esac

meson_build "$(fetch dav1d "$DAV1D_URL" "$DAV1D_SHA256")" -Denable_tools=false -Denable_tests=false

ffmpeg="$(fetch ffmpeg "$FFMPEG_URL" "$FFMPEG_SHA256")"
for change in "$root"/patches/ffmpeg-*.patch; do
  patch -d "$ffmpeg" -p1 < "$change"
done
mkdir -p "$work/build/ffmpeg"
(
  cd "$work/build/ffmpeg"
  "$ffmpeg/configure" --prefix="$prefix" --pkg-config="$static_pkg_config" --enable-static --disable-shared --enable-pic \
    --disable-programs --disable-doc --disable-autodetect --disable-everything \
    --enable-avcodec --enable-avformat --enable-avfilter --enable-avdevice --enable-swscale --enable-swresample --enable-network \
    --enable-libdav1d --enable-bsfs --enable-indev=lavfi \
    --enable-decoder="$(list "${decoders[@]}")" --enable-demuxer="$(list "${demuxers[@]}")" \
    --enable-protocol="$(list "${protocols[@]}")" --enable-parser="$(list "${parsers[@]}")" --enable-filter="$(list "${filters[@]}")" \
    --extra-cflags="-I$prefix/include" --extra-ldflags="-L$prefix/lib" "${ffmpeg_args[@]}"
  make -j"$jobs"
  make install
)

libplacebo="$work/src/libplacebo"
rm -rf "$libplacebo"
git clone --quiet --recursive --shallow-submodules --depth 1 --branch "v$LIBPLACEBO_VERSION" "$LIBPLACEBO_GIT" "$libplacebo"
[ "$(git -C "$libplacebo" rev-parse HEAD)" = "$LIBPLACEBO_COMMIT" ]
meson_build "$libplacebo" -Dvulkan=disabled -Dopengl=disabled -Dd3d11=disabled -Dglslang=disabled -Dshaderc=disabled -Dlcms=disabled -Dlibdovi=disabled -Ddemos=false -Dtests=false -Dbench=false -Dfuzz=false -Dunwind=disabled -Dxxhash=disabled

mpv="$(fetch mpv "$MPV_URL" "$MPV_SHA256")"
LDFLAGS="$mpv_link" meson setup "$work/build/mpv" "$mpv" "${meson_args[@]}" --default-library=shared --auto-features=disabled \
  -Dlibmpv=true -Dcplayer=false -Dgpl=false -Dgl=disabled -Dtests=false -Dfuzzers=false -Dbuild-date=false \
  -Dmanpage-build=disabled -Dhtml-build=disabled -Dpdf-build=disabled -Dlibavdevice=enabled "${mpv_args[@]}"
meson install -C "$work/build/mpv"

package="$work/package/libmpv"
rm -rf "$work/package"
mkdir -p "$package/include"
cp -r "$prefix/include/mpv" "$package/include/"
case "$target" in
  linux-x86_64)
    mkdir -p "$package/lib"
    cp -a "$prefix"/lib/libmpv.so* "$package/lib/"
    strip --strip-unneeded "$package"/lib/libmpv.so.*.*
    ldd "$package"/lib/libmpv.so.2
    ;;
  android-*)
    mkdir -p "$package/lib"
    cp "$prefix/lib/libmpv.so" "$package/lib/"
    "$STRIP" --strip-unneeded "$package/lib/libmpv.so"
    "$(dirname "$CC")/llvm-readelf" -d "$package/lib/libmpv.so" | grep NEEDED
    ;;
  macos-*)
    mkdir -p "$package/lib"
    cp "$prefix/lib/libmpv.2.dylib" "$package/lib/"
    install_name_tool -id @rpath/libmpv.2.dylib "$package/lib/libmpv.2.dylib"
    strip -x "$package/lib/libmpv.2.dylib"
    otool -L "$package/lib/libmpv.2.dylib"
    ;;
  windows-x86_64)
    cp "$prefix/bin/libmpv-2.dll" "$package/"
    "$STRIP" --strip-unneeded "$package/libmpv-2.dll"
    {
      echo "LIBRARY libmpv-2"
      echo "EXPORTS"
      "$host-objdump" -p "$package/libmpv-2.dll" | awk '/\[ *[0-9]+\]/ && $NF ~ /^mpv_/ { print $NF }'
    } > "$package/mpv.def"
    grep -c "^mpv_" "$package/mpv.def"
    "$host-objdump" -p "$package/libmpv-2.dll" | grep "DLL Name"
    ;;
esac
cat > "$package/SOURCES.txt" <<EOF
mpv $MPV_VERSION (LGPL-2.1+) $MPV_URL
FFmpeg $FFMPEG_VERSION (LGPL) $FFMPEG_URL with the changes in patches/
libplacebo $LIBPLACEBO_VERSION (LGPL-2.1+) $LIBPLACEBO_GIT $LIBPLACEBO_COMMIT
dav1d $DAV1D_VERSION (BSD-2-Clause) $DAV1D_URL
mbedtls $MBEDTLS_VERSION (Apache-2.0) $MBEDTLS_URL
freetype $FREETYPE_VERSION (FTL) $FREETYPE_URL
fribidi $FRIBIDI_VERSION (LGPL-2.1+) $FRIBIDI_URL
harfbuzz $HARFBUZZ_VERSION (MIT) $HARFBUZZ_URL
libass $LIBASS_VERSION (ISC) $LIBASS_URL
zlib $ZLIB_VERSION (Zlib) $ZLIB_URL
libiconv $LIBICONV_VERSION (LGPL-2.1+) $LIBICONV_URL
EOF
archive="$dist/libmpv-$MPV_VERSION-$target.tar.xz"
tar -C "$work/package" -cJf "$archive" libmpv
(cd "$dist" && shasum -a 256 "${archive##*/}" > "${archive##*/}.sha256")
ls -la "$archive"
