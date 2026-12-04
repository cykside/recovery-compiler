#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# build.sh -- sync source + build satu varian recovery.
#
# Env wajib:
#   VARIANT      twrp | pbrp | orangefox
#   DEVICE       codename device (contoh: surya)
#   VENDOR       vendor device (contoh: xiaomi)
#   DEVICE_TREE  url git device tree
#   DT_BRANCH    branch device tree
# Env opsional:
#   BUILD_TARGET recoveryimage (default) | bootimage
#   JOBS         jumlah paralel job (default: nproc)
#   SRCPATH      lokasi source (default: $WORKSPACE/src-<variant>)
# ---------------------------------------------------------------------------
set -euo pipefail

VARIANT="${VARIANT:?VARIANT wajib (twrp|pbrp|orangefox)}"
DEVICE="${DEVICE:-surya}"
VENDOR="${VENDOR:-xiaomi}"
DEVICE_TREE="${DEVICE_TREE:?DEVICE_TREE wajib}"
DT_BRANCH="${DT_BRANCH:?DT_BRANCH wajib}"
BUILD_TARGET="${BUILD_TARGET:-recoveryimage}"
JOBS="${JOBS:-$(nproc)}"
WORKSPACE="${GITHUB_WORKSPACE:-$PWD}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG="${WORKSPACE}/build-${VARIANT}.log"

mkdir -p "$WORKSPACE"
# Semua output ikut ke log (dipakai untuk upload artefak kalau gagal)
exec > >(tee -a "$LOG") 2>&1

group()    { printf '::group::%s\n' "$*"; }
endgroup() { printf '::endgroup::\n'; }
info()     { printf '\033[1;36m[*] %s\033[0m\n' "$*"; }
fail() {
  printf '::error title=Build %s gagal::%s\n' "$VARIANT" "$*"
  # pancarkan ekor log sebagai annotation supaya error-nya kelihatan tanpa
  # harus membuka halaman log (juga terbaca lewat REST API)
  if [ -s "$LOG" ]; then
    grep -av '^::' "$LOG" | grep -av '^[[:space:]]*$' | tail -6 | while IFS= read -r l; do
      printf '::error title=%s log::%s\n' "$VARIANT" "${l:0:400}"
    done
  fi
  exit 1
}

# Jejak error: kalau mati karena set -e, laporkan perintah & ekor log sebagai
# annotation (satu-satunya kanal yang terbaca tanpa membuka halaman log).
trap 'rc=$?; [ $rc -eq 0 ] && exit 0;
      printf "::error title=%s gagal di::%s\n" "$VARIANT" "${BASH_COMMAND:0:300}";
      if [ -s "$LOG" ]; then grep -av "^::" "$LOG" | grep -av "^[[:space:]]*$" | tail -12 |
        while IFS= read -r l; do printf "::error title=%s log::%s\n" "$VARIANT" "${l:0:400}"; done; fi;
      exit $rc' ERR

export ALLOW_MISSING_DEPENDENCIES=true
export LC_ALL=C
export TZ="${TZ:-UTC}"
export VARIANT DEVICE VENDOR

# ---------------------------------------------------------------------------
group "1/5 Sync source ($VARIANT)"
# ---------------------------------------------------------------------------
SRCPATH="${SRCPATH:-$WORKSPACE/src-${VARIANT}}"
rm -rf "$SRCPATH"
mkdir -p "$SRCPATH"
cd "$SRCPATH"

TWRP_MANIFEST="https://github.com/minimal-manifest-twrp/platform_manifest_twrp_aosp"
TWRP_BRANCH="twrp-12.1"

repo_init() { # $1 manifest, $2 branch, $3 extra args
  repo init -q -u "$1" -b "$2" --depth=1 --no-repo-verify \
    --groups=all,-notdefault,-device,-darwin,-x86,-mips ${3:-}
}
repo_sync() {
  local attempt
  for attempt in 1 2 3; do
    info "repo sync (percobaan $attempt/3, -j$JOBS)"
    if repo sync -q -c --force-sync --force-remove-dirty \
         --no-clone-bundle --no-tags -j"$JOBS"; then
      return 0
    fi
    info "repo sync gagal, ulangi sebentar lagi..."
    sleep 15
  done
  fail "repo sync gagal setelah 3 percobaan"
}

case "$VARIANT" in
  twrp)
    repo_init  "$TWRP_MANIFEST" "$TWRP_BRANCH"
    repo_sync
    ;;
  pbrp)
    repo_init  "$TWRP_MANIFEST" "$TWRP_BRANCH"
    # overlay PBRP sebelum sync supaya proyek PBRP langsung ikut ter-sync
    mkdir -p .repo/local_manifests
    cp -f "$SCRIPT_DIR/../manifests/pbrp-local.xml" .repo/local_manifests/pbrp-local.xml
    repo_sync
    ;;
  orangefox)
    # Catatan: runner GitHub Actions tidak bisa menjangkau gitlab.com, jadi
    # pakai mirror resmi OrangeFox di GitHub dan --source github.
    SYNC_DIR="$WORKSPACE/ofox-sync"
    rm -rf "$SYNC_DIR"
    for url in https://github.com/OrangeFox-mirror/sync.git \
               https://gitlab.com/OrangeFox/sync.git; do
      if git clone -q --depth=1 -b master "$url" "$SYNC_DIR" 2>/dev/null; then
        info "OrangeFox sync diambil dari $url"
        break
      fi
      info "gagal clone $url, coba sumber lain..."
    done
    [ -f "$SYNC_DIR/orangefox_sync.sh" ] || fail "tidak bisa mendapatkan OrangeFox sync (github & gitlab gagal)"

    chmod +x "$SYNC_DIR/orangefox_sync.sh"
    # script memakai path relatif terhadap PWD (patches/, dll) -> wajib cd dulu
    cd "$SYNC_DIR"
    bash ./orangefox_sync.sh --branch 12.1 --path "$SRCPATH" --source github \
      || fail "orangefox_sync.sh gagal"

    cd "$SRCPATH"
    if [ ! -d bootable/recovery/gui/theme ]; then
      git clone -q --depth=1 https://github.com/OrangeFox-mirror/theme.git \
          bootable/recovery/gui/theme 2>/dev/null \
        || git clone -q --depth=1 https://gitlab.com/OrangeFox/misc/theme.git \
             bootable/recovery/gui/theme 2>/dev/null \
        || info "theme OrangeFox tidak ter-clone, build tetap lanjut"
    fi
    ;;
  *) fail "VARIANT tidak dikenal: $VARIANT" ;;
esac

[ -f build/envsetup.sh ] || fail "source tidak lengkap di $SRCPATH (build/envsetup.sh tidak ada)"
info "Source siap di $SRCPATH ($(du -sh . 2>/dev/null | cut -f1))"
endgroup

# ---------------------------------------------------------------------------
group "2/5 Clone device tree device/$VENDOR/$DEVICE"
# ---------------------------------------------------------------------------
DT_PATH="device/$VENDOR/$DEVICE"
mkdir -p "device/$VENDOR"
rm -rf "$DT_PATH"
git clone -q --single-branch --depth=1 -b "$DT_BRANCH" "$DEVICE_TREE" "$DT_PATH" \
  || fail "gagal clone device tree: $DEVICE_TREE ($DT_BRANCH)"

DT_SHA="$(git -C "$DT_PATH" rev-parse HEAD)"
info "Device tree commit: $(git -C "$DT_PATH" log --oneline -1)"
{
  echo "DT_BRANCH_SHA=$DT_SHA"
  echo "SRCPATH=$SRCPATH"
} >> "${GITHUB_ENV:-/dev/null}"

# stub dependency (dipakai beberapa skrip sync)
for dep in omni.dependencies twrp.dependencies ofox.dependencies; do
  [ -f "$DT_PATH/$dep" ] || printf '[\n]\n' > "$DT_PATH/$dep"
done

# --- OrangeFox: pastikan ada product makefile yang bisa di-lunch ----------
# Biasanya device tree sudah punya (twrp_<device>.mk / fox_<device>.mk) dan
# OrangeFox sync sudah mem-patch vendor/twrp/config/common.mk. Kalau tidak ada
# sama sekali, buat twrp_<device>.mk minimal supaya lunch tetap jalan.
if [ "$VARIANT" = "orangefox" ]; then
  if ! ls "$DT_PATH"/*_"${DEVICE}".mk >/dev/null 2>&1; then
    info "Tidak ada product makefile di DT, buat twrp_${DEVICE}.mk minimal"
    BRAND=$(grep -hE '^PRODUCT_BRAND\s*:=' "$DT_PATH"/*.mk 2>/dev/null | head -1 | sed 's/.*:= *//')
    MODEL=$(grep -hE '^PRODUCT_MODEL\s*:=' "$DT_PATH"/*.mk 2>/dev/null | head -1 | sed 's/.*:= *//')
    {
      echo "PRODUCT_RELEASE_NAME := ${DEVICE}"
      echo
      echo "\$(call inherit-product, vendor/twrp/config/common.mk)"
      echo "\$(call inherit-product, device/${VENDOR}/${DEVICE}/device.mk)"
      echo
      echo "PRODUCT_DEVICE := ${DEVICE}"
      echo "PRODUCT_NAME := twrp_${DEVICE}"
      echo "PRODUCT_BRAND := ${BRAND:-$VENDOR}"
      echo "PRODUCT_MODEL := ${MODEL:-$DEVICE}"
      echo "PRODUCT_MANUFACTURER := ${VENDOR}"
    } > "$DT_PATH/twrp_${DEVICE}.mk"
    printf '\nPRODUCT_MAKEFILES += $(LOCAL_DIR)/twrp_%s.mk\n' "$DEVICE" \
      >> "$DT_PATH/AndroidProducts.mk"
  fi
  info "Product makefile: $(cd "$DT_PATH" && ls ./*_"${DEVICE}".mk | xargs -n1 basename | tr '\n' ' ')"
fi
endgroup

# ---------------------------------------------------------------------------
group "3/5 Lunch ($DEVICE)"
# ---------------------------------------------------------------------------
export ALLOW_MISSING_DEPENDENCIES=true
export WITH_SU=false
export FOX_USE_TWRP_RECOVERY_IMAGE_BUILDER="${FOX_USE_TWRP_RECOVERY_IMAGE_BUILDER:-1}"

# PENTING: vendorsetup.sh bawaan TWRP/OrangeFox banyak memakai `[ ... ]` dan
# perintah yang mengembalikan non-zero (mis. `[ -s $FOX_MANIFEST_ROOT/... ]`).
# Kalau errexit/ERR trap masih aktif saat file itu di-source, shell langsung
# mati -> matikan dulu, baru hidupkan lagi setelah lunch.
export FOX_MANIFEST_ROOT="$SRCPATH"
export FOX_BUILD_DEVICE="$DEVICE"
set +eu
# shellcheck disable=SC1090,SC1091
source build/envsetup.sh 2>/dev/null || true
set -u

if [ "$VARIANT" = "orangefox" ]; then
  CANDIDATES="twrp_${DEVICE}-eng"
else
  CANDIDATES="twrp_${DEVICE}-eng"
fi

LUNCH_OK=0
set +eu
for L in ${EXTRA_LUNCH:-} $CANDIDATES; do
  [ -z "$L" ] && continue
  if lunch "$L" > /tmp/lunch.out 2>&1; then
    info "Lunch: $L"
    LUNCH_OK=1
    break
  fi
  info "lunch $L gagal, kutipan error:"
  grep -aE 'error|Error|not found|No such|unknown' /tmp/lunch.out | tail -3 || tail -3 /tmp/lunch.out
done
set -eu
[ "$LUNCH_OK" -eq 1 ] || fail "tidak ada lunch target valid (dicoba: $CANDIDATES)"
endgroup

# ---------------------------------------------------------------------------
group "4/5 Build $BUILD_TARGET"
# ---------------------------------------------------------------------------
ccache --max-size="${CCACHE_MAXSIZE:-6G}" >/dev/null 2>&1 || true
ccache -s 2>/dev/null | tail -4 || true
free -h || true

set +u
if ! mka -j"$JOBS" "$BUILD_TARGET"; then
  free -h || true
  # Emit baris error yang sebenarnya sebagai annotation supaya kelihatan di UI/API
  grep -aE '(^|[^a-z])(error:|fatal error:|FAILED:|ninja: build stopped|No rule to make target)' "$LOG" \
    | grep -av '^::' | tail -8 | while IFS= read -r line; do
      printf '::error title=%s build::%s\n' "$VARIANT" "${line:0:400}"
    done
  fail "make $BUILD_TARGET gagal (lihat log build-${VARIANT}.log)"
fi
set -u
endgroup

# ---------------------------------------------------------------------------
group "5/5 Kumpulkan artefak"
# ---------------------------------------------------------------------------
OUT="out/target/product/${DEVICE}"
ART="$WORKSPACE/artifacts"
mkdir -p "$ART"
shopt -s nullglob
FOUND=0
for f in "$OUT"/*.img "$OUT"/*.zip; do
  base="$(basename "$f")"
  # lewati image antara (ramdisk/dtb) supaya upload ringan & rilis bersih
  case "$base" in
    *ramdisk*|*dtb*|*dtbo*) continue ;;
  esac
  cp -f "$f" "$ART/${VARIANT}-${base}"
  FOUND=1
done
[ "$FOUND" -eq 1 ] || fail "tidak ada .img/.zip di $OUT"

# simpan info build
{
  echo "variant=$VARIANT"
  echo "device=$DEVICE"
  echo "vendor=$VENDOR"
  echo "device_tree=$DEVICE_TREE"
  echo "dt_branch=$DT_BRANCH"
  echo "dt_commit=$DT_SHA"
  echo "target=$BUILD_TARGET"
  echo "built_at=$(date -u +%FT%TZ)"
} > "$ART/${VARIANT}-build-info.txt"

ls -lh "$ART"
echo "ARTIFACT_DIR=$ART" >> "${GITHUB_ENV:-/dev/null}"
endgroup
