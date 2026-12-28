{
  description = "rig — Zero-bloat Unified Linux Peripheral Hub (Zig CLI & TUI)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; };

      appimageRuntime = pkgs.fetchurl {
        url = "https://github.com/AppImage/type2-runtime/releases/download/20251108/runtime-x86_64";
        hash = "sha256-L8qLRDySUQ8Ug6iD9gBhrQm0a5eLJjHIB82HOkfsJg0=";
      };

      mkRig = { target ? null }:
        pkgs.stdenvNoCC.mkDerivation {
          pname = "rig";
          version = "0.3.0";
          src = self;

          nativeBuildInputs = [ pkgs.zig ];

          dontConfigure = true;
          dontFixup = target != null;

          buildPhase = ''
            runHook preBuild
            export ZIG_GLOBAL_CACHE_DIR="$TMPDIR/zig-cache"
            export ZIG_LOCAL_CACHE_DIR="$TMPDIR/zig-local-cache"
            zig build \
              ${if target != null then "-Dtarget=${target}" else ""} \
              -Doptimize=ReleaseSafe \
              --prefix "$out"
            runHook postBuild
          '';

          installPhase = ''
            runHook preInstall
            # Installed directly into $out by zig build --prefix
            runHook postInstall
          '';

          meta = with pkgs.lib; {
            description = "Zero-bloat Unified Linux Peripheral Hub (TUI & CLI) written in Zig";
            license = licenses.mit;
            platforms = [ "x86_64-linux" ];
            mainProgram = "rig";
          };
        };

      rigNative = mkRig { };
      rigStatic = mkRig { target = "x86_64-linux-musl"; };

      rigAppDir = pkgs.runCommand "rig-appdir" { } ''
        mkdir -p "$out/usr/bin"
        cp "${rigStatic}/bin/rig" "$out/usr/bin/rig"
        cp "${self}/packaging/rig.desktop" "$out/rig.desktop"
        cp "${self}/packaging/rig.svg" "$out/rig.svg"
        ln -s rig.svg "$out/.DirIcon"
        cat > "$out/AppRun" <<'EOF'
#!/bin/sh
HERE="$(dirname "$(readlink -f "$0")")"
exec "$HERE/usr/bin/rig" "$@"
EOF
        chmod +x "$out/AppRun" "$out/usr/bin/rig"
      '';

      rigAppImage = pkgs.runCommand "rig-0.3.0-x86_64.AppImage"
        {
          nativeBuildInputs = [ pkgs.squashfsTools ];
        }
        ''
          mkdir -p "$out"
          mksquashfs "${rigAppDir}" "$TMPDIR/rig.squashfs" \
            -root-owned -noappend -comp gzip -no-xattrs -quiet
          cat "${appimageRuntime}" "$TMPDIR/rig.squashfs" > "$out/rig-x86_64.AppImage"
          chmod +x "$out/rig-x86_64.AppImage"
        '';
    in
    {
      packages.${system} = {
        default = rigNative;
        static = rigStatic;
        appdir = rigAppDir;
        appimage = rigAppImage;
      };

      apps.${system}.default = {
        type = "app";
        program = "${rigNative}/bin/rig";
      };

      devShells.${system}.default = pkgs.mkShell {
        packages = [
          pkgs.zig
          pkgs.squashfsTools
        ];
      };
    };
}
