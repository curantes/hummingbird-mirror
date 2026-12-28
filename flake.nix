{
  description = "hummingbird-mirror: dev shell and checks";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs =
    { self, nixpkgs }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});

      # What the checks run, in the dev shell too.
      linters = pkgs: [
        pkgs.actionlint
        pkgs.renovate
        pkgs.shellcheck
        pkgs.zizmor
      ];
    in
    {
      # The tools the scripts and workflows use; docker comes from the
      # host. CI pins its own versions. No shellHook: direnv would run it
      # on the host.
      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShellNoCC {
          packages = linters pkgs ++ [
            pkgs.cosign
            pkgs.grype
            pkgs.jq
            pkgs.kind
            pkgs.kubectl
            pkgs.kyverno
            pkgs.regctl
            pkgs.skopeo
            pkgs.syft
            pkgs.yq-go
          ];
        };
      });

      # The Lint workflow's checks, the Renovate config and the script tests
      # that need no network. zizmor runs offline here, CI also does its
      # online audits.
      checks = forAllSystems (pkgs: {
        lint = pkgs.runCommand "lint" { nativeBuildInputs = linters pkgs; } ''
          cp -r ${self} src
          chmod -R u+w src
          cd src
          # actionlint reads its config and checks local actions and
          # reusable workflows only where it finds a .git.
          mkdir .git
          actionlint
          find .github tests -type f -name '*.sh' -exec shellcheck {} +
          zizmor --offline .github/
          # Doesn't check that the presets in `extends` exist: no network.
          HOME=$TMPDIR renovate-config-validator --strict --no-global .github/renovate.json5
          touch $out
        '';

        scripts = pkgs.runCommand "script-tests" { nativeBuildInputs = [ pkgs.jq ]; } ''
          cp -r ${self} src
          chmod -R u+w src
          cd src
          # The build sandbox has no /usr/bin/env, which the scripts and
          # the stubs the tests write start with.
          find .github/scripts -name '*.sh' -exec \
            sed -i 's|^#!/usr/bin/env bash|#!${pkgs.runtimeShell}|' {} +
          .github/scripts/check-readme-tags.sh
          for test in .github/scripts/tests/*.sh; do
            echo "== $test"
            "$test"
          done
          touch $out
        '';
      });
    };
}
