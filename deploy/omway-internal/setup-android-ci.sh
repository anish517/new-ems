#!/usr/bin/env bash
# One-time setup script for running Flutter Android + Fastlane CI jobs on omway-internal.
# Run as root ONCE on omway-internal:
#   sudo bash deploy/omway-internal/setup-android-ci.sh
#
# Installs:
#   - OpenJDK 17, Ruby, Bundler, and build dependencies
#   - Android SDK Command-Line Tools (platforms;android-36, build-tools;36.0.0) in /opt/android-sdk
#   - Flutter SDK (stable) in /opt/flutter
# All owned by gitlab-runner so GitLab CI shell jobs can execute without sudo.
set -euo pipefail

RUNNER_USER="${RUNNER_USER:-gitlab-runner}"
ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-/opt/android-sdk}"
FLUTTER_ROOT="${FLUTTER_ROOT:-/opt/flutter}"
CMDLINE_TOOLS_URL="https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip"

if [[ $EUID -ne 0 ]]; then
  echo "ERROR: Please run as root (sudo bash $0)." >&2
  exit 1
fi

if ! id "$RUNNER_USER" >/dev/null 2>&1; then
  echo "ERROR: User '$RUNNER_USER' does not exist on this host." >&2
  exit 1
fi

echo "== 1/5 Checking host resources (RAM, swap, disk)"
free -h
df -h /
FREE_GB=$(df -Pk / | awk 'NR==2 {print int($4 / 1024 / 1024)}')
TOTAL_MEM_MB=$(free -m | awk '/^Mem:/{m=$2} /^Swap:/{s=$2} END{print m+s}')
echo "Detected: ${FREE_GB} GB free disk, ${TOTAL_MEM_MB} MB total RAM+Swap."
if [[ "$FREE_GB" -lt 12 ]]; then
  echo "WARNING: Less than 12 GB free disk. Android SDK + Flutter + Gradle build typically require ~10-15 GB." >&2
fi
if [[ "$TOTAL_MEM_MB" -lt 3800 ]]; then
  echo "WARNING: Total RAM+Swap is below 4 GB. Consider adding a 4 GB swapfile before running Android builds." >&2
fi

echo "== 2/5 Installing OpenJDK 17, Ruby, Bundler & system libraries"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq \
  openjdk-17-jdk \
  unzip \
  curl \
  git \
  xz-utils \
  libglu1-mesa \
  ruby-full \
  build-essential

if ! command -v bundle >/dev/null 2>&1; then
  gem install bundler --no-document
fi

echo "== 3/5 Installing Android SDK command-line tools in ${ANDROID_SDK_ROOT}"
if [[ ! -x "${ANDROID_SDK_ROOT}/cmdline-tools/latest/bin/sdkmanager" ]]; then
  mkdir -p "${ANDROID_SDK_ROOT}/cmdline-tools"
  TMP_ZIP=$(mktemp /tmp/android-cmdtools.XXXXXX.zip)
  trap 'rm -f "$TMP_ZIP"' EXIT
  curl -fsSL "$CMDLINE_TOOLS_URL" -o "$TMP_ZIP"
  rm -rf "${ANDROID_SDK_ROOT}/cmdline-tools/latest" "${ANDROID_SDK_ROOT}/cmdline-tools/cmdline-tools"
  unzip -q "$TMP_ZIP" -d "${ANDROID_SDK_ROOT}/cmdline-tools"
  mv "${ANDROID_SDK_ROOT}/cmdline-tools/cmdline-tools" "${ANDROID_SDK_ROOT}/cmdline-tools/latest"
  rm -f "$TMP_ZIP"
fi

export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
export ANDROID_SDK_ROOT
export PATH="${ANDROID_SDK_ROOT}/cmdline-tools/latest/bin:${ANDROID_SDK_ROOT}/platform-tools:${PATH}"

yes | "${ANDROID_SDK_ROOT}/cmdline-tools/latest/bin/sdkmanager" --sdk_root="${ANDROID_SDK_ROOT}" --licenses >/dev/null || true
"${ANDROID_SDK_ROOT}/cmdline-tools/latest/bin/sdkmanager" --sdk_root="${ANDROID_SDK_ROOT}" \
  "platform-tools" \
  "platforms;android-36" \
  "build-tools;36.0.0"

chown -R "${RUNNER_USER}:${RUNNER_USER}" "${ANDROID_SDK_ROOT}"

echo "== 4/5 Installing Flutter SDK (stable) in ${FLUTTER_ROOT}"
if [[ ! -x "${FLUTTER_ROOT}/bin/flutter" ]]; then
  rm -rf "${FLUTTER_ROOT}"
  git clone https://github.com/flutter/flutter.git -b stable --depth 1 "${FLUTTER_ROOT}"
fi
chown -R "${RUNNER_USER}:${RUNNER_USER}" "${FLUTTER_ROOT}"

sudo -u "${RUNNER_USER}" bash -lc "
  set -e
  export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
  export ANDROID_SDK_ROOT='${ANDROID_SDK_ROOT}'
  export PATH='${FLUTTER_ROOT}/bin:${ANDROID_SDK_ROOT}/platform-tools:\$PATH'
  git config --global --add safe.directory '${FLUTTER_ROOT}'
  flutter --disable-analytics
  flutter config --android-sdk '${ANDROID_SDK_ROOT}'
  flutter precache --android
"

echo "== 5/5 Verifying toolchain as ${RUNNER_USER}"
sudo -u "${RUNNER_USER}" bash -lc "
  set -e
  export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
  export ANDROID_SDK_ROOT='${ANDROID_SDK_ROOT}'
  export PATH='${FLUTTER_ROOT}/bin:${ANDROID_SDK_ROOT}/platform-tools:\$PATH'
  java -version
  ruby -v
  bundle -v
  flutter --version
"

echo "== Done! omway-internal is ready for GitLab Android Fastlane releases."
