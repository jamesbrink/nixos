#!/usr/bin/env bash
set -euo pipefail

# Parse arguments
HOST=""
BUILD_HOST=""

while [[ $# -gt 0 ]]; do
  case $1 in
    --build-host)
      BUILD_HOST="$2"
      shift 2
      ;;
    -h|--help)
      echo "Usage: deploy <hostname> [--build-host <build-hostname>]"
      echo ""
      echo "Arguments:"
      echo "  <hostname>                Target host to deploy to"
      echo "  --build-host <hostname>   Optional: Host to build on (for low-resource targets)"
      echo ""
      echo "Note: Local path inputs (path:/...) are automatically synced to remote hosts."
      echo ""
      echo "Available hosts:"
      find ./hosts -maxdepth 1 -mindepth 1 -type d | sort | sed 's|./hosts/||'
      exit 0
      ;;
    *)
      if [ -z "$HOST" ]; then
        HOST="$1"
      else
        echo "Error: Unknown argument '$1'"
        echo "Usage: deploy <hostname> [--build-host <build-hostname>]"
        exit 1
      fi
      shift
      ;;
  esac
done

if [ -z "$HOST" ]; then
  echo "Error: You must specify a hostname."
  echo "Usage: deploy <hostname> [--build-host <build-hostname>]"
  echo "Available hosts:"
  find ./hosts -maxdepth 1 -mindepth 1 -type d | sort | sed 's|./hosts/||'
  exit 1
fi

HOSTNAME=$(hostname | cut -d. -f1 | tr '[:upper:]' '[:lower:]')
SYSTEM=$(uname -s | tr '[:upper:]' '[:lower:]')
HOST_LOWER=$(echo "$HOST" | tr '[:upper:]' '[:lower:]')

# Auto-set build host for n100 nodes (low-RAM targets)
if [[ "$HOST_LOWER" == n100-* ]] && [ -z "$BUILD_HOST" ]; then
  BUILD_HOST="hal9000"
  echo "n100 host detected — using hal9000 as build host"
fi

# Function to detect and sync local path inputs
# Returns override arguments for nix build commands
sync_local_inputs() {
  local remote_user="$1"
  local remote_host="$2"
  local remote_tmp="$3"
  local overrides=""

  # Find inputs with absolute path URLs (path:/...)
  while IFS= read -r input_name; do
    # Get the path for this input
    local input_path
    input_path=$(grep -A2 "^[[:space:]]*${input_name}[[:space:]]*=" flake.nix | grep 'url = "path:' | sed 's/.*path:\([^"]*\)".*/\1/')

    # Skip empty, relative paths (./), or non-existent paths
    if [[ -z "$input_path" ]] || [[ "$input_path" == ./* ]]; then
      continue
    fi

    if [[ -d "$input_path" ]]; then
      local input_basename
      input_basename=$(basename "$input_path")
      local remote_input_path="$remote_tmp/local-inputs/$input_basename"

      echo "  Syncing local input '$input_name' from $input_path..." >&2
      ssh -n "$remote_user@$remote_host" "mkdir -p '$remote_tmp/local-inputs'"
      rsync -az --no-perms --executability --exclude '.git' "$input_path/" "$remote_user@$remote_host:$remote_input_path/"

      overrides+=" --override-input $input_name path:$remote_input_path"
    fi
  done < <(awk '/^[[:space:]]+[a-zA-Z][a-zA-Z0-9_-]*[[:space:]]*=[[:space:]]*\{/{name=$1; gsub(/[[:space:]={}]/,"",name)} /url = "path:\// && name{print name; name=""}' flake.nix)

  echo "$overrides"
}

# If build host is specified, use remote build strategy
if [ -n "$BUILD_HOST" ]; then
  echo "Building on $BUILD_HOST and deploying to $HOST..."

  # Copy flake to build host
  echo "Copying configuration to build host $BUILD_HOST..."
  rsync -avz --no-perms --executability --exclude '.git' --exclude '.direnv' --exclude '.gitignore' --exclude '.gitmodules' --exclude 'result' . root@"$BUILD_HOST":/tmp/nixos-config/

  # Build on the build host and copy closure to target
  echo "Building configuration on $BUILD_HOST..."
  ssh root@"$BUILD_HOST" "cd /tmp/nixos-config && NIXPKGS_ALLOW_UNFREE=1 nixos-rebuild build --flake .#$HOST --impure"

  # Get the system closure path
  SYSTEM_PATH=$(ssh root@"$BUILD_HOST" "readlink -f /tmp/nixos-config/result")

  # Copy closure to target host
  echo "Copying built system to $HOST..."
  ssh root@"$BUILD_HOST" "nix copy --to ssh://root@$HOST $SYSTEM_PATH"

  # Show package changes with nvd before activating
  echo ""
  echo "Package changes:"
  ssh root@"$HOST" "nvd diff /run/current-system $SYSTEM_PATH 2>/dev/null" || echo "  (nvd not available or no current system to compare)"
  echo ""

  # Activate on target host
  echo "Activating configuration on $HOST..."
  ssh root@"$HOST" "nix-env --profile /nix/var/nix/profiles/system --set $SYSTEM_PATH && $SYSTEM_PATH/bin/switch-to-configuration switch"

  echo "Deployment to $HOST complete!"
  exit 0
fi

echo "Deploying configuration to $HOST..."

# Always use rsync to ensure submodules are included
if [ "$HOSTNAME" = "$HOST_LOWER" ]; then
  echo "Deploying locally to $HOST..."
  # Even for local deployments, use rsync to ensure git submodules are included
  if [ "$SYSTEM" = "darwin" ]; then
    rm -rf /private/tmp/nixos-config
    mkdir -p /private/tmp/nixos-config
    rsync -avz --no-perms --executability --exclude '.git' --exclude '.direnv' --exclude '.gitignore' --exclude '.gitmodules' --exclude 'result' . /private/tmp/nixos-config/
    # macOS deployment - build first to show changes
    echo "Building configuration..."
    NIXPKGS_ALLOW_UNFREE=1 nix build /private/tmp/nixos-config#darwinConfigurations."$HOST".system --impure -o /private/tmp/nixos-config/result
    # Show package changes with nvd
    echo ""
    echo "Package changes:"
    nvd diff /run/current-system /private/tmp/nixos-config/result 2>/dev/null || echo "  (nvd not available or no current system to compare)"
    echo ""
    # Now switch
    echo "Activating configuration..."
    sudo NIXPKGS_ALLOW_UNFREE=1 nix run nix-darwin -- switch --flake /private/tmp/nixos-config#"$HOST" --impure --no-update-lock-file
  else
    rm -rf /tmp/nixos-config
    mkdir -p /tmp/nixos-config
    rsync -avz --no-perms --executability --exclude '.git' --exclude '.direnv' --exclude '.gitignore' --exclude '.gitmodules' --exclude 'result' . /tmp/nixos-config/

    # Special handling for hal9000 PixInsight package
    if [ "$HOST_LOWER" = "hal9000" ]; then
      echo "Checking for PixInsight tarball cache..."
      PIXINSIGHT_CACHE="/var/cache/pixinsight/PI-linux-x64-1.9.3-20250402-c.tar.xz"
      if [ -f "$PIXINSIGHT_CACHE" ]; then
        echo "Found PixInsight tarball in cache, adding to nix store with GC root..."
        STORE_PATH=$(sudo nix-store --add-fixed sha256 "$PIXINSIGHT_CACHE" 2>&1 | grep -v "warning:" || true)
        if [ -n "$STORE_PATH" ]; then
          # Create GC root to prevent garbage collection
          sudo mkdir -p /nix/var/nix/gcroots/pixinsight
          sudo ln -sf "$STORE_PATH" /nix/var/nix/gcroots/pixinsight/tarball || true
          echo "Created GC root to protect PixInsight from garbage collection"
        fi
      else
        echo "Warning: PixInsight tarball not found at $PIXINSIGHT_CACHE"
        echo "PixInsight package may fail to build. See docs/pixinsight-cache.md"
      fi
    fi

    # NixOS deployment - build first to show changes. See the remote branch
    # below for why --no-link matters (a ./result symlink changes the flake
    # source hash, so activation would evaluate a different closure).
    echo "Building configuration..."
    SYSTEM_PATH=$(sudo NIXPKGS_ALLOW_UNFREE=1 nix --extra-experimental-features 'nix-command flakes' build --print-out-paths --no-link "/tmp/nixos-config#nixosConfigurations.\"$HOST\".config.system.build.toplevel" --impure)
    # Show package changes with nvd
    echo ""
    echo "Package changes:"
    nvd diff /run/current-system "$SYSTEM_PATH" 2>/dev/null || echo "  (nvd not available or no current system to compare)"
    echo ""
    # Activate the closure we just built instead of re-evaluating the flake.
    echo "Activating configuration..."
    sudo nix-env --profile /nix/var/nix/profiles/system --set "$SYSTEM_PATH"
    sudo "$SYSTEM_PATH/bin/switch-to-configuration" switch
  fi
else
  echo "Deploying remotely to $HOST..."
  # Check if host is darwin or linux by checking flake configuration
  if nix eval --json .#darwinConfigurations."$HOST"._type 2>/dev/null >/dev/null; then
    # Darwin host - use regular user
    # Copy the flake to the remote darwin server and build there
    rsync -avz --no-perms --executability --exclude '.git' --exclude '.direnv' --exclude '.gitignore' --exclude '.gitmodules' --exclude 'result' . jamesbrink@"$HOST":/private/tmp/nixos-config/
    # Build first to show changes
    echo "Building configuration on $HOST..."
    ssh jamesbrink@"$HOST" "cd /private/tmp/nixos-config && NIXPKGS_ALLOW_UNFREE=1 nix build .#darwinConfigurations.$HOST.system --impure"
    # Show package changes with nvd
    echo ""
    echo "Package changes:"
    ssh jamesbrink@"$HOST" "nvd diff /run/current-system /private/tmp/nixos-config/result 2>/dev/null" || echo "  (nvd not available or no current system to compare)"
    echo ""
    # Now switch
    echo "Activating configuration on $HOST..."
    ssh jamesbrink@"$HOST" "sudo NIXPKGS_ALLOW_UNFREE=1 nix run nix-darwin -- switch --flake /private/tmp/nixos-config#$HOST --impure --no-update-lock-file"
  else
    # NixOS host - use root
    # Copy the flake to the remote NixOS server and build there
    rsync -avz --no-perms --executability --exclude '.git' --exclude '.direnv' --exclude '.gitignore' --exclude '.gitmodules' --exclude 'result' . root@"$HOST":/tmp/nixos-config/

    # Sync any local path inputs and get override arguments
    echo "Checking for local path inputs..."
    OVERRIDE_ARGS=$(sync_local_inputs "root" "$HOST" "/tmp/nixos-config")
    if [ -n "$OVERRIDE_ARGS" ]; then
      echo "Using overrides:$OVERRIDE_ARGS"
    fi

    # Special handling for hal9000 PixInsight package
    if [ "$HOST_LOWER" = "hal9000" ]; then
      echo "Checking for PixInsight tarball cache on hal9000..."
      ssh root@"$HOST" 'bash -s' << 'ENDSSH'
        PIXINSIGHT_CACHE="/var/cache/pixinsight/PI-linux-x64-1.9.3-20250402-c.tar.xz"
        if [ -f "$PIXINSIGHT_CACHE" ]; then
          echo "Found PixInsight tarball in cache, adding to nix store with GC root..."
          STORE_PATH=$(nix-store --add-fixed sha256 "$PIXINSIGHT_CACHE" 2>&1 | grep -v "warning:" || true)
          if [ -n "$STORE_PATH" ]; then
            # Create GC root to prevent garbage collection
            mkdir -p /nix/var/nix/gcroots/pixinsight
            ln -sf "$STORE_PATH" /nix/var/nix/gcroots/pixinsight/tarball || true
            echo "Created GC root to protect PixInsight from garbage collection"
          fi
        else
          echo "Warning: PixInsight tarball not found at $PIXINSIGHT_CACHE"
          echo "PixInsight package may fail to build. See docs/pixinsight-cache.md"
        fi
ENDSSH
    fi

    # Build first to show changes. --no-link is load-bearing: `nixos-rebuild
    # build` drops a ./result symlink into the flake directory, which becomes
    # part of the flake source copied to the store and changes its hash — the
    # activation step would then evaluate a *different* closure than the one
    # built and diffed here.
    echo "Building configuration on $HOST..."
    SYSTEM_PATH=$(ssh root@"$HOST" "cd /tmp/nixos-config && NIXPKGS_ALLOW_UNFREE=1 nix --extra-experimental-features 'nix-command flakes' build --print-out-paths --no-link '.#nixosConfigurations.\"$HOST\".config.system.build.toplevel'$OVERRIDE_ARGS --impure" | tail -n1)
    # Refuse to activate anything that isn't exactly one store path: remote
    # shell init can print to stdout, and a contaminated value would update the
    # system profile before failing the activation, leaving a split system.
    if [[ ! "$SYSTEM_PATH" =~ ^/nix/store/[a-z0-9]{32}-.+$ ]]; then
      echo "Error: build did not yield a single store path (got: '$SYSTEM_PATH')"
      exit 1
    fi
    # Show package changes with nvd
    echo ""
    echo "Package changes:"
    ssh root@"$HOST" "nvd diff /run/current-system '$SYSTEM_PATH' 2>/dev/null" || echo "  (nvd not available or no current system to compare)"
    echo ""
    # Activate the closure we just built instead of re-evaluating the flake,
    # which is what nixos-rebuild switch would do (~20s of duplicated work).
    # systemd-run mirrors nixos-rebuild: it detaches activation from the SSH
    # session so a dropped connection can't kill a half-finished switch.
    echo "Activating configuration on $HOST..."
    ssh root@"$HOST" "nix-env --profile /nix/var/nix/profiles/system --set '$SYSTEM_PATH' && systemd-run --collect --no-ask-password --pipe --quiet --service-type=exec --unit=nixos-rebuild-switch-to-configuration -E LOCALE_ARCHIVE '$SYSTEM_PATH/bin/switch-to-configuration' switch"
  fi
fi

echo "Deployment to $HOST complete!"
