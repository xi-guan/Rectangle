set shell := ["bash", "-euo", "pipefail", "-c"]

app_name := "Rectangle"
app := "/Applications" / app_name + ".app"
derived := "build/DerivedData"
bundle := derived / "Build/Products/Release" / app_name + ".app"
archive_dir := env("XDG_DATA_HOME", home_directory() / ".local/share") / "rectangle-builds"

_default:
    @just --list --unsorted --list-heading '' --list-prefix='- '

# sync fork with upstream, then rebase local changes (pass a sha to stop there)
pull sha="":
    #!/usr/bin/env bash
    set -euo pipefail
    if [[ -n "{{ sha }}" ]]; then
        git fetch upstream
        target=$(git rev-parse --verify "{{ sha }}^{commit}")
        echo "→ rebasing onto $target"
        git rebase --autostash "$target"
    else
        echo "→ syncing fork with upstream"
        gh repo sync xi-guan/Rectangle
        echo "→ pulling from origin with rebase"
        git pull --rebase --autostash origin main
    fi
    echo "✓ pull complete"

# resolve Swift packages (Sparkle, MASShortcut) into build/
setup:
    xcodebuild -resolvePackageDependencies -project Rectangle.xcodeproj -scheme Rectangle -derivedDataPath "{{ derived }}" -onlyUsePackageVersionsFromResolvedFile

# build Rectangle.app (Release) signed with your Apple Development cert, archive the old one, install to /Applications
install: _build
    #!/usr/bin/env bash
    set -euo pipefail
    just _quit
    just _archive
    echo "→ installing {{ app }}"
    ditto "{{ bundle }}" "{{ app }}"
    open "{{ app }}"
    echo "✓ installed and launched {{ app }}"

# wipe build/, resolve packages again, then install
reinstall:
    #!/usr/bin/env bash
    set -euo pipefail
    if [[ -d build ]]; then
        read -r -p "Delete build/ ($(du -sh build | cut -f1)) and rebuild from scratch? [y/N] " ans
        [[ "$ans" =~ ^[yY]$ ]] || exit 0
        rm -rf build
        echo "✓ removed build/"
    fi
    just setup
    just install

# pick an archived version with fzf and put it back in /Applications
rollback:
    #!/usr/bin/env bash
    set -euo pipefail
    command -v fzf >/dev/null || { echo "fzf required: brew install fzf"; exit 1; }
    shopt -s nullglob
    versions=("{{ archive_dir }}"/*/)
    [[ ${#versions[@]} -gt 0 ]] || { echo "No archived versions in {{ archive_dir }}"; exit 1; }
    pick=$(ls -1t "{{ archive_dir }}" | fzf --header="restore which version?")
    src="{{ archive_dir }}/$pick/{{ app_name }}.app"
    [[ -d "$src" ]] || { echo "✗ $src not found"; exit 1; }
    just _quit
    just _archive
    mv "$src" "{{ app }}"
    rmdir "{{ archive_dir }}/$pick"
    open "{{ app }}"
    echo "✓ rolled back to $pick"

# remove build/ (DerivedData and Swift packages); /Applications/Rectangle.app and archives are kept
uninstall:
    #!/usr/bin/env bash
    set -euo pipefail
    [[ -d build ]] || { echo "Nothing to remove."; exit 0; }
    read -r -p "Delete build/ ($(du -sh build | cut -f1))? [y/N] " ans
    [[ "$ans" =~ ^[yY]$ ]] || exit 0
    rm -rf build
    echo "✓ removed build/"

[private]
_build:
    #!/usr/bin/env bash
    set -euo pipefail
    hash=$(security find-identity -v -p codesigning | awk '/"Apple Development/ {print $2; exit}')
    [[ -n "$hash" ]] || { echo "✗ no valid Apple Development signing identity in the keychain"; exit 1; }
    team=$(security find-certificate -a -Z -p -c "Apple Development" | awk -v h="$hash" '/^SHA-1 hash:/ {keep = ($3 == h); next} keep' | openssl x509 -noout -subject -nameopt multiline | awk '/organizationalUnitName/ {print $3}')
    [[ -n "$team" ]] || { echo "✗ could not read the team ID from the signing certificate"; exit 1; }
    git diff --quiet HEAD || { echo "✗ uncommitted changes in tracked files; commit or stash them so the build matches a reviewed commit"; exit 1; }
    [[ -z "$(git status --porcelain --ignored -- Rectangle)" ]] || { echo "✗ untracked or ignored files in Rectangle/ would be compiled in; remove them so the build matches a reviewed commit"; exit 1; }
    ref=$(git describe --tags --always)
    log=$(mktemp); trap 'rm -f "$log"' EXIT
    run_quiet() {
        local label="$1"; shift
        echo "→ $label"
        "$@" >"$log" 2>&1 || { local rc=$?; echo "✗ $label failed:" >&2; cat "$log" >&2; exit $rc; }
    }
    run_quiet "building {{ app_name }}.app from $ref (Release, team $team)" \
        xcodebuild -project Rectangle.xcodeproj -scheme Rectangle -configuration Release -derivedDataPath "{{ derived }}" \
        -onlyUsePackageVersionsFromResolvedFile CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM="$team" \
        CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO build
    codesign --verify --deep --strict "{{ bundle }}"
    ents=$(codesign -d --entitlements - --xml "{{ bundle }}" 2>/dev/null)
    [[ "$ents" != *get-task-allow* ]] || { echo "✗ {{ app_name }}.app is signed with get-task-allow, so a debugger could attach and borrow its permissions"; exit 1; }
    echo "✓ built $(grep -m1 '^Authority=' < <(codesign -dvv "{{ bundle }}" 2>&1))"

[private]
_quit:
    #!/usr/bin/env bash
    set -euo pipefail
    pat="{{ app }}/Contents/MacOS/"
    pgrep -f "$pat" >/dev/null || exit 0
    echo "→ quitting running {{ app_name }}"
    pkill -f "$pat"
    for _ in {1..40}; do
        pgrep -f "$pat" >/dev/null || exit 0
        sleep 0.25
    done
    pkill -9 -f "$pat" || true

[private]
_archive:
    #!/usr/bin/env bash
    set -euo pipefail
    [[ -d "{{ app }}" ]] || exit 0
    ver=$(defaults read "{{ app }}/Contents/Info.plist" CFBundleShortVersionString)
    stamp=$(stat -f '%Sm' -t '%Y%m%d-%H%M%S' "{{ app }}")
    dest="{{ archive_dir }}/$ver-$stamp"
    mkdir -p "{{ archive_dir }}"
    mkdir "$dest"
    mv "{{ app }}" "$dest/"
    echo "→ archived previous $ver to $dest"
