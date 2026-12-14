{
  description = "Emacs major modes for displaying OpenStack resources";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      # One nixpkgs closure, no duplicates.
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # The house Emacs package build, ERT run, lint gate and formatter.
    common.url = "github:nagy/common";
    # The table mode that the list buffers derive from.  It is not in
    # nixpkgs, so the package comes from its own flake; nixpkgs and the
    # other inputs follow ours, so every package is built by one Emacs.
    emacs-list-mode = {
      url = "github:nagy/emacs-list-mode";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.common.follows = "common";
      inputs.flake-parts.follows = "flake-parts";
      inputs.treefmt-nix.follows = "treefmt-nix";
    };
  };

  outputs =
    inputs@{
      flake-parts,
      treefmt-nix,
      common,
      ...
    }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      imports = [
        treefmt-nix.flakeModule
        common.flakeModules.treefmt
        common.flakeModules.emacs
      ];

      # The build bakes in a store path of the OpenStack client, so every
      # output stays tied to one platform.  Extend the list after a real
      # build on another system.
      systems = [ "x86_64-linux" ];

      perSystem =
        { pkgs, system, ... }:
        {
          # Version, description, licence, homepage and maintainers come from
          # the header of openstack.el, and so does the store path of the
          # client, via the `;; NIX-EMACS-PROGRAM:' annotation above the
          # `openstack-program' defcustom.
          nagy.emacs = {
            enable = true;
            src = ./.;
            name = "openstack";

            # list-mode is a real dependency of openstack-mode.el, so it
            # travels with the package and its users; its detail layer backs
            # the show buffers and magit-section supplies their section entries.
            # openstack-evil.el is an optional layer: the build needs evil to
            # byte-compile and test that file, but a user who never loads it
            # must not install it.
            packageRequires = [
              inputs.emacs-list-mode.packages.${system}.default
              pkgs.emacsPackages.magit-section
            ];
            buildRequires = [
              pkgs.emacsPackages.evil
              inputs.emacs-list-mode.packages.${system}.default
            ];

            # The entry library is openstack.el, so package-lint derives the
            # shorter `openstack-' prefix from it.  The Org link library uses
            # `ol-openstack-' as well.
            lint.prefixes = [ "\\\\`ol-openstack-" ];

            # package-lint assumes online ELPA, so the one real dependency
            # needs a stub entry.  The stub rides `package-initialize', which
            # rebuilds its package state on every call.
            lint.extraEval = [
              ''
                (advice-add (quote package-initialize) :after
                  (lambda (&rest _)
                    (push (cons (quote magit-section) (list (package-desc-create :name (quote magit-section) :version (quote (3 0 0)) :reqs nil :kind (quote single) :archive "stub" :summary "stub"))) package-alist)
                    (push (cons (quote list-mode) (list (package-desc-create :name (quote list-mode) :version (quote (0 1 0)) :reqs nil :kind (quote single) :archive "stub" :summary "stub"))) package-alist)))''
            ];

            # The build carries only what the package itself needs.  The dev
            # shell also gets the real dependency, because a human hacks on
            # the mode with magit-section loaded.
            devShell.extraPackages = [ pkgs.emacsPackages.magit-section ];
          };
        };
    };
}
