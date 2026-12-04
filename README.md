# recovery-compiler

Workflow GitHub Actions untuk build recovery **TWRP**, **PBRP**, dan **OrangeFox**
untuk device Xiaomi (contoh: `surya` — POCO X3 NFC), memakai device tree
[cykside/android_device_xiaomi_surya-pbrp](https://github.com/cykside/android_device_xiaomi_surya-pbrp)
sebagai contoh.

## Isi repo

```
.github/workflows/build-recovery.yml   # workflow utama (matrix TWRP/PBRP/OrangeFox)
.github/workflows/lint.yml             # shellcheck + validasi yaml/xml
scripts/setup-env.sh                   # bersihkan disk, swap, paket, repo, ccache
scripts/build.sh                       # sync source -> clone DT -> lunch -> mka -> artefak
manifests/pbrp-local.xml               # overlay PBRP di atas manifest TWRP (local manifest)
```

## Cara pakai

1. Buka **Actions → Build Recovery (TWRP / PBRP / OrangeFox) → Run workflow**.
2. Isi input:
   | input | default | keterangan |
   |---|---|---|
   | `variant` | `all` | `all` = 3 build paralel, atau pilih satu |
   | `device` | `surya` | codename |
   | `vendor` | `xiaomi` | vendor |
   | `device_tree` | `https://github.com/cykside/android_device_xiaomi_surya-pbrp` | URL device tree |
   | `dt_branch` | `android-12.1` | branch device tree |
   | `build_target` | `recoveryimage` | `recoveryimage` (A-only) / `bootimage` |
3. Hasil: **Artifacts** per varian (`twrp-surya`, `pbrp-surya`, `orangefox-surya`)
   + release otomatis `build-<run_number>` berisi semua `.img`/`.zip`.

## Sumber source tiap varian

| varian | manifest | catatan |
|---|---|---|
| TWRP | `minimal-manifest-twrp/platform_manifest_twrp_aosp` @ `twrp-12.1` | paling ringan & cepat |
| PBRP | manifest TWRP + `manifests/pbrp-local.xml` | `bootable/recovery`, `build/make`, `build/soong`, `system/{core,vold,security}`, `vendor/pb`, `vendor/utils` dari PBRP — tanpa perlu sync AOSP penuh seperti `manifest_pb` |
| OrangeFox | `gitlab.com/OrangeFox/sync` @ `12.1` | butuh akses gitlab.com dari runner |

## Yang membuat build lebih cepat

- `repo init --depth=1` + `repo sync -c --no-clone-bundle --no-tags -j$(nproc)`
  dan cache workspace terpisah per varian (`src-twrp`, `src-pbrp`, `src-fox`).
- **ccache** (`~/.ccache`, 6 GB) di-cache dengan `actions/cache` per varian+device,
  jadi build kedua hampir instant untuk file yang tidak berubah.
- PBRP tidak sync AOSP penuh (hemat ±60–90 GB download dan belasan menit sync).
- Runner dibersihkan dulu (dotnet, swift, android sdk, ghc, boost, az, toolcache)
  supaya ruang disk cukup untuk source + out.
- Swap 8 GB agar linker/ninja tidak OOM di runner 7 GB RAM.
- Matrix `max-parallel: 3`: ketiga varian jalan bersamaan di runner terpisah.
- Build gagal → log (`build-<variant>.log`) tetap diupload sebagai artefak.

## Menjalankan lokal

```bash
export VARIANT=pbrp DEVICE=surya VENDOR=xiaomi \
       DEVICE_TREE=https://github.com/cykside/android_device_xiaomi_surya-pbrp \
       DT_BRANCH=android-12.1
bash scripts/setup-env.sh     # butuh sudo
bash scripts/build.sh
# hasil: ./artifacts/pbrp-*.img
```

## Troubleshooting cepat

| error | penyebab | solusi |
|---|---|---|
| `Tidak ada lunch target valid` | nama product bukan `twrp_<device>` | set `EXTRA_LUNCH` (mis. `pb_surya-eng`) |
| `repo sync` gagal / timeout | rate limit GitHub | workflow retry 3×; jalankan ulang job |
| `No space left on device` | source + out > 60 GB | pakai `build_target: recoveryimage`, jangan `bootimage` untuk A-only |
| OrangeFox: gitlab tidak terjangkau | blokir jaringan runner | pakai varian `pbrp`/`twrp`, atau mirror gitlab |
| `vendor/twrp/config/common.mk` tidak ada | local manifest tidak terpasang | pastikan `manifests/pbrp-local.xml` ada di `.repo/local_manifests` |
