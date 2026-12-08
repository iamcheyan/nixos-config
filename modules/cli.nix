{ config, pkgs, inputs, lib, ... }:

{
  # Cross-platform command-line environment shared by NixOS and macOS (nix-darwin).
  # This module intentionally contains no desktop services or compiler toolchains.
  environment.systemPackages = with pkgs; [
    # Core & Shell utilities
    git
    chezmoi
    curl
    wget
    openssh
    ffmpeg
    git-extras
    translate-shell
    tmux
    zellij
    neovim
    # Fresh follows its own upstream flake because the pinned nixpkgs release
    # can lag behind the current editor and its Git review/Live Diff features.
    inputs.fresh.packages.${pkgs.system}.default

    # Modern CLI replacements & search
    ripgrep
    fd
    fzf
    jq
    yq
    bat
    eza
    zoxide
    glow
    mdcat
    tealdeer
    gping
    httpie
    broot
    viu
    tree
    fastfetch

    # Archiving & file management
    yazi
    ranger
    vifm
    zip
    unzip
    p7zip

    # Productivity & sync
    age
    atuin
    starship
    rclone
    yt-dlp
    bitwarden-cli

    # Monitoring
    btop
    htop
  ] ++ lib.optionals pkgs.stdenv.isLinux [ pkgs.gnucobol ];
}
