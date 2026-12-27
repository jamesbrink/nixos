{
  config,
  pkgs,
  lib,
  inputs,
  secretsPath,
  comfyui-nix,
  ...
}:

{
  imports = [
    ./hardware.nix
    ../../profiles/darwin/desktop.nix # Use full desktop profile
    # ../../profiles/darwin/tiling.nix # Tiling window manager (yabai + SketchyBar) - disabled, re-enable when needed
    ../../modules/darwin/packages.nix
    ../../modules/darwin/dock.nix
    ../../modules/darwin/memory-guard.nix
    ../../modules/ssh-keys.nix
    ../../users/regular/jamesbrink-darwin.nix
    ../../modules/shared-packages/python.nix
    ../../modules/shared-packages/devops-darwin.nix
    ../../modules/services/claude-remote-control.nix
  ];

  # Standing Remote Control servers so the Claude app can start sessions here.
  # ~/Projects itself is not a trusted workspace yet; ~/Projects/jamesbrink is.
  services.claude-remote-control = {
    enable = true;
    servers.projects = {
      directory = "/Users/jamesbrink/Projects/jamesbrink";
      name = "halcyon-projects";
      spawn = "same-dir";
      permissionMode = "acceptEdits";
    };
  };

  # Pause, then kill, runaway Rust and Downrange jobs before they freeze the Mac.
  services.memory-guard = {
    enable = true;
    extraNames = [
      "downrange*"
      "dr_*"
    ];
    # Agents copy the game binary to `player` for captures.
    extraPaths = [ "/Volumes/DownrangeWork/*/player" ];
    uids = [ 501 ]; # jamesbrink
  };

  # Home-manager configuration
  home-manager.backupFileExtension = "backup";

  # Networking
  networking = {
    hostName = "halcyon";
    computerName = "Halcyon";
    localHostName = "halcyon";
  };

  # Dock configuration
  programs.dock = {
    enable = true;
    items = [
      { path = "/System/Applications/Messages.app"; }
      { path = "/Applications/Visual Studio Code.app"; }
      { path = "/Applications/Nix Apps/Alacritty.app"; } # nixpkgs build; cask disabled upstream
      { path = "/Applications/Ghostty.app"; }
      { path = "/Applications/Claude.app"; }
      { path = "/Applications/Slack.app"; }
      { path = "/Applications/Discord.app"; }
      { path = "/System/Applications/Utilities/Screen Sharing.app"; }
      { path = "/System/Applications/System Settings.app"; }
      {
        path = "${config.users.users.jamesbrink.home}/.Trash";
        section = "others";
        view = "automatic";
        display = "stack";
        sort = "dateadded";
      }
      {
        path = "${config.users.users.jamesbrink.home}/Downloads";
        section = "others";
        view = "fan"; # Fan style
        display = "folder";
        sort = "dateadded"; # Sort by Date Added
      }
    ];
  };

  # Additional packages for this host
  environment.systemPackages = with pkgs; [
    # libpostal with data for address parsing/normalization
    unstablePkgs.libpostalWithData
    # pkg-config and headers for building Python bindings
    pkg-config
    # Additional build tools needed for compiling Python extensions
    clang
    # Linux VMs on macOS
    lima
    # Paperclip launchd service (managed CLI in ~/.local/bin) is kept off at login.
    # `service start` re-enables start-on-login, so disable it again right after.
    (writeShellScriptBin "paperclip-up" ''
      set -euo pipefail
      "$HOME/.local/bin/paperclipai" service start
      /bin/launchctl disable "gui/$(id -u)/ing.paperclip.paperclipai"
    '')
    (writeShellScriptBin "paperclip-down" ''
      set -euo pipefail
      "$HOME/.local/bin/paperclipai" service stop
    '')
  ];

  # Set environment variables for libpostal
  environment.variables = {
    LIBPOSTAL_DATA_DIR = "${pkgs.unstablePkgs.libpostalWithData}/share/libpostal";
    # Add include and lib paths for building Python bindings
    C_INCLUDE_PATH = "${pkgs.unstablePkgs.libpostalWithData}/include:\${C_INCLUDE_PATH}";
    LIBRARY_PATH = "${pkgs.unstablePkgs.libpostalWithData}/lib:\${LIBRARY_PATH}";
    # Also set PKG_CONFIG_PATH for pkg-config to find libpostal
    PKG_CONFIG_PATH = "${pkgs.unstablePkgs.libpostalWithData}/lib/pkgconfig:\${PKG_CONFIG_PATH}";
    # Set CFLAGS and LDFLAGS to ensure correct library is used
    CFLAGS = "-I${pkgs.unstablePkgs.libpostalWithData}/include";
    LDFLAGS = "-L${pkgs.unstablePkgs.libpostalWithData}/lib";
  };

  # Time zone
  time.timeZone = "America/Phoenix";

  # Copy authorized_keys to standard location for compatibility
  system.activationScripts.postActivation.text = lib.mkAfter ''
    echo "Copying authorized_keys to standard location for compatibility..."

    # Ensure .ssh directory exists with correct permissions
    mkdir -p /Users/jamesbrink/.ssh
    chown jamesbrink:staff /Users/jamesbrink/.ssh
    chmod 700 /Users/jamesbrink/.ssh

    # Copy nix-managed authorized_keys to standard location
    if [ -f /etc/ssh/nix_authorized_keys.d/jamesbrink ]; then
      cp /etc/ssh/nix_authorized_keys.d/jamesbrink /Users/jamesbrink/.ssh/authorized_keys
      chown jamesbrink:staff /Users/jamesbrink/.ssh/authorized_keys
      chmod 600 /Users/jamesbrink/.ssh/authorized_keys
      echo "Authorized keys copied to ~/.ssh/authorized_keys"
    fi
  '';

  # Additional Homebrew packages specific to this host
  homebrew = {
    brews = [
      "wrangler"
      "cocoapods"
      "ffmpeg"
      "imagemagick"
      "pinentry-mac"
      "gnupg"
      "helm" # Not available in nixpkgs for darwin
      # Hand-installed tools kept so `cleanup = "zap"` doesn't remove them
      "tree-sitter"
      "unicorn"
      "vulkan-loader"
      "xcodegen"
      "zlib"
    ];

    casks = [
      # Fonts
      "font-meslo-lg-nerd-font"

      # Development
      "jetbrains-toolbox"
      "postman"
      "supacode" # Native terminal coding agents command center
      "firefox@developer-edition"
      "ghostty"
      "sublime-text"
      "podman-desktop"
      "miniconda"

      # Design & Creative
      "inkscape"
      "krita"

      # Communication
      "signal"
      "whatsapp"

      # Productivity
      "alfred"
      "keyboard-maestro"

      # Browsers
      "microsoft-edge"

      # System Tools
      "iterm2"
      "jdiskreport"
      "macs-fan-control" # Fan speed monitoring and control
      "microsoft-remote-desktop"
      "openzfs"
      "winbox"

      # AI Tools (Apple Silicon specific)
      "chatgpt" # ChatGPT desktop app

      # Note: obsidian and raycast are already in profiles/darwin/desktop.nix
    ];
  };

  # User configuration is now imported from the module

  # NFS mounts configuration - mount to /mnt via firmlink to /System/Volumes/Data/mnt
  system.activationScripts.preActivation.text = ''
        # Clean up old home-manager backup files
        echo "Cleaning up old home-manager backup files..."
        sudo -u jamesbrink find /Users/jamesbrink/.config -name "*.backup" -type f -delete 2>/dev/null || true
        echo "Backup cleanup complete"

        # Set up synthetic.conf for /mnt firmlink (requires reboot to take effect)
        if ! grep -q "^mnt	System/Volumes/Data/mnt" /etc/synthetic.conf 2>/dev/null; then
          echo "Setting up /mnt firmlink in synthetic.conf..."
          # Remove any old mnt entry without target
          sudo sed -i "" '/^mnt$/d' /etc/synthetic.conf 2>/dev/null || true
          echo "mnt	System/Volumes/Data/mnt" | sudo tee -a /etc/synthetic.conf > /dev/null
          echo "Note: Reboot required for /mnt firmlink to take effect"
        fi

        # Create mount point in Data volume
        if [ ! -d /System/Volumes/Data/mnt ]; then
          sudo mkdir -p /System/Volumes/Data/mnt
        fi

        # Create auto_nfs file for automounter
        sudo tee /etc/auto_nfs > /dev/null <<'EOF'
    # NFS mounts from various hosts
    NFS-storage         -fstype=nfs,noowners,nolockd,noresvport,hard,bg,intr,rw,tcp,nfc alienware.home.urandom.io:/export/storage
    NFS-data            -fstype=nfs,noowners,nolockd,noresvport,hard,bg,intr,rw,tcp,nfc alienware.home.urandom.io:/export/data
    NFS-storage-fast    -fstype=nfs,noowners,nolockd,noresvport,hard,bg,intr,rw,tcp,nfc hal9000.home.urandom.io:/export/storage-fast
    hal9000-AI          -fstype=nfs,noowners,nolockd,noresvport,hard,bg,intr,rw,tcp,nfc hal9000.home.urandom.io:/mnt/storage20tb/AI
    NFS-n100-01         -fstype=nfs,noowners,nolockd,noresvport,hard,bg,intr,rw,tcp,nfc n100-01.home.urandom.io:/export
    NFS-n100-02         -fstype=nfs,noowners,nolockd,noresvport,hard,bg,intr,rw,tcp,nfc n100-02.home.urandom.io:/export
    NFS-n100-03         -fstype=nfs,noowners,nolockd,noresvport,hard,bg,intr,rw,tcp,nfc n100-03.home.urandom.io:/export
    NFS-n100-04         -fstype=nfs,noowners,nolockd,noresvport,hard,bg,intr,rw,tcp,nfc n100-04.home.urandom.io:/export
    EOF

        # Update auto_master to include our NFS mounts
        if grep -q "/Volumes.*auto_nfs" /etc/auto_master 2>/dev/null; then
          # Remove the problematic /Volumes entry
          sudo sed -i "" '/\/Volumes.*auto_nfs/d' /etc/auto_master 2>/dev/null || true
        fi

        if ! grep -q "/System/Volumes/Data/mnt.*auto_nfs" /etc/auto_master 2>/dev/null; then
          # Remove old /mnt entry if present
          sudo sed -i "" '/^\/mnt.*auto_nfs/d' /etc/auto_master 2>/dev/null || true
          # Backup existing auto_master
          sudo cp /etc/auto_master "/etc/auto_master.bak.$(date +%Y%m%d%H%M%S)" 2>/dev/null || true
          # Add our mount configuration to /System/Volumes/Data/mnt
          echo "/System/Volumes/Data/mnt		/etc/auto_nfs" | sudo tee -a /etc/auto_master > /dev/null
        fi

        # Restart automount to pick up changes
        sudo automount -cv 2>/dev/null || true
  '';

  # Age secrets configuration
  age.identityPaths = [
    "/etc/ssh/ssh_host_ed25519_key"
  ];

  # Links ~/.omp/agent to the omp-config checkout.
  home-manager.users.jamesbrink = {
    imports = [ ../../modules/home-manager/omp-config.nix ];
    local.ompConfig.host = "halcyon";
  };
}
