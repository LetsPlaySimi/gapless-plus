{ pkgs ? import <nixpkgs> {} }:

pkgs.gapless.overrideAttrs (old: {
  pname = "gapless-plus";
  version = "plus";
  # cleanSource leaves out .git and the "result" link, the filter the build folders:
  # they would change the source hash on every build
  src = pkgs.lib.cleanSourceWith {
    src = pkgs.lib.cleanSource ./.;
    filter = path: type: !(builtins.elem (baseNameOf path) [ "build" ".flatpak-builder" ]);
  };
  # needed so the sftp/ftp backends are found at runtime
  buildInputs = (old.buildInputs or []) ++ [ pkgs.gvfs ];
  mesonFlags = (old.mesonFlags or []) ++ [ "-Ddiscord_client_id=1579227738810884238" ];
  meta = old.meta // {
    description = "Gapless fork with a Spotify-style playlist layout and server sync";
    homepage = "https://github.com/LetsPlaySimi/gapless-plus";
  };
})
