#!/bin/bash

# Parse args.
if [[ "$1" == "-h" ]]; then
    echo "Usage: $(basename "$0") [-jTHREADS] BUILD_PLATFORM BUILD_ARCH BUILD_TYPE REPOS_DIR TARGET_ZIP"
    exit 1
fi

THREADS_ARG=
if [[ "$1" == -j* ]]; then
    THREADS_ARG="$1"
    shift 1
fi

if [[ "$#" != 5 ]]; then
    echo "Five arguments required. Use -h for help."
    exit 1
fi

BUILD_PLATFORM="$1"
BUILD_ARCH="$2"
BUILD_TYPE="$3"
REPOS_DIR="$4"
TARGET_ZIP="$5"

# Echo on, fail on errors, fail on undefined var usage, fail on pipeline failure.
set -euxo pipefail

# Check ANDROID_NDK.
if [[ "$BUILD_PLATFORM" == "android" && "$ANDROID_NDK" == "" ]]; then
    echo "Please provide path to your NDK via NDK environment variable!"
    exit 1
fi

# Set up dir vars.
TMP_DIR="./tmp"
BUILD_DIR="$TMP_DIR/build"
INSTALL_DIR="$TMP_DIR/install"

# SDL install requires absolute paths for some reason.
function make_absolute() {
    if [[ "$1" == /* ]]; then
        echo "$1"
    else
        echo "$(pwd)/$1"
    fi
}

REPOS_DIR="$(make_absolute "$REPOS_DIR")"
TARGET_ZIP="$(make_absolute "$TARGET_ZIP")"
BUILD_DIR="$(make_absolute "$BUILD_DIR")"
INSTALL_DIR="$(make_absolute "$INSTALL_DIR")"

# Clean up old build if it exists, we want no surprises.
rm -rf "$BUILD_DIR"
rm -rf "$INSTALL_DIR"
rm -f "$TARGET_ZIP"

# Figure out additional args.
ADDITIONAL_THREADS_ARG_STRING="$THREADS_ARG"
ADDITIONAL_CMAKE_ARGS=(
    "-DCMAKE_POLICY_DEFAULT_CMP0091=NEW" # Enable CMAKE_MSVC_RUNTIME_LIBRARY.
    "-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded$<$<CONFIG:Debug>:Debug>"
)
ADDITIONAL_FFMPEG_ARGS=(
    "--arch=$BUILD_ARCH"
)

# Set up default SDL build mode.
SDL_BUILD_STATIC="ON"
SDL_BUILD_SHARED="OFF"

# Set platform-specific options.
if [[ "$BUILD_PLATFORM" == "darwin" ]]; then
    # Deployment target is in sync with what's set in the main OE repo in build_all.yml.
    export MACOSX_DEPLOYMENT_TARGET="11"

    ADDITIONAL_FFMPEG_ARGS+=(
        "--extra-cflags=-arch $BUILD_ARCH"
        "--extra-ldflags=-arch $BUILD_ARCH"
    )
    ADDITIONAL_CMAKE_ARGS+=(
        "-DCMAKE_OSX_ARCHITECTURES=$BUILD_ARCH"
    )
elif [[ "$BUILD_PLATFORM" == "windows" ]]; then
    ADDITIONAL_FFMPEG_ARGS+=(
        "--toolchain=msvc"
    )
    ADDITIONAL_CMAKE_ARGS+=(
        "-GNinja" # Use Ninja on windows. Default is MSVC project files, which are multi-config, and it's a mess.
    )

    # Note that we have to set CMAKE_(C|CXX)_FLAGS_(DEBUG|RELEASE|RELWITHDEBINFO) here and not CMAKE_(C|CXX)_FLAGS
    # because the former are appended to the latter in the compiler command line.

    if [[ "$BUILD_TYPE" == "Debug" ]]; then
        # this is where we set /MTd for ffmpeg on windows
        ADDITIONAL_FFMPEG_ARGS+=(
             "--enable-debug"
             "--extra-cflags=-MTd"
             "--extra-ldflags=-nodefaultlib:LIBCMT"
        )
        ADDITIONAL_CMAKE_ARGS+=(
            "-DCMAKE_C_FLAGS_DEBUG=-Z7 -Ob2 -Od"
            "-DCMAKE_CXX_FLAGS_DEBUG=-Z7 -Ob2 -Od"
        )
    else 
        # this is where we set /MT for ffmpeg on windows
        ADDITIONAL_FFMPEG_ARGS+=(
             "--extra-cflags=-MT"
        )
        ADDITIONAL_CMAKE_ARGS+=(
            "-DCMAKE_C_FLAGS_RELEASE=-Z7 -O2 -Ob2"
            "-DCMAKE_CXX_FLAGS_RELEASE=-Z7 -O2 -Ob2"
            "-DCMAKE_C_FLAGS_RELWITHDEBINFO=-Z7 -O2 -Ob2"
            "-DCMAKE_CXX_FLAGS_RELWITHDEBINFO=-Z7 -O2 -Ob2"
        )
    fi
elif [[ "$BUILD_PLATFORM" == "linux" ]]; then
    if [[ "$BUILD_ARCH" == "x86" ]]; then
        ADDITIONAL_CMAKE_ARGS+=(
            "-DCMAKE_CXX_FLAGS=-m32"
            "-DCMAKE_C_FLAGS=-m32"
        )
        ADDITIONAL_FFMPEG_ARGS+=(
            "--extra-cflags=-m32"
            "--extra-ldflags=-m32"
        )
    fi
elif [[ "$BUILD_PLATFORM" == "android" ]]; then
    if [[ "$BUILD_ARCH" == "arm32" ]]; then
        ANDROID_ARCH_PREFIX=armv7a-linux-androideabi
        ANDROID_ARCH_ABI=armeabi-v7a
        ADDITIONAL_FFMPEG_ARGS+=(
            "--cpu=cortex-a8"
            "--enable-neon"
            "--enable-thumb"
            "--extra-cflags=-march=armv7-a -mcpu=cortex-a8 -mfpu=vfpv3-d16 -mfloat-abi=softfp -mthumb"
            "--extra-ldflags=-Wl,--fix-cortex-a8"
        )
    elif [[ "$BUILD_ARCH" == "arm64" ]]; then
        ANDROID_ARCH_PREFIX=aarch64-linux-android
        ANDROID_ARCH_ABI=arm64-v8a
        ADDITIONAL_FFMPEG_ARGS+=(
            "--enable-neon"
        )
    elif [[ "$BUILD_ARCH" == "x86" ]]; then
        ANDROID_ARCH_PREFIX=i686-linux-android
        ANDROID_ARCH_ABI=x86
        ADDITIONAL_FFMPEG_ARGS+=(
            "--disable-asm" # Need the old gcc toolchain for x86 asm to work.
            "--extra-cflags=-march=atom -msse3 -ffast-math -mfpmath=sse"
        )
    elif [[ "$BUILD_ARCH" == "x86_64" ]]; then
        ANDROID_ARCH_PREFIX=x86_64-linux-android
        ANDROID_ARCH_ABI=x86_64
        ADDITIONAL_FFMPEG_ARGS+=(
            "--enable-x86asm"
            "--extra-cflags=-march=atom -msse3 -ffast-math -mfpmath=sse"
        )
    fi

    ANDROID_PLATFORM_VERSION=21
    ANDROID_TOOLCHAIN=${ANDROID_NDK}/toolchains/llvm/prebuilt/linux-x86_64

    ADDITIONAL_FFMPEG_ARGS+=(
        "--disable-vulkan" # Compilation fails to find vulkan_beta.h.
        "--cross-prefix=${ANDROID_TOOLCHAIN}/bin/llvm-"
        "--cc=${ANDROID_TOOLCHAIN}/bin/${ANDROID_ARCH_PREFIX}${ANDROID_PLATFORM_VERSION}-clang"
        "--cxx=${ANDROID_TOOLCHAIN}/bin/${ANDROID_ARCH_PREFIX}${ANDROID_PLATFORM_VERSION}-clang++"
        "--target-os=linux"
        "--pkg-config=pkg-config"
        "--sysroot=${ANDROID_TOOLCHAIN}/sysroot/"
    )

    # These are derived from what gradle passes to cmake.
    # Note that args with ANDROID_ prefix are processed by the toolchain file.
    ADDITIONAL_CMAKE_ARGS+=(
        "-DCMAKE_SYSTEM_NAME=Android"
        "-DCMAKE_SYSTEM_VERSION=$ANDROID_PLATFORM_VERSION"
        "-DANDROID_PLATFORM=android-$ANDROID_PLATFORM_VERSION"
        "-DANDROID_ABI=$ANDROID_ARCH_ABI"
        "-DCMAKE_ANDROID_ARCH_ABI=$ANDROID_ARCH_ABI"
        "-DANDROID_NDK=$ANDROID_NDK"
        "-DCMAKE_ANDROID_NDK=$ANDROID_NDK"
        "-DCMAKE_TOOLCHAIN_FILE=$ANDROID_NDK/build/cmake/android.toolchain.cmake"
        "-DANDROID_STL=c++_static"
    )

    # On Android we build shared SDL so that we don't have to patch SDLActivity.getLibraries, which instructs SDL
    # java runtime to load libSDL2.so first.
    SDL_BUILD_STATIC="OFF"
    SDL_BUILD_SHARED="ON"
fi

function replace_in_file() {
    local FILE_PATH="$1"
    local PATTERN="$2"
    local REPLACEMENT="$3"

    # MacOS sed doesn't have -i, so we have to copy & move.
    sed -e "s/$PATTERN/$REPLACEMENT/" "$FILE_PATH" >"$FILE_PATH.fixed"
    mv "$FILE_PATH.fixed" "$FILE_PATH"
}

MERGE_CMAKE_ARGS_ARRAY=()
function marge_cmake_args() {
    local prefix="$1"
    local -a in out
    in=("${MERGE_CMAKE_ARGS_ARRAY[@]}")

    local a name base val
    local merged_val=""
    local seen=0

    for a in "${in[@]}"; do
        if [[ $a == -D*=* ]]; then
            name=${a#-D}                 # e.g., CMAKE_C_FLAGS=...  (or CMAKE_C_FLAGS:STRING=...)
            base=${name%%=*}             # the part before '='
            val=${name#*=}               # the part after '=' (may be empty)

            if [[ $base == "$prefix" ]]; then
                seen=1
                if [[ -n $val ]]; then
                    [[ -n $merged_val ]] && merged_val+=" "
                    merged_val+="$val"
                fi
                continue
            fi
        fi
        out+=("$a")
    done

    (( seen )) && out+=("-D${prefix}=${merged_val}")

    MERGE_CMAKE_ARGS_ARRAY=("${out[@]}")
}

function cmake_install() {
    local BUILD_TYPE="$1"
    local SOURCE_DIR="$2"
    local BUILD_DIR="$3"
    local INSTALL_DIR="$4"
    local THREADS_ARG_STRING="$5"
    shift 5 # The rest are cmake args

    MERGE_CMAKE_ARGS_ARRAY=("$@")
    marge_cmake_args CMAKE_C_FLAGS
    marge_cmake_args CMAKE_CXX_FLAGS

    cmake \
        -S "$SOURCE_DIR" \
        -B "$BUILD_DIR" \
        "-DCMAKE_BUILD_TYPE=$BUILD_TYPE" \
        "-DCMAKE_INSTALL_PREFIX=$INSTALL_DIR" \
        "${MERGE_CMAKE_ARGS_ARRAY[@]}"

    # $THREADS_ARG_STRING will glob, this is intentional.
    cmake \
        --build "$BUILD_DIR" \
        $THREADS_ARG_STRING \
        --verbose \
        --target install
}

function copy_licenses() {
    local SOURCE_DIR="$1"
    local LIBRARY="$2"
    shift 2 # The rest are license file paths relative to SOURCE_DIR

    local FILE_PATH
    for FILE_PATH in "$@"; do
        mkdir -p "$(dirname "$INSTALL_DIR/share/licenses/$LIBRARY/$FILE_PATH")"
        cp "$SOURCE_DIR/$FILE_PATH" "$INSTALL_DIR/share/licenses/$LIBRARY/$FILE_PATH"
    done
}

function ffmpeg_install() {
    # Note: we build ffmpeg in release even when debug build is requested.
    local SOURCE_DIR="$1"
    local BUILD_DIR="$2"
    local INSTALL_DIR="$3"
    local THREADS_ARG_STRING="$4"
    shift 4 # The rest are configure args

    mkdir -p "$BUILD_DIR"
    pushd "$BUILD_DIR"
    "$SOURCE_DIR/configure" \
        "--prefix=$INSTALL_DIR" \
        "--disable-everything" \
        "--disable-gpl" \
        "--disable-version3" \
        "--disable-nonfree" \
        "--enable-small" \
        "--enable-runtime-cpudetect" \
        "--disable-gray" \
        "--disable-swscale-alpha" \
        "--disable-programs" \
        "--disable-ffmpeg" \
        "--disable-ffplay" \
        "--disable-ffprobe" \
        "--disable-iconv" \
        "--disable-doc" \
        "--disable-htmlpages" \
        "--disable-manpages" \
        "--disable-podpages" \
        "--disable-txtpages" \
        "--disable-avdevice" \
        "--disable-postproc" \
        "--disable-avfilter" \
        "--disable-network" \
        "--enable-avcodec" \
        "--enable-avformat" \
        "--enable-avutil" \
        "--enable-swresample" \
        "--enable-swscale" \
        "--disable-devices" \
        "--disable-encoders" \
        "--disable-filters" \
        "--disable-hwaccels" \
        "--disable-decoders" \
        "--disable-libdrm" \
        "--enable-decoder=mp3*" \
        "--enable-decoder=adpcm*" \
        "--enable-decoder=pcm*" \
        "--enable-decoder=bink" \
        "--enable-decoder=binkaudio_dct" \
        "--enable-decoder=binkaudio_rdft" \
        "--enable-decoder=smackaud" \
        "--enable-decoder=smacker" \
        "--disable-muxers" \
        "--disable-demuxers" \
        "--enable-demuxer=mp3" \
        "--enable-demuxer=bink" \
        "--enable-demuxer=binka" \
        "--enable-demuxer=smacker" \
        "--enable-demuxer=pcm*" \
        "--enable-demuxer=wav" \
        "--disable-parsers" \
        "--disable-bsfs" \
        "--disable-protocols" \
        "--enable-protocol=file" \
        "--enable-cross-compile" \
        "$@"
    popd

    # We don't want to link with bcrypt. This is windows-only, but doesn't really need an if around it.
    replace_in_file \
        "$BUILD_DIR/config.h" \
        "#define HAVE_BCRYPT [01]" \
        "#define HAVE_BCRYPT 0"
    cat "$BUILD_DIR/config.h" | grep "HAVE_BCRYPT"

    # $THREADS_ARG_STRING will glob, this is intentional.
    make \
        -C "$BUILD_DIR" \
        $THREADS_ARG_STRING \
        install V=1

    # On windows under msys we get file names is if we were on linux, and cmake find_package can't see them.
    # So we need to fix the file names. Note that .a and .lib are identical file format-wise.
    if [[ "$BUILD_PLATFORM" == "windows" ]]; then
        pushd "$INSTALL_DIR/lib"
        for FILE_NAME in *.a; do
            NEW_FILE_NAME="$FILE_NAME"
            NEW_FILE_NAME="${NEW_FILE_NAME%.a}.lib" # replace suffix: .a -> .lib.
            NEW_FILE_NAME="${NEW_FILE_NAME#lib}"    # drop "lib" prefix.
            mv "$FILE_NAME" "$NEW_FILE_NAME"
        done
        popd
    fi

    # If we do want to link with bcrypt, there is this workaround. Will it blow up if the target binary links with
    # bcrypt explicitly? I didn't check, but I'd bet it will. Commented out for now.
    # lib -nologo "-out:$INSTALL_DIR/lib/avutil_fixed.lib" bcrypt.lib "$INSTALL_DIR/lib/avutil.lib"
    # mv "$INSTALL_DIR/lib/avutil_fixed.lib" "$INSTALL_DIR/lib/avutil.lib"
}

git -C "$REPOS_DIR" submodule update --init

ffmpeg_install \
    "$REPOS_DIR/ffmpeg" \
    "$BUILD_DIR/ffmpeg" \
    "$INSTALL_DIR" \
    "$ADDITIONAL_THREADS_ARG_STRING" \
    "${ADDITIONAL_FFMPEG_ARGS[@]}"
copy_licenses "$REPOS_DIR/ffmpeg" ffmpeg LICENSE.md COPYING.LGPLv2.1 # --disable-gpl and --disable-version3 leave FFmpeg under LGPL 2.1 or later.

if [[ "$BUILD_PLATFORM" != "android" ]]; then
    # ZLIB_COMPAT makes zlib-ng install as zlib.h and libz, so that everything that links zlib gets zlib-ng instead,
    # libpng and ffmpeg included. BUILD_TESTING also drags in a googletest clone, and the SIMD options we want are
    # on by default, dispatched at runtime.
    cmake_install \
        "$BUILD_TYPE" \
        "$REPOS_DIR/zlib_ng" \
        "$BUILD_DIR/zlib_ng" \
        "$INSTALL_DIR" \
        "$ADDITIONAL_THREADS_ARG_STRING" \
        "${ADDITIONAL_CMAKE_ARGS[@]}" \
        "-DZLIB_COMPAT=ON" \
        "-DBUILD_TESTING=OFF" \
        "-DBUILD_SHARED_LIBS=OFF" \
        "-DCMAKE_DEBUG_POSTFIX=d" # This is needed for non-config find_package to work.
    copy_licenses "$REPOS_DIR/zlib_ng" zlib-ng LICENSE.md
fi

cmake_install \
    "$BUILD_TYPE" \
    "$REPOS_DIR/openal_soft" \
    "$BUILD_DIR/openal_soft" \
    "$INSTALL_DIR" \
    "$ADDITIONAL_THREADS_ARG_STRING" \
    "${ADDITIONAL_CMAKE_ARGS[@]}" \
    "-DLIBTYPE=STATIC" \
    "-DALSOFT_UTILS=OFF" \
    "-DALSOFT_EXAMPLES=OFF" \
    "-DALSOFT_TESTS=OFF"
copy_licenses "$REPOS_DIR/openal_soft" openal-soft COPYING BSD-3Clause LICENSE-pffft fmt-11.1.1/LICENSE # OpenAL Soft compiles fmt in.

cmake_install \
    "$BUILD_TYPE" \
    "$REPOS_DIR/libpng" \
    "$BUILD_DIR/libpng" \
    "$INSTALL_DIR" \
    "$ADDITIONAL_THREADS_ARG_STRING" \
    "${ADDITIONAL_CMAKE_ARGS[@]}" \
    "-DPNG_SHARED=OFF" \
    "-DPNG_FRAMEWORK=OFF" \
    "-DPNG_TESTS=OFF" \
    "-DPNG_TOOLS=OFF" \
    "-DZLIB_ROOT=$INSTALL_DIR" \
    "-DZLIB_USE_STATIC_LIBS=ON"
copy_licenses "$REPOS_DIR/libpng" libpng LICENSE

cmake_install \
    "$BUILD_TYPE" \
    "$REPOS_DIR/sdl" \
    "$BUILD_DIR/sdl" \
    "$INSTALL_DIR" \
    "$ADDITIONAL_THREADS_ARG_STRING" \
    "${ADDITIONAL_CMAKE_ARGS[@]}" \
    "-DSDL_STATIC=$SDL_BUILD_STATIC" \
    "-DSDL_SHARED=$SDL_BUILD_SHARED" \
    "-DSDL_TEST_LIBRARY=OFF"
# SDL compiles in hidapi, under the original of the three licenses it offers, and yuv2rgb, which is BSD.
copy_licenses "$REPOS_DIR/sdl" SDL3 LICENSE.txt src/hidapi/LICENSE-orig.txt src/video/yuv2rgb/LICENSE

# We don't need executables.
rm -rf "$INSTALL_DIR/bin"

# SDL installs its license here when built with MSVC, and /share/licenses has it already. The rmdir fails if
# anything else ever lands here.
if [[ -d "$INSTALL_DIR/licenses" ]]; then
    rm "$INSTALL_DIR/licenses/SDL3/LICENSE.txt"
    rmdir "$INSTALL_DIR/licenses/SDL3" "$INSTALL_DIR/licenses"
fi

# We don't need docs & everything else from /share.
# But we need to keep /share/java with SDL3*.jar, and /share/licenses.
find "$INSTALL_DIR/share" -mindepth 1 -maxdepth 1 -not -name java -not -name licenses -exec rm "-r" "{}" ";"

# We don't need all the symlinks.
find $INSTALL_DIR -type l -exec rm "{}" ";"

# We don't want unneeded path in the zip archive, and there is no other way to do it except with pushd/popd:
# https://superuser.com/questions/119649/avoid-unwanted-path-in-zip-file/119661
pushd "$INSTALL_DIR"
zip -r "$TARGET_ZIP" ./*
popd
