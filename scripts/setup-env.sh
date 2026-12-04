#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# setup-env.sh -- persiapan environment build recovery (TWRP / PBRP / OrangeFox)
# Didesain untuk GitHub Actions runner ubuntu-22.04, tapi jalan juga di lokal.
# ---------------------------------------------------------------------------
set -euo pipefail

log() { printf '\n\033[1;32m==> %s\033[0m\n' "$*"; }

log "Bebaskan disk (artefak runner yang tidak dipakai)"
sudo rm -rf /usr/share/dotnet /usr/share/swift /usr/local/lib/android/sdk \
            /opt/ghc /usr/local/share/boost /opt/az "${AGENT_TOOLSDIRECTORY:-/opt/hostedtoolcache}" || true
sudo swapoff -a || true

log "Swap 8G (mencegah OOM saat soong/ninja link)"
if [ ! -f /swapfile ]; then
  sudo fallocate -l 8G /swapfile || sudo dd if=/dev/zero of=/swapfile bs=1M count=8192
  sudo chmod 600 /swapfile
  sudo mkswap /swapfile >/dev/null
  sudo swapon /swapfile
fi
free -h || true

log "Install dependency build"
export DEBIAN_FRONTEND=noninteractive
sudo apt-get update -qq
sudo apt-get install -y -qq --no-install-recommends \
  bc bison build-essential ccache curl flex g++-multilib gcc-multilib git \
  gnupg gperf imagemagick jq lib32readline-dev lib32z1-dev libelf-dev \
  liblz4-tool libncurses-dev libsdl1.2-dev libssl-dev libxml2 libxml2-utils \
  lzop pngcrush rsync schedtool squashfs-tools xsltproc zip unzip zlib1g-dev \
  openjdk-11-jdk-headless aria2 python3 python-is-python3 file \
  || sudo apt-get install -y -qq build-essential git curl zip unzip ccache openjdk-11-jdk-headless

# libtinfo5 hilang di jammy, tapi dibeberapa prebuilt (mis. make lama) masih dicari
if ! ldconfig -p | grep -q 'libtinfo.so.5'; then
  sudo apt-get install -y -qq libtinfo5 || {
    TMP=$(mktemp -d)
    ( cd "$TMP" && aria2c -q -x4 "http://archive.ubuntu.com/ubuntu/pool/universe/n/ncurses/libtinfo5_6.2-0ubuntu2.1_amd64.deb" \
      && sudo dpkg -i libtinfo5_*.deb ) || true
    rm -rf "$TMP"
  }
fi

log "Java"
export JAVA_HOME="${JAVA_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
export PATH="$JAVA_HOME/bin:$PATH"
java -version || true

log "repo launcher"
if ! command -v repo >/dev/null 2>&1; then
  sudo curl -fsSL https://storage.googleapis.com/git-repo-downloads/repo -o /usr/local/bin/repo \
    || sudo curl -fsSL "https://gerrit.googlesource.com/git-repo/+/refs/heads/stable/repo?format=TEXT" \
         | base64 --decode | sudo tee /usr/local/bin/repo >/dev/null
  sudo chmod a+rx /usr/local/bin/repo
fi
repo --version 2>/dev/null | head -1 || true

git config --global user.name  "${GIT_USER_NAME:-recovery-ci}"
git config --global user.email "${GIT_USER_EMAIL:-recovery-ci@users.noreply.github.com}"
git config --global --add safe.directory '*'
git config --global core.compression 0

log "ccache"
export CCACHE_DIR="${CCACHE_DIR:-$HOME/.ccache}"
mkdir -p "$CCACHE_DIR"
ccache --max-size="${CCACHE_MAX_SIZE:-6G}" >/dev/null
ccache -z >/dev/null || true
{
  printf 'CCACHE_DIR=%s\n' "$CCACHE_DIR"
  printf 'JAVA_HOME=%s\n' "$JAVA_HOME"
  printf 'USE_CCACHE=1\n'
} >> "${GITHUB_ENV:-/dev/null}"

log "Selesai: $(df -h / | tail -1)"
