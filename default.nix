{ pkgs ? import <nixpkgs> {} }:

pkgs.gapless.overrideAttrs (old: {
  pname = "gapless-plus";
  version = "plus";
  src = ./.;
  # needed so the sftp/ftp backends are found at runtime
  buildInputs = (old.buildInputs or []) ++ [ pkgs.gvfs ];
  mesonFlags = [ "-Ddiscord_client_id=1579227738810884238" ];
})
