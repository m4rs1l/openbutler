#!/bin/sh
# OpenButler installer for Linux: the daemon, the CLI and the executor
# together. macOS install sets are not published yet; the signed release
# manifest is the only source of install assets, and a platform with no
# manifest target refuses here instead of guessing a download.
#
#   curl -fsSL https://raw.githubusercontent.com/m4rs1l/openbutler/main/install.sh | sh -s -- [options]
#
# Options:
#   --version <YYYY.M.D> install a specific umbrella release (default: the latest)
#   --prefix <dir>       install under this directory (default: ~/.openbutler)
#   --no-modify-path     leave the shell profiles alone
#   --quiet              no progress bar, no decoration
#   --native             force the OS-native sandbox shape (default: auto)
#   --docker             force the docker shape (default: auto)
#
# The boundary shape is chosen automatically (docker when the engine is
# running, otherwise the platform's native sandbox, otherwise the
# approval gate) and recorded once in <data-dir>/install-shape; the
# daemon never re-probes at call time. The flags only override the
# choice for advanced installs.
#
# The archive carries the daemon, the CLI, the bundled sidecar and the
# Node runtime it runs on; all of it lands beside the binaries, which is
# where the daemon looks for them. Component installs (daemon alone, or a
# chosen version of either) stay available from each component's own
# repository.

set -eu

APP="openbutlerd"
CLI="openbutler"
EXECUTOR="openbutler-executor"
REPO="${OPENBUTLER_REPO:-m4rs1l/openbutler}"
ROOT="${OPENBUTLER_INSTALL_DIR:-$HOME/.openbutler}"
BIN="$ROOT/bin"
MARKER="$ROOT/.installed-openbutler"
DATA_DIR="${OPENBUTLER_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/openbutlerd}"

# Release signing keys (public halves; the seed lives only in CI secrets).
# The manifest signature is verified before anything else is trusted.
RELEASE_PUBKEY_HEX="8677b28ce61bcb62910b0551f2af41d10d9882b24d8371cd5605cc36ada9b1aa"
RELEASE_KEY_ID="release-2026-a"

quiet=""
modify_path="yes"
requested_version=""
forced_shape=""

say() { [ -n "$quiet" ] || printf '%s\n' "$*"; }
die() { printf 'Error: %s\n' "$*" >&2; exit 1; }

# Install lock: two installers racing on one prefix serialize here;
# the loser re-probes after acquiring and skips work already done.
LOCK="$ROOT/.install-lock"
mkdir -p "$ROOT"
lock_tries=0
until mkdir "$LOCK" 2>/dev/null; do
  lock_tries=$((lock_tries + 1))
  [ "$lock_tries" -gt 60 ] && die "another installer is running (lock $LOCK); try again in a moment."
  sleep 1
done
trap 'rmdir "$LOCK" 2>/dev/null || true' EXIT

usage() {
  cat <<'EOF'
Usage: install.sh [--version <YYYY.M.D>] [--prefix <dir>] [--no-modify-path] [--quiet]
                  [--native | --docker]

Installs OpenButler — the daemon, the CLI and the executor — from this repository's
releases. The boundary shape (docker / native sandbox / approval gate) is
detected automatically; --native and --docker only override that choice.
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --version)
      [ $# -ge 2 ] || die "--version needs a value, e.g. --version 2026.12.9."
      requested_version="$2"
      shift 2
      ;;
    --prefix)
      [ $# -ge 2 ] || die "--prefix needs a directory."
      ROOT="$2"
      BIN="$ROOT/bin"
      MARKER="$ROOT/.installed-openbutler"
      shift 2
      ;;
    --no-modify-path)
      modify_path="no"
      shift
      ;;
    --quiet)
      quiet="yes"
      shift
      ;;
    --native)
      [ -z "$forced_shape" ] || die "--native and --docker are mutually exclusive."
      forced_shape="native"
      shift
      ;;
    --docker)
      [ -z "$forced_shape" ] || die "--native and --docker are mutually exclusive."
      forced_shape="docker"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "unknown option: $1 (see --help)."
      ;;
  esac
done

case "$(uname -s)" in
  Linux) os_name="linux" ;;
  Darwin) die "macOS install sets are not published yet (the release manifest carries linux-amd64, linux-arm64 and windows-amd64 only)." ;;
  *) die "unsupported system: $(uname -s). This installer covers Linux." ;;
esac

case "$(uname -m)" in
  x86_64|amd64) asset_arch="$os_name-amd64" ;;
  aarch64|arm64) asset_arch="$os_name-arm64" ;;
  *) die "unsupported architecture: $(uname -m)." ;;
esac

command -v curl >/dev/null 2>&1 || die "curl is required."
command -v tar >/dev/null 2>&1 || die "tar is required."
command -v python3 >/dev/null 2>&1 || die "python3 is required (reads the signed release manifest)."
command -v openssl >/dev/null 2>&1 || die "openssl is required (verifies the release manifest signature)."

api="https://api.github.com/repos/$REPO"
if [ -n "$requested_version" ]; then
  version="${requested_version#v}"
else
  version="$(curl -fsSL "$api/releases/latest" | sed -n 's/.*"tag_name": *"v\([^"]*\)".*/\1/p' | head -1)"
  [ -n "$version" ] || die "could not read the latest release of $REPO."
fi

asset="$CLI-$version-$asset_arch.tar.gz"

if [ -f "$MARKER" ] && [ -x "$BIN/$APP" ] && [ -x "$BIN/$CLI" ] && [ -x "$BIN/$EXECUTOR" ] && [ -f "$BIN/sidecar/dist/entry.js" ]; then
  installed="$(sed -n 's/^version=//p' "$MARKER" | head -1)"
  if [ "$installed" = "$version" ]; then
    say "openbutler $version is already installed at $BIN/$APP; nothing to do."
    exit 0
  fi
fi

bar() {
  filled=$(( $1 * 20 / 100 ))
  i=0
  while [ "$i" -lt "$filled" ]; do printf '='; i=$((i + 1)); done
  while [ "$i" -lt 20 ]; do printf '-'; i=$((i + 1)); done
}

# One line, updated in place, the way the legacy installer drew it.
progress() {
  [ -n "$quiet" ] && return 0
  [ ! -t 1 ] && return 0
  printf '\r[%s] %3d%% %s' "$(bar "$1")" "$1" "$2"
}

download() { # url, output
  if [ -n "$quiet" ] || [ ! -t 1 ]; then
    curl -fsSL -o "$2" "$1" || die "download failed: $1"
    return 0
  fi
  total="$(curl -fsSIL "$1" 2>/dev/null | tr -d '\r' | awk 'tolower($1) == "content-length:" { value = $2 } END { print value }')"
  curl -fsSL -o "$2" "$1" &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    # The file appears only once curl opens it; reading before that is a
    # shell redirection error (`cannot open`), not wc's, so the guard has
    # to run first. The fallback still covers a wc failure on a real file.
    size=0
    [ -f "$2" ] && size="$(wc -c < "$2" 2>/dev/null || printf '0')"
    percent=0
    if [ -n "$total" ] && [ "$total" -gt 0 ] 2>/dev/null; then
      percent=$((size * 100 / total))
      [ "$percent" -gt 99 ] && percent=99
    fi
    progress "$percent" "downloading $(basename "$1")"
    sleep 0.2
  done
  wait "$pid" || die "download failed: $1"
  progress 100 "downloading $(basename "$1")"
  [ -n "$quiet" ] || [ ! -t 1 ] || printf '\n'
}

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"; rmdir "$LOCK" 2>/dev/null || true' EXIT INT TERM

if command -v pgrep >/dev/null 2>&1 && pgrep -f "^$BIN/$APP( |$)" >/dev/null 2>&1; then
  die "$APP is running from this prefix; stop it first, then run this installer again."
fi
if command -v pgrep >/dev/null 2>&1 && pgrep -f "^$BIN/$EXECUTOR( |$)" >/dev/null 2>&1; then
  die "$EXECUTOR is running from this prefix; stop it first (openbutler executor stop), then run this installer again."
fi

base="https://github.com/$REPO/releases/download/v$version"
download "$base/release-manifest.json" "$tmp/release-manifest.json"
download "$base/release-manifest.sig" "$tmp/release-manifest.sig"

# Trust first: verify the detached Ed25519 signature over the exact manifest
# bytes with the pinned public key, before parsing or downloading anything.
python3 -c 'import sys,binascii; key=binascii.unhexlify(sys.argv[1]); open(sys.argv[2],"wb").write(b"\x30\x2a\x30\x05\x06\x03\x2b\x65\x70\x03\x21\x00"+key); open(sys.argv[3],"wb").write(binascii.unhexlify(open(sys.argv[4]).read().strip()))' \
  "$RELEASE_PUBKEY_HEX" "$tmp/pub.der" "$tmp/sig.raw" "$tmp/release-manifest.sig" \
  || die "could not decode the release signature."
openssl pkeyutl -verify -pubin -inkey "$tmp/pub.der" -keyform DER -rawin \
  -in "$tmp/release-manifest.json" -sigfile "$tmp/sig.raw" >/dev/null 2>&1 \
  || die "release manifest signature verification failed ($RELEASE_KEY_ID); refusing to install."

selection="$(python3 -c 'import json,sys; m=json.load(open(sys.argv[1])); t=m["targets"].get(sys.argv[2]); sys.exit("no install set published for "+sys.argv[2]+" (published: "+", ".join(sorted(m["targets"]))+")") if t is None else print("\t".join([t["install"]["url"], t["install"]["sha256"], str(t["install"]["size"]), t["install"]["entry"]]))' "$tmp/release-manifest.json" "$asset_arch")" \
  || die "no install set published for $asset_arch in release $version."
asset_url="$(printf '%s' "$selection" | cut -f1)"
expected="$(printf '%s' "$selection" | cut -f2)"
expected_size="$(printf '%s' "$selection" | cut -f3)"
asset="$(basename "$asset_url")"
download "$asset_url" "$tmp/$asset"

actual_size="$(wc -c < "$tmp/$asset" | tr -d ' ')"
[ "$actual_size" = "$expected_size" ] || die "size mismatch for $asset (manifest declares $expected_size bytes, got $actual_size)."
if command -v sha256sum >/dev/null 2>&1; then
  actual="$(sha256sum "$tmp/$asset" | awk '{print $1}')"
else
  actual="$(shasum -a 256 "$tmp/$asset" | awk '{print $1}')"
fi
[ "$actual" = "$expected" ] || die "checksum mismatch for $asset (expected $expected, got $actual)."

progress 100 "installing"
[ -n "$quiet" ] || [ ! -t 1 ] || printf '\n'

mkdir -p "$BIN"
stage="$tmp/$CLI-$version-$asset_arch"
tar -xzf "$tmp/$asset" -C "$tmp"
[ -d "$stage" ] || die "the archive did not contain $CLI-$version-$asset_arch."

install -m 0755 "$stage/$APP" "$BIN/$APP"
install -m 0755 "$stage/$CLI" "$BIN/$CLI"
# Executor provisioning (packaging spec section 3): install when
# absent or older than the bundle, keep when equal or newer — an
# installer never downgrades the machine's executor.
staged_executor_version="$("$stage/$EXECUTOR" --version 2>/dev/null | awk '{print $NF}')"
install_executor=yes
if [ -x "$BIN/$EXECUTOR" ]; then
  installed_executor_version="$("$BIN/$EXECUTOR" --version 2>/dev/null | awk '{print $NF}')"
  if [ -n "$installed_executor_version" ] && [ -n "$staged_executor_version" ]; then
    installed_num="$(printf '%s' "$installed_executor_version" | awk -F. '{printf "%03d%03d%03d", $1, $2, $3}')"
    staged_num="$(printf '%s' "$staged_executor_version" | awk -F. '{printf "%03d%03d%03d", $1, $2, $3}')"
    if [ "$installed_num" -ge "$staged_num" ]; then
      install_executor=no
      say "keeping installed executor $installed_executor_version (bundle has $staged_executor_version)"
    fi
  fi
fi
if [ "$install_executor" = yes ]; then
  install -m 0755 "$stage/$EXECUTOR" "$BIN/.openbutler-executor.new"
  mv -f "$BIN/.openbutler-executor.new" "$BIN/$EXECUTOR"
fi
rm -rf "$BIN/sidecar" "$BIN/node"
cp -R "$stage/sidecar" "$BIN/sidecar"
cp -R "$stage/node" "$BIN/node"

# The umbrella version is a date, the binaries carry their component
# versions, so the check is that both run and identify themselves —
# not that they match this installer's version.
reported_daemon="$("$BIN/$APP" --version 2>/dev/null || true)"
case "$reported_daemon" in
  *"$APP"*) ;;
  *) die "the installed daemon does not run (it said: ${reported_daemon:-nothing})." ;;
esac
reported_cli="$("$BIN/$CLI" --version 2>/dev/null || true)"
case "$reported_cli" in
  *"$CLI"*) ;;
  *) die "the installed CLI does not run (it said: ${reported_cli:-nothing})." ;;
esac
reported_executor="$("$BIN/$EXECUTOR" --version 2>/dev/null || true)"
case "$reported_executor" in
  *"$EXECUTOR"*) ;;
  *) die "the installed executor does not run (it said: ${reported_executor:-nothing})." ;;
esac

{
  printf 'version=%s\n' "$version"
  printf 'asset=%s\n' "$asset_arch"
  printf 'installed_at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
} > "$MARKER"

# install.json is the updater's record of what this prefix runs: product
# version, exact component versions and the target, straight from the
# verified manifest.
python3 -c 'import json,sys; m=json.load(open(sys.argv[1])); json.dump({"product_version": m["version"], "components": m["components"], "target": sys.argv[2], "prefix": sys.argv[3]}, open(sys.argv[4], "w"), indent=2, sort_keys=True); open(sys.argv[4], "a").write("\n")' \
  "$tmp/release-manifest.json" "$asset_arch" "$ROOT" "$ROOT/install.json" \
  || die "could not write install.json."

if [ "$modify_path" = "yes" ]; then
  line="export PATH=\"$BIN:\$PATH\"  # openbutler"
  found=""
  for profile in "$HOME/.profile" "$HOME/.bashrc" "$HOME/.zshrc"; do
    [ -f "$profile" ] || continue
    found="yes"
    grep -Fq "# openbutler" "$profile" 2>/dev/null && continue
    printf '\n%s\n' "$line" >> "$profile"
    say "PATH updated in $profile."
  done
  if [ -z "$found" ]; then
    printf '%s\n' "$line" > "$HOME/.profile"
    say "PATH written to $HOME/.profile (no shell profile existed)."
  fi
  # fish speaks its own syntax: the line lands in config.fish only when that
  # file already exists, and it carries the same comment the uninstaller
  # strips by.
  fish_config="$HOME/.config/fish/config.fish"
  if [ -f "$fish_config" ] && ! grep -Fq "# openbutler" "$fish_config" 2>/dev/null; then
    printf '\nset -gx PATH "%s" $PATH  # openbutler\n' "$BIN" >> "$fish_config"
    say "PATH updated in $fish_config."
  fi
fi

say "openbutler $version installed: $BIN/$APP, $BIN/$CLI and $BIN/$EXECUTOR"

# The boundary shape, decided once here and never re-probed at call
# time: docker when the engine answers, else the platform's native
# sandbox, else the approval gate. The flags only override.
if [ -z "$forced_shape" ]; then
  if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    shape="docker"
  elif command -v bwrap >/dev/null 2>&1 || [ -x /usr/bin/sandbox-exec ]; then
    shape="native"
  else
    shape="approval"
  fi
else
  shape="$forced_shape"
  if [ "$shape" = "docker" ] && ! command -v docker >/dev/null 2>&1; then
    die "--docker needs docker on this machine (not found on PATH)."
  fi
fi
mkdir -p "$DATA_DIR"
printf '%s\n' "$shape" > "$DATA_DIR/install-shape"
case "$shape" in
  docker) say "Boundary: docker (account sandboxes run as containers)." ;;
  native) say "Boundary: OS-native sandbox." ;;
  approval) say "Boundary: approval gate (no sandbox on this machine)." ;;
esac

say "Use it right now with: $BIN/$CLI"
if [ "$modify_path" = "yes" ]; then
  say "Open a new terminal (or source your profile) so openbutler is on PATH."
fi
# Registration and first start come from the binary itself: --enable
# writes the sign-in entry; the serve starts now only when this
# machine already signed in (login starts it otherwise).
if ! "$BIN/$EXECUTOR" --enable; then
  die "the executor could not register its sign-in entry."
fi
say "executor registered to start at sign-in."
if [ -f "$DATA_DIR/credential.json" ]; then
  OPENBUTLER_DATA_DIR="$DATA_DIR" nohup "$BIN/$EXECUTOR" >/dev/null 2>&1 &
  say "executor started (it also starts at sign-in)."
fi

say "The CLI is included; create this machine's account with: openbutler user add <username>"
say "No connect is needed on this machine: local commands reach the daemon over its pipe."
