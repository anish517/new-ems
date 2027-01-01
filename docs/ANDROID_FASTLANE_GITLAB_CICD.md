# Android CI/CD Guide — Flutter + Fastlane on GitLab (`omway-internal`)

This document describes the complete setup, security safeguards, DevOps prerequisites, and day-to-day release workflow for automating Android Play Store releases for **Omway Tech EMS** (`omwaytechnologies.com`) using **GitLab CI** and **Fastlane** on the `omway-internal` runner.

---

## 1. Architecture Overview

```mermaid
flowchart LR
    Dev["Developer pushes master or tag v2.x.x"] --> GL["GitLab CI (gitlab.omwaytech.com)"]
    GL -->|"Auto (master only)"| BE["test:backend -> deploy:production"]
    GL -->|"Manual Play Button"| INT["release:android:internal (omway-internal)"]
    INT -->|"Pre-flight disk check + -Xmx2G cap"| AAB["Build signed app-release.aab"]
    AAB -->|"Fastlane + auto versionCode (+1)"| GP_INT["Google Play: Internal Testing (completed)"]
    GP_INT -->|"Manual 10s job (no Gradle)"| PROM["promote:android:production"]
    PROM --> GP_PROD["Google Play: Production (draft)"]
    GP_PROD -->|"Human clicks Send for review"| LIVE["Play Store Review & Rollout"]
```

### Key Design Decisions
- **Package Name (`applicationId`):** `omwaytechnologies.com` (defined in `frontend/android/app/build.gradle.kts`)
- **Production API URL:** `https://ems.omwaytechnologies.com`
- **Triggers:** Existing `test:backend` and `deploy:production` jobs on `master` stay unchanged and fast. Android jobs are **manual Play (▶) triggers** available on `master` and on version tags (`v*.*.*`).
- **Versioning:**
  - `versionCode`: Automatically queried from Google Play Console (`max(all tracks) + 1`) so duplicate version code errors never occur.
  - `versionName`: Automatically extracted from git tags (e.g. `v2.0.2` → `2.0.2`), or read from `frontend/pubspec.yaml` when run on `master`.
- **Play Store Tracks:**
  - **Internal Testing** → uploaded as `completed` (available to internal testers immediately).
  - **Production** → promoted from Internal Testing (10-second job, zero Gradle build) or uploaded fresh as a **`draft`** so a human reviews release notes and clicks **Send for review** in Play Console.
- **Zero GitLab Artifact Bloat:** `.aab` files are uploaded directly to Google Play and cleaned up locally in `after_script` to conserve disk space.

---

## 2. Production Server Safety Guards (`omway-internal`)

Because `omway-internal` is a **shell executor** hosted directly on the live production server (running PostgreSQL, Gunicorn, and Nginx for `ems.omwaytechnologies.com`), every Android build job enforces the following safeguards:

| Safeguard | Implementation | Why it is required |
| :--- | :--- | :--- |
| **Pre-flight Disk Check** | Aborts immediately if free disk `< 6 GB` | Prevents Gradle/Flutter from filling disk and crashing PostgreSQL |
| **Gradle RAM Override** | Ephemeral `GRADLE_USER_HOME/gradle.properties` sets `-Xmx2G -XX:MaxMetaspaceSize=1G` | Local `frontend/android/gradle.properties` uses `-Xmx8G`, which would OOM-kill production |
| **No Background Daemon** | `org.gradle.daemon=false`, `org.gradle.workers.max=2` | Ensures Gradle exits completely and frees all RAM after the job |
| **CPU Priority** | Runs under `nice -n 10` | Keeps live web/API traffic responsive during Android compilation |
| **Concurrency Lock** | `resource_group: android-build` | Guarantees two Android builds never run simultaneously |
| **Secret Shredding** | `after_script` deletes keystore, `key.properties`, `google-services.json`, `play-store-key.json`, and `frontend/build/app` | Guarantees secrets are removed even if the build fails |

---

## 3. One-Time Prerequisites

### 3.1 DevOps Server Setup on `omway-internal` (One-Time, ~10 min)

> **Who does this:** DevOps / Server Admin with `root` / SSH access to `omway-internal`.  
> **After this one-time installation, DevOps is not required for future releases.**

#### Hardware Minimums to Confirm First
```bash
free -h      # Confirm >= 4 GB total RAM + swap (add 4 GB swapfile if RAM <= 4 GB)
df -h /      # Confirm >= 15-20 GB free disk space
```

#### Tools to Install for the `gitlab-runner` User
1. **OpenJDK 17** (`compileOptions` & Kotlin target `JavaVersion.VERSION_17`):
   ```bash
   sudo apt-get update
   sudo apt-get install -y openjdk-17-jdk unzip curl git xz-utils libglu1-mesa ruby-full build-essential
   sudo gem install bundler
   ```
2. **Android SDK Command-Line Tools** (installed under `/opt/android-sdk`, readable/writable by `gitlab-runner`):
   ```bash
   sudo mkdir -p /opt/android-sdk/cmdline-tools
   cd /tmp
   curl -fsSL https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip -o cmdtools.zip
   sudo unzip -q cmdtools.zip -d /opt/android-sdk/cmdline-tools
   sudo mv /opt/android-sdk/cmdline-tools/cmdline-tools /opt/android-sdk/cmdline-tools/latest
   rm -f cmdtools.zip

   export ANDROID_SDK_ROOT=/opt/android-sdk
   export PATH="$ANDROID_SDK_ROOT/cmdline-tools/latest/bin:$ANDROID_SDK_ROOT/platform-tools:$PATH"
   yes | sudo -E /opt/android-sdk/cmdline-tools/latest/bin/sdkmanager --licenses
   sudo -E /opt/android-sdk/cmdline-tools/latest/bin/sdkmanager \
     "platform-tools" \
     "platforms;android-36" \
     "build-tools;36.0.0"

   sudo chown -R gitlab-runner:gitlab-runner /opt/android-sdk
   ```
3. **Flutter SDK** (installed under `/opt/flutter` for `gitlab-runner`):
   ```bash
   sudo git clone https://github.com/flutter/flutter.git -b stable --depth 1 /opt/flutter
   sudo chown -R gitlab-runner:gitlab-runner /opt/flutter
   sudo -u gitlab-runner /opt/flutter/bin/flutter --disable-analytics
   sudo -u gitlab-runner /opt/flutter/bin/flutter precache --android
   sudo -u gitlab-runner /opt/flutter/bin/flutter doctor
   ```
4. **Verify as `gitlab-runner`:**
   ```bash
   sudo -u gitlab-runner bash -lc '
     export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
     export ANDROID_SDK_ROOT=/opt/android-sdk
     export PATH="/opt/flutter/bin:$ANDROID_SDK_ROOT/platform-tools:$PATH"
     java -version && flutter --version && ruby -v && bundle -v
   '
   ```

---

### 3.2 Google Play Console API Access (One-Time, ~5 min)

1. Open **Google Cloud Console** (same Google account/project or a dedicated project).
2. Navigate to **APIs & Services → Library**, search for **Google Play Android Developer API**, and click **Enable**.
3. Go to **IAM & Admin → Service Accounts → Create Service Account**:
   - Name: `gitlab-fastlane-deployer`
   - Skip optional project roles → click **Done**.
4. Open the created service account → **Keys → Add Key → Create new key → JSON** → download the `.json` file (keep it private; **never commit it to git**).
5. Copy the service account's email address (e.g. `gitlab-fastlane-deployer@<project>.iam.gserviceaccount.com`).
6. Open **Google Play Console → Users and permissions → Invite new users**:
   - Paste the service account email.
   - Under **App permissions**, select **Omway Tech (`omwaytechnologies.com`)** and grant:
     - **View app information and download bulk reports**
     - **Manage production releases**
     - **Manage testing track releases**
   - Click **Invite user → Send invite**.

---

### 3.3 GitLab CI/CD Variables (One-Time)

In GitLab, go to **Project → Settings → CI/CD → Variables** and add these **6 variables**:

| Variable Name | Source on Developer PC | Type & Recommended Flags |
| :--- | :--- | :--- |
| `ANDROID_KEYSTORE_PASSWORD` | `storePassword=` line in `frontend/android/key.properties` | `Variable` · **Protected** · **Masked** · Uncheck *Expand variable reference* |
| `ANDROID_KEY_PASSWORD` | `keyPassword=` line in `frontend/android/key.properties` | `Variable` · **Protected** · **Masked** · Uncheck *Expand variable reference* |
| `ANDROID_KEY_ALIAS` | `keyAlias=` line in `frontend/android/key.properties` | `Variable` · **Protected** · **Masked** · Uncheck *Expand variable reference* |
| `ANDROID_KEYSTORE_BASE64` | Base64 of the `.jks` file in `storeFile=` (`key.properties`) | `Variable` · **Protected** · **Masked** · Uncheck *Expand variable reference* |
| `GOOGLE_SERVICES_JSON_BASE64` | Base64 of `frontend/android/app/google-services.json` | `Variable` · **Protected** · **Masked** · Uncheck *Expand variable reference* |
| `PLAY_STORE_JSON_KEY` | Full JSON text of the Google Play service account `.json` | `Variable` · **Protected** *(multiline JSON cannot be masked in GitLab — this is normal)* · Uncheck *Expand variable reference* |

> **Critical GitLab Checklist:**
> 1. **Uncheck "Expand variable reference"** on all 6 variables so any `$` characters inside passwords are not altered by GitLab.
> 2. Go to **Project → Settings → Repository → Protected tags** and add **`v*`** so version tag pipelines (e.g. `v2.0.2`) can read your Protected variables.

#### Generate Base64 Values on Windows (PowerShell)
Run these commands locally from `f:\emp\ems-full-stack` to copy each Base64 string straight to your clipboard (nothing is printed to screen or saved to git):

```powershell
# 1. Copy upload keystore (.jks) as Base64 -> paste into ANDROID_KEYSTORE_BASE64
#    (Adjust the path to match storeFile= in your frontend\android\key.properties)
[Convert]::ToBase64String([IO.File]::ReadAllBytes("frontend\android\app\upload-keystore.jks")) | Set-Clipboard

# 2. Copy Firebase google-services.json as Base64 -> paste into GOOGLE_SERVICES_JSON_BASE64
[Convert]::ToBase64String([IO.File]::ReadAllBytes("frontend\android\app\google-services.json")) | Set-Clipboard
```

---

## 4. Repository Files Reference

When you are ready to enable this pipeline in the repository, the following files are added/updated:

### 4.1 `frontend/android/Gemfile`
```ruby
source "https://rubygems.org"

gem "fastlane"
```

### 4.2 `frontend/android/fastlane/Appfile`
```ruby
package_name("omwaytechnologies.com")
```

### 4.3 `frontend/android/fastlane/metadata/android/en-US/changelogs/default.txt`
```text
Bug fixes, attendance overtime policy improvements, and performance enhancements.
```

### 4.4 `frontend/android/fastlane/Fastfile`
```ruby
default_platform(:android)

platform :android do
  PACKAGE_NAME = "omwaytechnologies.com"
  AAB_PATH = File.expand_path("../../build/app/outputs/bundle/release/app-release.aab", __dir__)
  PUBSPEC_PATH = File.expand_path("../../pubspec.yaml", __dir__)
  NEXT_CODE_FILE = File.expand_path("../.next_version_code", __dir__)

  desc "Resolve next available Play Console versionCode (max across all tracks + 1)"
  lane :next_version_code do
    tracks = %w[internal alpha beta production]
    codes = []
    tracks.each do |track|
      begin
        track_codes = google_play_track_version_codes(
          package_name: PACKAGE_NAME,
          track: track,
          json_key_data: ENV["PLAY_STORE_JSON_KEY"]
        )
        codes.concat(track_codes) if track_codes
      rescue => e
        UI.message("Track '#{track}' skipped: #{e.message}")
      end
    end

    pubspec = File.read(PUBSPEC_PATH)
    local_code = pubspec[/^version:\s*[^+\s]+\+(\d+)/, 1].to_i
    next_code = ([local_code] + codes).max + 1
    File.write(NEXT_CODE_FILE, next_code.to_s)
    UI.success("Resolved next Android versionCode: #{next_code}")
  end

  desc "Upload signed AAB to Google Play Internal Testing (completed)"
  lane :internal do
    upload_to_play_store(
      package_name: PACKAGE_NAME,
      track: "internal",
      release_status: "completed",
      aab: AAB_PATH,
      json_key_data: ENV["PLAY_STORE_JSON_KEY"],
      skip_upload_metadata: true,
      skip_upload_images: true,
      skip_upload_screenshots: true,
      skip_upload_changelogs: false
    )
  end

  desc "Promote verified Internal Testing release to Production (draft)"
  lane :promote_to_production do
    upload_to_play_store(
      package_name: PACKAGE_NAME,
      track: "internal",
      track_promote_to: "production",
      track_promote_release_status: "draft",
      json_key_data: ENV["PLAY_STORE_JSON_KEY"],
      skip_upload_aab: true,
      skip_upload_apk: true,
      skip_upload_metadata: true,
      skip_upload_images: true,
      skip_upload_screenshots: true,
      skip_upload_changelogs: false
    )
  end

  desc "Upload fresh signed AAB directly to Google Play Production (draft)"
  lane :production do
    upload_to_play_store(
      package_name: PACKAGE_NAME,
      track: "production",
      release_status: "draft",
      aab: AAB_PATH,
      json_key_data: ENV["PLAY_STORE_JSON_KEY"],
      skip_upload_metadata: true,
      skip_upload_images: true,
      skip_upload_screenshots: true,
      skip_upload_changelogs: false
    )
  end
end
```

### 4.5 GitLab CI Jobs (`.gitlab-ci.yml`)

Add tag support to `workflow:rules`:
```yaml
workflow:
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
    - if: $CI_COMMIT_BRANCH == "master"
    - if: $CI_COMMIT_TAG =~ /^v\d+\.\d+\.\d+$/
    - when: never
```

Add the Android release template and 3 manual jobs:
```yaml
.android_release_base:
  stage: deploy
  tags:
    - omway-internal
  resource_group: android-build
  interruptible: false
  variables:
    JAVA_HOME: "/usr/lib/jvm/java-17-openjdk-amd64"
    ANDROID_SDK_ROOT: "/opt/android-sdk"
    FLUTTER_ROOT: "/opt/flutter"
    GRADLE_USER_HOME: "$CI_PROJECT_DIR/.ci-gradle"
  rules:
    - if: $CI_COMMIT_BRANCH == "master"
      when: manual
      allow_failure: true
    - if: $CI_COMMIT_TAG =~ /^v\d+\.\d+\.\d+$/
      when: manual
      allow_failure: true
  before_script:
    - export PATH="$FLUTTER_ROOT/bin:$ANDROID_SDK_ROOT/platform-tools:$PATH"
    # Pre-flight disk safety guard (minimum 6 GB free)
    - |
      FREE_KB=$(df -Pk "$CI_PROJECT_DIR" | awk 'NR==2 {print $4}')
      FREE_GB=$((FREE_KB / 1024 / 1024))
      echo "Free disk space: ${FREE_GB} GB"
      if [ "$FREE_GB" -lt 6 ]; then
        echo "ABORTING: Less than 6 GB free disk on omway-internal — protecting production." >&2
        exit 1
      fi
    # Cap Gradle RAM & disable background daemon (overrides local -Xmx8G)
    - mkdir -p "$GRADLE_USER_HOME"
    - |
      cat <<EOF > "$GRADLE_USER_HOME/gradle.properties"
      org.gradle.jvmargs=-Xmx2G -XX:MaxMetaspaceSize=1G -XX:ReservedCodeCacheSize=256m
      org.gradle.daemon=false
      org.gradle.workers.max=2
      EOF
    # Ephemeral secrets (shredded in after_script)
    - printf '%s' "$ANDROID_KEYSTORE_BASE64" | base64 -d > frontend/android/app/upload-keystore.jks
    - printf '%s' "$GOOGLE_SERVICES_JSON_BASE64" | base64 -d > frontend/android/app/google-services.json
    - |
      cat <<EOF > frontend/android/key.properties
      storePassword=$ANDROID_KEYSTORE_PASSWORD
      keyPassword=$ANDROID_KEY_PASSWORD
      keyAlias=$ANDROID_KEY_ALIAS
      storeFile=upload-keystore.jks
      EOF
    - chmod 600 frontend/android/app/upload-keystore.jks frontend/android/key.properties
  after_script:
    - rm -f frontend/android/app/upload-keystore.jks
    - rm -f frontend/android/key.properties
    - rm -f frontend/android/app/google-services.json
    - rm -f frontend/android/.next_version_code
    - rm -rf frontend/build/app "$CI_PROJECT_DIR/.ci-gradle"

release:android:internal:
  extends: .android_release_base
  script:
    - cd frontend/android
    - bundle config set --local path 'vendor/bundle'
    - bundle install --quiet
    - bundle exec fastlane next_version_code
    - BUILD_NUM=$(cat .next_version_code)
    - |
      if [ -n "$CI_COMMIT_TAG" ]; then
        BUILD_NAME="${CI_COMMIT_TAG#v}"
      else
        BUILD_NAME=$(awk '/^version:/{split($2,a,"+"); print a[1]}' ../pubspec.yaml)
      fi
      echo "Building Android AAB v${BUILD_NAME}+${BUILD_NUM}"
    - cd ..
    - nice -n 10 flutter pub get
    - nice -n 10 flutter build appbundle --release
        --dart-define=API_BASE_URL=https://ems.omwaytechnologies.com
        --build-name="$BUILD_NAME"
        --build-number="$BUILD_NUM"
    - cd android
    - bundle exec fastlane internal

promote:android:production:
  stage: deploy
  tags:
    - omway-internal
  resource_group: android-build
  interruptible: false
  rules:
    - if: $CI_COMMIT_BRANCH == "master"
      when: manual
      allow_failure: true
    - if: $CI_COMMIT_TAG =~ /^v\d+\.\d+\.\d+$/
      when: manual
      allow_failure: true
  script:
    - cd frontend/android
    - bundle config set --local path 'vendor/bundle'
    - bundle install --quiet
    - bundle exec fastlane promote_to_production

release:android:production:
  extends: .android_release_base
  script:
    - cd frontend/android
    - bundle config set --local path 'vendor/bundle'
    - bundle install --quiet
    - bundle exec fastlane next_version_code
    - BUILD_NUM=$(cat .next_version_code)
    - |
      if [ -n "$CI_COMMIT_TAG" ]; then
        BUILD_NAME="${CI_COMMIT_TAG#v}"
      else
        BUILD_NAME=$(awk '/^version:/{split($2,a,"+"); print a[1]}' ../pubspec.yaml)
      fi
      echo "Building Android AAB v${BUILD_NAME}+${BUILD_NUM}"
    - cd ..
    - nice -n 10 flutter pub get
    - nice -n 10 flutter build appbundle --release
        --dart-define=API_BASE_URL=https://ems.omwaytechnologies.com
        --build-name="$BUILD_NAME"
        --build-number="$BUILD_NUM"
    - cd android
    - bundle exec fastlane production
```

---

## 5. Day-to-Day Release Workflow

### Standard Release (Recommended: Internal → Production)
1. *(Optional)* Update release notes in `frontend/android/fastlane/metadata/android/en-US/changelogs/default.txt`.
2. Push your changes to `master`, or push a version tag:
   ```bash
   git tag v2.0.2
   git push gitlab v2.0.2
   ```
3. Open **GitLab → Build → Pipelines** → click **▶ (Play)** on **`release:android:internal`**.
4. Wait ~4–6 minutes → internal testers automatically receive the update on Google Play.
5. Verify login, check-in/out, and notifications on a real Android device.
6. Back in the same GitLab pipeline, click **▶ (Play)** on **`promote:android:production`** (~10 seconds, no rebuild).
7. Open **Google Play Console → Production → Draft release** → review the changelog and click **Send changes to Google for review**.

---

## 6. Troubleshooting

| Symptom | Cause | Fix |
| :--- | :--- | :--- |
| `ABORTING: Less than 6 GB free disk` | Low disk space on `omway-internal` | Free old backups/logs on server before retrying |
| `The caller does not have permission` (403) | Play Console service account invite pending or missing track permission | Re-check Play Console → **Users and permissions** for the service account (note: new API permissions can take up to 24h after first grant, or trigger immediately by saving a dummy change in Play Console) |
| `Version code X has already been used` | `next_version_code` could not read a draft track | Bump `version: x.y.z+N` in `frontend/pubspec.yaml` above the highest draft code |
| `Java heap space` / OOM during Gradle build | Server RAM + swap below 4 GB | Ask DevOps to add a 4 GB swapfile on `omway-internal` or move Android jobs to a separate runner / GitHub Actions |
| `File google-services.json is missing` | `GOOGLE_SERVICES_JSON_BASE64` variable empty or unprotected on non-protected tag | Ensure tag pattern `v*` is protected in GitLab → **Settings → Repository → Protected tags** (otherwise Protected CI variables are hidden on tag pipelines!) |

> **Important GitLab Rule for Protected Variables:** If you mark your 6 CI/CD variables as **Protected**, make sure `v*` is added under **GitLab → Settings → Repository → Protected tags**, otherwise GitLab will not inject those secrets on `v2.0.2` tag pipelines!

---

## 7. Zero-DevOps Fallback: GitHub Actions

If DevOps cannot install Flutter/Android SDK on `omway-internal` (or if the server lacks disk/RAM), the **exact same** `frontend/android/Gemfile`, `Appfile`, `Fastfile`, and `changelogs/default.txt` work unchanged on **GitHub Actions** (`ubuntu-latest`, 7 GB RAM free) by placing the 6 secrets in GitHub → **Settings → Secrets and variables → Actions** and adding `.github/workflows/android-release.yml`.
