{
  description = "Pinned official runtime releases for Devbox";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/d3b13ad75cc492690728f9307e443dec9ef9a20e";

  outputs = { self, nixpkgs }:
    let
      systems = [ "aarch64-darwin" "x86_64-linux" "aarch64-linux" ];
      eachSystem = nixpkgs.lib.genAttrs systems;
      packagesFor = system:
        let
          pkgs = import nixpkgs { inherit system; };
          versions = builtins.fromJSON (builtins.readFile ./versions.json);
          fetchurl = pkgs.fetchurl;
          srcFor = name: fetchurl { inherit (versions.${name}.systems.${system}) url sha256; };
          bun = (pkgs.bun.overrideAttrs (old: {
            version = versions.bun.version;
            src = srcFor "bun";
          }));
          # nixpkgs' Linux Temurin derivation unpacks `srcs`, not `src`; overriding only
          # `src` there silently keeps the nixpkgs-pinned JDK.
          temurin = (pkgs.temurin-bin-21.overrideAttrs (old: {
            version = versions."temurin-bin-21".version;
            src = srcFor "temurin-bin-21";
          } // pkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
            srcs = [ (srcFor "temurin-bin-21") ];
          }));
          terminal-browser = if pkgs.stdenv.hostPlatform.isDarwin then pkgs.stdenvNoCC.mkDerivation {
            pname = "terminal-browser";
            version = versions.terminal-browser.version;
            src = srcFor "terminal-browser";
            # Stripping or patching breaks the Developer ID signature, and macOS then kills the app.
            dontFixup = true;
            dontConfigure = true;
            dontBuild = true;
            # GNU tar unpacks AppleDouble metadata as extra files, which also breaks the signature.
            postUnpack = "find . -name '._*' -delete";
            installPhase = ''
              runHook preInstall
              mkdir -p $out/libexec/terminal-browser $out/bin
              cp -a ./. $out/libexec/terminal-browser/
              ln -s $out/libexec/terminal-browser/bin/terminal-browser $out/bin/terminal-browser
              runHook postInstall
            '';
            meta = { description = "Terminal browser"; mainProgram = "terminal-browser"; platforms = systems; };
          } else pkgs.runCommand "terminal-browser-unsupported" { } "mkdir -p $out";
          nodejs = pkgs.stdenvNoCC.mkDerivation {
            pname = "nodejs";
            version = versions.nodejs.version;
            src = srcFor "nodejs";
            nativeBuildInputs = pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux [ pkgs.autoPatchelfHook ];
            buildInputs = pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux [ pkgs.stdenv.cc.cc.lib ];
            # Sorting upstream ELF segments breaks Node startup with patchelf 0.19.
            patchelfFlags = [ "--no-sort" ];
            dontStrip = true;
            dontConfigure = true;
            dontBuild = true;
            installPhase = ''
              runHook preInstall
              mkdir -p $out
              cp -a bin include lib share $out/
              runHook postInstall
            '';
            meta = { description = "Node.js JavaScript runtime"; mainProgram = "node"; platforms = systems; };
          };
        in {
          inherit nodejs terminal-browser;
          bun = bun;
          temurin-bin-21 = temurin;
        };
    in {
      packages = eachSystem (system: packagesFor system);
    };
}
