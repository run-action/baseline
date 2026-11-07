{
  description = "run-action/baseline: shared Renovate preset, repo template and bootstrap";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    gh-settings = {
      url = "github:run-action/gh-settings";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      gh-settings,
    }:
    let
      forAllSystems = nixpkgs.lib.genAttrs [
        "aarch64-darwin"
        "x86_64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];
      # What the bootstrap calls at runtime.
      runtime =
        system: pkgs: with pkgs; [
          bash
          coreutils
          findutils
          gnused
          gnugrep
          git
          gh
          jq
          yq-go
          gh-settings.packages.${system}.default
        ];
    in
    {
      # `nix run github:run-action/baseline -- [-C DIR] [--scaffold] [--apply]`
      packages = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          default = pkgs.stdenvNoCC.mkDerivation {
            pname = "baseline-bootstrap";
            version = "0-unstable";
            src = self;
            nativeBuildInputs = [ pkgs.makeWrapper ];
            installPhase = ''
              runHook preInstall
              mkdir -p $out/libexec
              cp -r scripts templates $out/libexec/
              makeWrapper $out/libexec/scripts/bootstrap.sh $out/bin/baseline-bootstrap \
                --prefix PATH : ${pkgs.lib.makeBinPath (runtime system pkgs)}
              runHook postInstall
            '';
            meta.mainProgram = "baseline-bootstrap";
          };
        }
      );

      # `nix flake init -t github:run-action/baseline` in a new repo.
      templates.default = {
        path = ./templates/default;
        description = "Dev shell, Makefile, CI and Renovate config following run-action/baseline";
      };

      devShells = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          default = pkgs.mkShell {
            packages =
              runtime system pkgs
              ++ (with pkgs; [
                gnumake
                bats
                shellcheck
                shfmt
                yamllint
                actionlint
                zizmor
                nixfmt
                renovate
              ]);
          };
        }
      );

      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.nixfmt);
    };
}
