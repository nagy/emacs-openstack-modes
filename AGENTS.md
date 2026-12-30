# AGENTS.md — emacs-openstack-modes

## Purpose

`emacs-openstack-modes`: Emacs major modes that display OpenStack resources.
Emacs 31.1 or newer. License: AGPL-3.0-or-later.

Read `README.org` first. It holds the usage, the library API, the design and the
build notes. Every file opens with a `;;; Commentary:` that states the rules of
that file, and the docstring of a function states its contract. This file holds
only the rules that span files.

## Build and test

- `nix flake check` — the gate. Run before a commit.
- `nix build` — the package. The checkPhase runs the suite.
- `nix fmt` — nixfmt.
- `nix develop` — emacs, magit-section, evil, openstackclient-full.

`test/*-test.el` is the suite, and `package-build` leaves those files out of the
package. `test/openstack-test-helper.el` holds the shared helpers. For a run
without Nix, see `README.org`, section "Building".

`flake.nix` defers to the house Emacs flake part (`common.flakeModules.emacs`),
so the header of `openstack.el` and the `;; NIX-EMACS-PROGRAM:` annotation are
the only sources of version, metadata and the client's store path. Do not
restate them in the flake. A secondary file may repeat the banner, but only
`openstack.el` is read, so its `Version:` is the one to bump and its
`Package-Requires:` the one to extend. Name a dependency in `packageRequires`
only when users need it, and in `buildRequires` when only the build and the
tests do.

## Rules

- Dependencies point down through four layers: transport (`openstack-transport.el`,
  `openstack-cli.el`, `openstack-api.el`), data (`openstack-data.el`), presentation (the renderers)
  and interaction (the modes). The data layer writes no buffer, reads no
  buffer-local variable and loads no mode library.
  `test/openstack-data-test.el` asserts that load rule.
- A resource show buffer derives from `list-detail-mode`. Its row is an
  `openstack-detail-row` that includes `list-row` and answers
  `list-row-details`; a collection row answers the same map through the shared
  builder. Use the typed value protocol of `list-mode-value` for links,
  timestamps and faces; a date field formats locally through `list-time`
  and `list-format-time`. The console log is the only raw-text renderer
  and opts out with `openstack-render-manages-buffer` nil.
- `openstack.el` is the entry library and the package name. The optional layers
  (`openstack-links`, `openstack-buffer-url`, `openstack-evil`) stay out of it.
- A resource type is one `openstack-define-resource` form in
  `openstack-resources.el`. Do not hand-write a mode, a display command, a
  fetcher or a field defcustom that the macro can write. When the macro lacks a
  keyword for a new resource, add the keyword and teach the data layer to honor
  it.
- The display command and list-display command of a type share one
  `list-collection` declaration from `list-mode-collection`; it owns the cached
  rows, labels, annotations, raw ID resolution, row visit and table opener. Do
  not hand-write a completion table or table opener beside it.
- Every resource definition names its API-immutable show fields in
  `:stable-fields`. The data layer keys caches by cloud context, type, ID and
  parent. A show buffer opens through the show cache and renders once; a
  refresh or `revert-buffer` bypasses the cache and fetches asynchronously.
- A mode reads and writes resource data through the type-keyed entry points of
  `openstack-data.el`. Never build a client command from a type string in a mode.
- A fetcher receives (ID SUCCESS-FN ERROR-FN), calls exactly one callback and
  returns its transport request handle (or a process handle), which
  `openstack-resource-cancel` cancels. Never advise a private function such as
  `openstack--refresh-done`.
- One command per job. A command that acts on the resource at point reads it
  through `openstack--object-at-point` and names no mode in its `interactive`
  form. A command that opens a buffer from any context names no mode either. A
  command of one view names the modes it serves.
  `test/openstack-mode-test.el` holds the checked list.
- A write command resolves its target through the same helper. It asks for
  confirmation outside the detail buffer of that resource, and it refreshes a
  live detail buffer of the resource instead of a foreign buffer.
- A new interactive entry point needs an `;;;###autoload` cookie. A defvar or
  defconst that an autoloaded form reads needs one too. A cookie on a plain form
  such as `add-hook` or `add-to-list` copies the form and writes no stub, so the
  copied form would name a void function. Keep that cookie and add one to the
  function that the form names: the stub loads the library on the first call, and
  the hook or handler entry reaches `xref-backend-functions` or
  `browse-url-default-handlers` before the library loads.
  `test/openstack-mode-test.el` checks every copied form.
- Every face lives in `openstack-mode.el` and inherits a standard face.
- A mode that only a display command enters sets `:interactive nil`, so
  `M-x` offers the command alone and no stray `M-x` makes a file buffer
  read-only or moves its `default-directory`.  `openstack-mode` and
  `openstack-list-mode` stay commands; `test/openstack-mode-test.el`
  checks both halves.
- Declare a function of another file with `declare-function` instead of adding a
  `require`. Never silence a warning to get the same effect, because a silence
  passes the build.
- Put a rule next to the code that must obey it. Add a note here only when the
  rule spans several files.

## Conventions

- Prefix public names with `openstack-`, private names with `openstack--`, and a
  resource mode with `openstack-<resource>-`.
- Every file opens with a `;;; Commentary:` that states the rules of that file
  and the contract of its main entry points.
- Keep the full AGPL-3.0-or-later header in every `.el` file.
- Let a derived mode inherit the ID handling, the keymap, the detail map
  rendering and the bookmark support. Set `openstack-fetch-function` and
  `openstack-render-function` instead of copying the base mode.

## Open work

- Native read path in `openstack-api.el`: v3 token auth with catalog lookup, an
  `openstack-read-backend` defcustom (`cli` by default), show and list fetchers
  over the API, a parity test against the CLI fixtures, a per-host queue, and the
  cancellation contract of `openstack--kill-pending`.
- Swift objects: `object list` takes a container argument, and an object has no
  ID. Decide the identity first (a composite row ID or a buffer-local container
  variable). The answer touches xref, Org links, the bookmark handler and the
  dashboard URLs.
- Resource types without a mode: the git-bug tracker holds one ticket per missing
  single-parent type (volume snapshot, volume backup, Swift object). Run
  `git bug bug` to list them.
- Keep the "Library" section of `README.org` and the public-surface tests in step
  with every new entry point.
