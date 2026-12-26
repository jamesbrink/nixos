# TailRemote: a pure-C Wayland remote-desktop host viewed from any browser over
# Tailscale. Upstream only packages Arch and Debian, so this builds the release
# tag and points its hardcoded FHS paths at the store.
{
  lib,
  stdenv,
  fetchFromGitHub,
  cmake,
  ninja,
  makeWrapper,
  pkg-config,
  python3,
  wayland-scanner,
  cairo,
  curl,
  glib,
  libdrm,
  libei,
  libgbm,
  libnotify,
  libva,
  libxkbcommon,
  openssl,
  pam,
  pango,
  pipewire,
  systemd,
  tailscale,
  wayland,
  wayland-protocols,
  wl-clipboard,
  x264,
  xdg-utils,
}:
let
  # Opened with dlopen() by soname, so nothing links them and the linker cannot
  # record them. The NVIDIA encoder (libcuda, libnvidia-encode) has to match the
  # running kernel driver and comes from the host's driver directory instead.
  dlopenLibs = [
    cairo
    curl
    glib
    libgbm
    libva
    libxkbcommon
    pam
    pango
    wayland
    x264
  ];
in
stdenv.mkDerivation (finalAttrs: {
  pname = "tailremote";
  version = "2.5.0";

  src = fetchFromGitHub {
    owner = "LewisOrton";
    repo = "tailremote";
    tag = "v${finalAttrs.version}";
    hash = "sha256-O63jBkOluR5bMgNoctoIhd7hTOfI6joaW8dRnymzaWg=";
  };

  # Upstream lets anyone on the tailnet in; this adds TAILREMOTE_ALLOWED_LOGINS.
  patches = [ ./tailremote-allowed-logins.patch ];

  postPatch = ''
    # Only root-owned, non-writable paths are trusted for the Tailscale CLI, up
    # to /. /nix/store is group-writable by nixbld (its contents are immutable),
    # so the walk stops there.
    # nixpkgs' `tailscale` is a symlink to the multi-call `tailscaled`, so it
    # must be run by that name rather than by its resolved path.
    substituteInPlace linux/src/tr_tailscale.c \
      --replace-fail '"/usr/bin/tailscale",' '"${lib.getExe' tailscale "tailscale"}",' \
      --replace-fail '    for (;;) {
            struct stat st;' '    for (;;) {
            if (strcmp(dir, "/nix/store") == 0) return true;
            struct stat st;' \
      --replace-fail 'snprintf(out, cap, "%s", resolved)' 'snprintf(out, cap, "%s", cand)'

    substituteInPlace linux/src/main.c \
      --replace-fail '"/usr/share/tailremote/web"' "\"$out/share/tailremote/web\""

    substituteInPlace linux/src/panel/tr_panel_state.c \
      --replace-fail '/usr/bin/tailremote' "$out/bin/tailremote"

    # Remote unlock authenticates against a distro-wide PAM stack that NixOS
    # does not have; the NixOS module declares a "tailremote" service.
    substituteInPlace linux/src/host/tr_host_lock.c \
      --replace-fail '/etc/pam.d/system-auth' '/etc/pam.d/tailremote' \
      --replace-fail '"system-auth"' '"tailremote"'

    substituteInPlace linux/packaging/tailremote.desktop \
      --replace-fail '/usr/bin/tailremote' 'tailremote'
  '';

  nativeBuildInputs = [
    cmake
    makeWrapper
    ninja
    pkg-config
    python3
    wayland-scanner
  ];

  buildInputs = [
    libdrm
    libei
    openssl
    pam
    pipewire
    systemd
    wayland
    wayland-protocols
  ];

  cmakeDir = "../linux";
  cmakeFlags = [
    (lib.cmakeFeature "TAILREMOTE_VERSION" finalAttrs.version)
    # Release builds put LTO objects in static archives, which plain ar cannot index.
    (lib.cmakeFeature "CMAKE_AR" (lib.getExe' stdenv.cc.cc "gcc-ar"))
    (lib.cmakeFeature "CMAKE_RANLIB" (lib.getExe' stdenv.cc.cc "gcc-ranlib"))
  ];

  doCheck = true;
  nativeCheckInputs = [
    curl
    wl-clipboard
  ];
  # These expect an FHS layout (/usr/bin/env, /usr/bin/curl), multicast, or a
  # /tmp owned by root or the caller, none of which the build sandbox has.
  disabledTests = [
    "test_cli_subcommands"
    "test_deb_packaging_contract"
    "test_mdns"
    "test_proc"
    "test_update_check"
    "test_wol"
  ];
  checkPhase = ''
    runHook preCheck
    export HOME="$(mktemp -d)"
    mkdir -p "$HOME/.config"
    LD_LIBRARY_PATH="${lib.makeLibraryPath dlopenLibs}" \
      ctest --output-on-failure --exclude-regex "^(${lib.concatStringsSep "|" finalAttrs.disabledTests})$"
    runHook postCheck
  '';

  # Upstream's CMake files have no install rules.
  installPhase = ''
    runHook preInstall

    install -Dm755 tailremote "$out/bin/tailremote"
    install -Dm644 ../linux/packaging/tailremote.desktop -t "$out/share/applications"
    install -Dm644 ../web/icon.svg "$out/share/icons/hicolor/scalable/apps/tailremote.svg"
    mkdir -p "$out/share/tailremote"
    cp -r ../web "$out/share/tailremote/web"

    runHook postInstall
  '';

  postFixup = ''
    patchelf --add-rpath "${lib.makeLibraryPath dlopenLibs}:/run/opengl-driver/lib" "$out/bin/tailremote"
    wrapProgram "$out/bin/tailremote" --suffix PATH : "${
      lib.makeBinPath [
        curl
        libnotify
        wl-clipboard
        xdg-utils
      ]
    }"
  '';

  meta = {
    description = "Low-latency remote desktop host for Wayland, viewed in a browser over Tailscale";
    homepage = "https://github.com/LewisOrton/tailremote";
    changelog = "https://github.com/LewisOrton/tailremote/blob/v${finalAttrs.version}/CHANGELOG.md";
    license = lib.licenses.agpl3Only;
    mainProgram = "tailremote";
    platforms = lib.platforms.linux;
  };
})
