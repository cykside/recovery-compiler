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
fail()     { printf '::error title=Build %s gagal::%s\n' "$VARIANT" "$*"; exit 1; }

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
    # Jalur resmi OrangeFox: sync repo di gitlab, lalu orangefox_sync.sh
    git clone -q --depth=1 -b master https://gitlab.com/OrangeFox/sync.git "$WORKSPACE/ofox-sync" \
      || fail "gagal clone OrangeFox sync (gitlab.com tidak terjangkau)"
    chmod +x "$WORKSPACE/ofox-sync/orangefox_sync.sh"
    # script fox memanggil helper lain lewat nama relatif -> tambahkan ke PATH
    export PATH="$WORKSPACE/ofox-sync:$PATH"
    bash "$WORKSPACE/ofox-sync/orangefox_sync.sh" --branch 12.1 --path "$SRCPATH" \
      || fail "orangefox_sync.sh gagal (cek akses gitlab.com dari runner)"
    cd "$SRCPATH"
    if [ ! -d bootable/recovery/gui/theme ]; then
      git clone -q --depth=1 https://gitlab.com/OrangeFox/misc/theme.git bootable/recovery/gui/theme \
        || info "theme OrangeFox gagal di-clone (build tetap lanjut)"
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

# --- OrangeFox: butuh product makefile ofox_<device>.mk -------------------
if [ "$VARIANT" = "orangefox" ] && [ ! -f "$DT_PATH/ofox_${DEVICE}.mk" ]; then
  BASE_MK=""
  for cand in "twrp_${DEVICE}.mk" "fox_${DEVICE}.mk" "omni_${DEVICE}.mk" \
              "device_${DEVICE}.mk" "lineage_${DEVICE}.mk"; do
    if [ -f "$DT_PATH/$cand" ]; then
      BASE_MK="$cand"
      break
    fi
  done
  if [ -z "$BASE_MK" ]; then
    BASE_MK="$(ls "$DT_PATH"/*_"${DEVICE}".mk 2>/dev/null | head -1 | xargs -r basename)"
  fi
  [ -n "$BASE_MK" ] || fail "tidak menemukan product makefile di device tree $DT_PATH"

  info "Buat ofox_${DEVICE}.mk (base: $BASE_MK)"
  BRAND=$(grep -hE '^PRODUCT_BRAND\s*:=' "$DT_PATH/$BASE_MK" | head -1 | sed 's/.*:= *//')
  MODEL=$(grep -hE '^PRODUCT_MODEL\s*:=' "$DT_PATH/$BASE_MK" | head -1 | sed 's/.*:= *//')
  MANUF=$(grep -hE '^PRODUCT_MANUFACTURER\s*:=' "$DT_PATH/$BASE_MK" | head -1 | sed 's/.*:= *//')
  BRAND=${BRAND:-${VENDOR}}
  MANUF=${MANUF:-${VENDOR}}
  MODEL=${MODEL:-${DEVICE}}
  # Salin hanya baris non-inherit, lalu tulis ulang inherit ke vendor/twrp
  cat > "$DT_PATH/ofox_${DEVICE}.mk" <<EOF
# Dibuat otomatis oleh recovery-compiler (scripts/build.sh) dari ${BASE_MK}
_ofox_device_path := device/${VENDOR}/${DEVICE}

PRODUCT_RELEASE_NAME := ${DEVICE}

\$(call inherit-product, vendor/twrp/config/common.mk)
\$(call inherit-product, \$(_ofox_device_path)/device.mk)

PRODUCT_DEVICE := ${DEVICE}
PRODUCT_NAME := ofox_${DEVICE}
PRODUCT_BRAND := ${BRAND}
PRODUCT_MODEL := ${MODEL}
PRODUCT_MANUFACTURER := ${MANUF}
EOF

  printf '\nPRODUCT_MAKEFILES += $(LOCAL_DIR)/ofox_%s.mk\n' "$DEVICE" \
    >> "$DT_PATH/AndroidProducts.mk"
  cat "$DT_PATH/ofox_${DEVICE}.mk"
fi
endgroup

# ---------------------------------------------------------------------------
group "3/5 Lunch ($DEVICE)"
# ---------------------------------------------------------------------------
export ALLOW_MISSING_DEPENDENCIES=true
export WITH_SU=false
export FOX_USE_TWRP_RECOVERY_IMAGE_BUILDER="${FOX_USE_TWRP_RECOVERY_IMAGE_BUILDER:-1}"

set +u
# shellcheck disable=SC1091
source build/envsetup.sh
set -u

if [ "$VARIANT" = "orangefox" ]; then
  CANDIDATES="ofox_${DEVICE}-eng twrp_${DEVICE}-eng"
else
  CANDIDATES="twrp_${DEVICE}-eng"
fi

LUNCH_OK=0
set +u
for L in ${EXTRA_LUNCH:-} $CANDIDATES; do
  [ -z "$L" ] && continue
  if lunch "$L" >/dev/null 2>&1; then
    info "Lunch: $L"
    LUNCH_OK=1
    break
  fi
done
set -u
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
  cp -f "$f" "$ART/${VARIANT}-$(basename "$f")"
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
