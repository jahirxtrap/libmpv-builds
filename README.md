# libmpv builds

Small libmpv builds made from one recipe for every platform: mpv with FFmpeg trimmed to the codecs, formats and protocols a streaming player needs, libplacebo without GPU backends and the software render API, LGPL only.

| Package | Built on | Notes |
| --- | --- | --- |
| `libmpv-<version>-linux-x86_64.tar.xz` | Ubuntu 22.04 | `lib/libmpv.so.2`, FFmpeg, libplacebo, dav1d and mbedtls inside; libass, PulseAudio and ALSA from the system |
| `libmpv-<version>-windows-x86_64.tar.xz` | Ubuntu 24.04, MinGW-w64 | `libmpv-2.dll` with everything inside and `mpv.def`, D3D11VA and DXVA2 decoding, Schannel TLS |
| `libmpv-<version>-android-<aarch64\|armv7\|x86_64>.tar.xz` | Ubuntu 22.04, Android NDK, API 26 | `lib/libmpv.so` with everything inside and libc++ static, MediaCodec decoding, AAudio and OpenSL ES; libass has no system font provider, so subtitle fonts come from `sub-fonts-dir` |
| `libmpv-<version>-macos-<universal\|arm64\|x86_64>.tar.xz` | macOS, macOS 11+ | `lib/libmpv.2.dylib` with everything inside and `@rpath` install name, VideoToolbox decoding, Core Audio, Core Text fonts |

Every package carries the headers and `SOURCES.txt` with the version, license and source of each component.

## Build

```bash
bash build.sh linux-x86_64
bash build.sh windows-x86_64
ANDROID_NDK_HOME=/path/to/ndk bash build.sh android-aarch64
bash build.sh macos-universal
```

The versions and their SHA-256 live in `versions.sh`. A tag `v<mpv version>-<revision>` builds every target and publishes the release.
