{ pkgs ? import <nixpkgs> {} }:

pkgs.gapless.overrideAttrs (old: {
  pname = "gapless-plus";
  version = "plus";
  src = ./.;
  # needed so the sftp/ftp backends are found at runtime
  buildInputs = (old.buildInputs or []) ++ [ pkgs.gvfs ];
})
