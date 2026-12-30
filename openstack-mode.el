;;; openstack-mode.el --- Base major mode for OpenStack resources -*- lexical-binding: t; -*-

;; Copyright (C) 2026  Daniel Nagy

;; SPDX-License-Identifier: AGPL-3.0-or-later
;; Author: Daniel Nagy <danielnagy@posteo.de>
;; Version: 0.1.0
;; Keywords: tools, convenience
;; URL: https://github.com/nagy/emacs-openstack-modes

;; This file is not part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU Affero General Public License as
;; published by the Free Software Foundation, either version 3 of the
;; License, or (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU Affero General Public License for more details.

;; You should have received a copy of the GNU Affero General Public
;; License along with this program.  If not, see
;; <https://www.gnu.org/licenses/>.

;;; Commentary:

;; This package provides the base major mode for displaying OpenStack
;; resources in Emacs buffers.  Every OpenStack resource has a unique
;; ID, so this mode handles the ID: it keeps a buffer-local copy of
;; the resource ID, and offers commands to copy it to the kill ring,
;; open the resource in the web dashboard, and jump back to the
;; resource in a previous buffer.
;;
;; The mode derives from `list-detail-mode', the detail layer of
;; `list-mode', and is itself intended as a parent for resource-specific
;; modes (servers, volumes, images, networks, ...):
;;
;;   (define-derived-mode openstack-server-mode
;;     openstack-mode "OpenStack Server"
;;     "Render server-specific fields.")
;;
;; Derived modes inherit the ID handling, the keymap, the detail map
;; rendering and the bookmark support; they only need to fetch and
;; render their data by setting `openstack-fetch-function' and
;; `openstack-render-function'.  A show buffer is one detail map:
;; Name and ID come first, the ordered fields follow, and block values
;; such as `properties', `addresses' and record lists are sections.
;; References render as typed links and a reference list is a section
;; of items.  `list-detail-mode' renders the map as `magit-section'
;; entries, so `TAB' folds the section at point, `n' walks the tree and
;; a refresh restores both the folds and the point by key path.
;;
;; A collection row shares the same map builder through
;; `list-row-details', so `list-mode-show-detail' opens the details of
;; a row.
;;
;; Display buffers keep themselves up to date through
;; `auto-revert-mode': the refresh runs
;; `openstack-fetch-function' asynchronously, so Emacs never
;; blocks on the client.  Fetches are throttled to one per
;; `openstack-refresh-interval' seconds (see `openstack-auto-revert').
;;
;; The package talks to OpenStack through the =openstack= command
;; line client (the python-openstackclient from nixpkgs, package
;; =openstackclient-full=), configured with `openstack-program'
;; (defined in openstack-cli.el).  The Nix build substitutes the
;; default value with the store path of that package, so users do
;; not need to customize it.  The data entry points live in
;; openstack-data.el: this file adds the buffers that display their
;; answers.
;;
;; `openstack--id' and `openstack--origin-buffer'
;; are marked permanent-local so they survive the
;; `kill-all-local-variables' that `define-derived-mode' runs when
;; entering the mode.
;;
;; Derived modes (for servers, volumes, images, networks, …) inherit
;; the ID handling from `openstack-mode' for free; they only
;; need to render their resource-specific fields.
;;
;; Entry points:
;;
;;   M-x openstack-mode RET  - start the mode (interactively)
;;   openstack-display       - display a resource by ID
;;   openstack-console-log  - display the console log of a server
;;   openstack-open-id       - display any cached resource by ID
;;   openstack-read-id       - prompt for the ID of one resource type
;;   openstack-read-refresh  - refill the cached list rows
;;   openstack-copy-id       - copy the ID of the resource at point
;;   openstack-open-web      - open the dashboard URL of the resource
;;   openstack-pop           - pop back to the origin buffer
;;
;; A command that acts on one resource reads the target at point:
;; the collection row object or the `openstack-id' text property
;; wins, then the identity of the display buffer, then a URL at
;; point.  One command therefore serves a detail buffer, a row of a
;; collection table and a link in any buffer.
;;
;; The file registers the `openstack-id' thing with `thingatpt', so
;; `(thing-at-point \='openstack-id)' yields the ID at point in any
;; buffer: the collection row object or the `openstack-id' property
;; of a rendered field first, then a UUID under point.  Display
;; buffers also provide the `uuid' thing from that property, because
;; a narrow table truncates the ID text but keeps the full ID in the
;; property.
;;
;; The display buffer name is built from `openstack-buffer-name'
;; and the resource ID, so each resource has its own buffer;
;; the dashboard URL comes from `openstack-web-base-url',
;; `openstack-id-prefix', the ID and `openstack-url-suffix'.
;;
;; Talking to OpenStack goes through the data layer of
;; openstack-data.el, which reads the registry and calls the client
;; library (see openstack-cli.el).  The synchronous and asynchronous
;; request functions of that library wrap `openstack-program'.
;;
;; The file also holds the two layers that every resource type uses:
;;
;;   `openstack-list-mode' is the parent of the collection buffers
;;   (servers, volumes, images, networks, projects, containers).  It
;;   derives from `list-mode', so a table comes with row objects,
;;   clickable column headers, per-column sorting, column resizing,
;;   child expansion and point keeping across refreshes.
;;
;; The buffer ladder has two directions.  `openstack-go-to-parent'
;; climbs one level: a resource buffer opens the collection of its
;; own type, and a scoped collection opens its parent resource.
;; `openstack-next-sibling' and `openstack-previous-sibling' walk
;; sideways inside one collection.  The open collection buffer holds
;; the order of its rows, so a walk reads that buffer and makes no
;; client call; a walk whose collection buffer is not open signals
;; `user-error' and names the missing view.
;;
;;   `openstack-define-resource' writes a whole resource type from
;;   one form: the show mode, the list mode, their display commands,
;;   fetchers, renderers and defcustoms.  It also records the type in
;;   `openstack-resource-definitions' and appends its entry to
;;   `openstack-resource-types', which the ID prompts, the Org links
;;   and the xref backend read.  The resource types themselves live
;;   in openstack-resources.el, one macro call each, so a resource
;;   name appears once and the parts cannot drift.
;;
;; Each resource type declares one `list-collection' from
;; `list-mode-collection'.  Its cached rows, labels, annotations,
;; raw ID resolution, row visit and table opener live in that one
;; declaration, so a type's display command and its list-display
;; command reach the same rows and open the same resource through
;; `list-collection-display' and `list-collection-display-list'.

;;; Code:

(require 'bookmark)
(require 'autorevert)
(require 'button)
(require 'cl-lib)
(require 'goto-addr)
(require 'js)
(require 'json)
(require 'magit-section)
(require 'list-mode)
(require 'list-mode-collection)
(require 'list-mode-detail)
(require 'thingatpt)
(require 'openstack-data)

;; Forward reference: the desktop notification of a state change.
(declare-function notifications-notify "notifications" (&rest params))


;;; Customization

(defgroup openstack nil
  "Base major mode for displaying OpenStack resources."
  :prefix "openstack-"
  :group 'tools)

(defcustom openstack-buffer-name "*OpenStack Resource*"
  "Name prefix of the buffer used to display an OpenStack resource.
`openstack-display' appends the resource ID, so each resource gets
its own buffer; the same ID always reuses its buffer."
  :type 'string
  :group 'openstack)

(defcustom openstack-render-function #'openstack-render-default
  "Function used to render an OpenStack resource into the current buffer.
It is called with two arguments, the resource ID and the fetched
data, in the display buffer with `inhibit-read-only' bound to t.
Derived resource modes should set this (buffer-locally or
globally) to their own renderer instead of advising a private
function."
  :type 'function
  :group 'openstack)

(defcustom openstack-fetch-function #'openstack-fetch-default
  "Function used to fetch the data of the current buffer's resource.
It is called with three arguments: the resource ID, a success
callback and an error callback.  It must eventually call exactly
one of them: the success callback with the fetched data, or the
error callback with an error condition.  The fetch may complete
asynchronously; when it does, return its transport request handle
so that killing the buffer can cancel the fetch.  Derived resource
modes should set this to their own fetcher, typically wrapping
`openstack-cli-async-request'."
  :type 'function
  :group 'openstack)

(defcustom openstack-auto-revert t
  "Non-nil if resource buffers refresh themselves with `auto-revert-mode'.
When non-nil, `openstack-mode' enables `auto-revert-mode', which
re-fetches the resource through `openstack-fetch-function' and
re-renders the buffer when the data changed.  The fetch is
asynchronous, so the refresh never blocks Emacs."
  :type 'boolean
  :group 'openstack)

(defcustom openstack-refresh-interval 30
  "Minimum seconds between automatic refreshes of a resource buffer.
Automatic refreshing (see `openstack-auto-revert') re-fetches a
buffer only when the last fetch is at least this old.  A manual
\\[revert-buffer] always fetches."
  :type 'number
  :group 'openstack)

(defcustom openstack-refresh-fast-interval 5
  "Minimum seconds between refreshes while a status still changes.
A buffer whose status belongs to `openstack-transitional-states'
polls with this interval; every other buffer polls every
`openstack-refresh-interval' seconds.  A value above
`openstack-refresh-interval' never slows a refresh down."
  :type 'number
  :group 'openstack)

(defcustom openstack-transitional-states
  '("BUILD" "REBOOT" "DELETING" "REBUILD" "MIGRATING" "RESIZE"
    "BACKUP" "creating" "queued" "saving"
    "PENDING_CREATE" "PENDING_UPDATE" "PENDING_DELETE"
    "DRAINING")
  "Status values that mark a resource as still changing.
The comparison ignores case, because `RESOURCE show' and
`RESOURCE list' spell the same state differently.  A buffer
with such a status refreshes every
`openstack-refresh-fast-interval' seconds."
  :type '(repeat string)
  :group 'openstack)

(defcustom openstack-refresh-visible-only t
  "Non-nil if automatic refreshes skip buffers no window displays.
When non-nil (the default), `auto-revert-mode' re-fetches a
resource buffer only while it is visible somewhere; buried
buffers cost no API calls and refresh when next displayed.  A
manual \\[revert-buffer] always fetches."
  :type 'boolean
  :group 'openstack)

(defcustom openstack-web-base-url nil
  "Base URL of the OpenStack dashboard for dashboard URLs.
nil means no Horizon URL is available.  Include the Horizon WEBROOT
prefix, if the dashboard is served below one.  The resource path is
appended to this URL."
  :type '(choice (const :tag "None" nil) string)
  :group 'openstack)

(defcustom openstack-id-prefix "resource"
  "Path segments identifying the resource type in the dashboard URL.
The segments follow `openstack-web-base-url' and precede the
resource ID.  A mode may use several segments, for example
project/networks."
  :type 'string
  :group 'openstack)

(defcustom openstack-url-suffix ""
  "Path segments appended after the resource ID in the dashboard URL.
Horizon shows many detail pages below a trailing segment, for
example project/networks/ID/detail; a mode for such a resource
sets this to /detail.  The default adds nothing."
  :type 'string
  :group 'openstack)

(defcustom openstack-show-command #'openstack-display
  "Command used by `openstack-display-at-point' to display a resource.
It is called with one argument, the resource ID at point.
Collection modes bind this buffer-locally to their resource's
display command (e.g. `openstack-server-display'), so a row in a
list buffer opens the right kind of show buffer."
  :type 'function
  :group 'openstack)

(defcustom openstack-status-fields '("status" "vm_state" "host_status"
                                     "health_status"
                                     "provisioning_status"
                                     "operating_status")
  "Fields rendered as a status in display buffers.
A value of such a field takes its face from
`openstack-status-faces'; the field name comparison ignores
case."
  :type '(repeat string)
  :group 'openstack)

(defcustom openstack-date-fields '("created_at" "updated_at"
                                   "launched_at" "terminated_at"
                                   "deleted_at" "timestamp")
  "Fields rendered as a date in display buffers.
A value of such a field takes the `openstack-date' face, which
inherits `org-date'; the field name comparison ignores case.
Set this to nil to render dates with the default face."
  :type '(repeat string)
  :group 'openstack)

(defcustom openstack-reference-fields
  '(("subnets" . "subnet")
    ("network_id" . "network")
    ("security_group_ids" . "security-group")
    ("project_id" . "project")
    ("tenant_id" . "project")
    ("domain_id" . "domain")
    ("parent_id" . "project")
    ("owner" . "project")
    ("os-vol-tenant-attr:tenant_id" . "project")
    ("subnet_id" . "subnet")
    ;; Octavia names the resources around a load balancer.
    ("vip_network_id" . "network")
    ("vip_subnet_id" . "subnet")
    ("vip_port_id" . "port")
    ("listeners" . "listener")
    ("pools" . "pool")
    ("loadbalancers" . "load-balancer")
    ("default_pool_id" . "pool")
    ("members" . "member")
    ("healthmonitor_id" . "health-monitor"))
  "Fields whose values name other resources.
Each entry maps a show field name to the resource type of its
values.  The client reports such values as a list of IDs, as a
network lists the `subnets' it owns, or as one ID, as every
resource names its `project_id'.  The show renderer prints a
single ID as a field link and a list of IDs as a section with one
link per item, each with the `openstack-id' face and the
`openstack-id' text property, so RET, a click or `push-button'
opens the referenced resource through the display command that
`openstack-resource-types' holds for its type.  A type without a
display command there signals a `user-error'.  A definition may
override the target type through its `:reference-resolver'
function; the field name comparison ignores case.  A list column
still shows the IDs on one line of text."
  :type '(alist :key-type (string :tag "Field")
                :value-type (string :tag "Type"))
  :group 'openstack)

(defcustom openstack-status-faces
  '(;; Healthy states.
    ("active" . openstack-status-ok)
    ("available" . openstack-status-ok)
    ("in-use" . openstack-status-ok)
    ("healthy" . openstack-status-ok)
    ("up" . openstack-status-ok)
    ("online" . openstack-status-ok)
    ;; Inactive states.
    ("down" . openstack-status-off)
    ("shutoff" . openstack-status-off)
    ("stopped" . openstack-status-off)
    ("paused" . openstack-status-off)
    ("suspended" . openstack-status-off)
    ("shelved" . openstack-status-off)
    ("shelved_offloaded" . openstack-status-off)
    ("offline" . openstack-status-off)
    ("no_monitor" . openstack-status-off)
    ;; States that still change.
    ("build" . openstack-status-pending)
    ("building" . openstack-status-pending)
    ("reboot" . openstack-status-pending)
    ("rebuild" . openstack-status-pending)
    ("resize" . openstack-status-pending)
    ("resizing" . openstack-status-pending)
    ("migrating" . openstack-status-pending)
    ("deleting" . openstack-status-pending)
    ("creating" . openstack-status-pending)
    ("queued" . openstack-status-pending)
    ("saving" . openstack-status-pending)
    ("uploading" . openstack-status-pending)
    ("attaching" . openstack-status-pending)
    ("detaching" . openstack-status-pending)
    ("extending" . openstack-status-pending)
    ("maintenance" . openstack-status-pending)
    ("unknown" . openstack-status-pending)
    ("pending_delete" . openstack-status-pending)
    ("pending_create" . openstack-status-pending)
    ("pending_update" . openstack-status-pending)
    ("draining" . openstack-status-pending)
    ("degraded" . openstack-status-pending)
    ;; Failure states.
    ("error" . openstack-status-error)
    ("error_deleting" . openstack-status-error)
    ("unhealthy" . openstack-status-error)
    ("killed" . openstack-status-error))
  "Faces of the status values in display buffers.
Each entry maps a status value to a face.  The comparison
ignores case, because `RESOURCE show' and `RESOURCE list' spell
the same state differently.  A value missing here keeps the
default face."
  :type '(repeat (cons (string :tag "Status") (symbol :tag "Face")))
  :group 'openstack)

;;; Faces

(defface openstack-status-ok
  '((t :inherit success))
  "Face for a status that needs no attention."
  :group 'openstack)

(defface openstack-status-pending
  '((t :inherit warning))
  "Face for a status that still changes."
  :group 'openstack)

(defface openstack-status-error
  '((t :inherit error))
  "Face for a status that reports a failure."
  :group 'openstack)

(defface openstack-status-off
  '((t :inherit shadow))
  "Face for a status that marks an inactive resource."
  :group 'openstack)

(defface openstack-field-changed
  '((t :inherit highlight))
  "Face for a field whose value changed since the last refresh."
  :group 'openstack)

(defface openstack-field-name
  '((t :inherit font-lock-variable-name-face))
  "Face for the field names of a resource display.
It inherits the font-lock face of variable names, so a theme
that styles code names styles these names too.  Set this face
alone to style the OpenStack displays without touching code
buffers."
  :group 'openstack)

(defface openstack-date
  '((t :inherit org-date))
  "Face for the value of a date field in display buffers.
It inherits `org-date', so a theme that styles Org dates styles
these dates too.  `openstack-date-fields' names the fields that
take this face."
  :group 'openstack)

(defface openstack-id
  '((t :inherit marginalia-number))
  "Face for a resource ID in display buffers.
It inherits `marginalia-number', so a theme that styles
Marginalia numbers styles these IDs too.  The renderers apply it
to the `ID' field of a show buffer, to the `ID' column of a
resource list and to every ID of a field that
`openstack-reference-fields' names."
  :group 'openstack)

(defface openstack-error
  '((t :inherit error))
  "Face for a fetch error, in the buffer, header line or mode line."
  :group 'openstack)


;;; Mode variables

(defvar-local openstack--id nil
  "ID of the OpenStack resource displayed in the current buffer.")
(put 'openstack--id 'permanent-local t)

(defvar-local openstack--origin-buffer nil
  "Buffer to return to with `openstack-pop'.")
(put 'openstack--origin-buffer 'permanent-local t)

(defvar-local openstack--show-parent nil
  "Parent ID of the resource that the current buffer displays.
The client shows some resources through their parent, as
`loadbalancer member show POOL MEMBER' does, so the fetcher of a
definition whose `:show-arguments' names `:parent' reads the ID
here.  `openstack-buffer' fills it from
`openstack--display-parent'.")
(put 'openstack--show-parent 'permanent-local t)

(defvar openstack--display-parent nil
  "Parent ID of the resource that a display command opens.
`openstack-display-at-point' binds it around the display of a row
that sits below its parent, so `openstack-buffer' can record it in
`openstack--show-parent' before the first fetch.  Deliberately not
buffer-local.")

(defvar-local openstack--pending nil
  "In-flight fetch of the current buffer, or nil when idle.
Non-nil while a fetch runs: t when the fetcher returned no
handle, the transport request handle or process object otherwise;
see `openstack-fetch-function'.")
;; `openstack--pending' survives `kill-all-local-variables' (run by
;; `define-derived-mode' when a derived mode supersedes this one) so
;; the new mode can cancel the old mode's fetch.  The cached view
;; below deliberately does not survive: the new mode's renderer must
;; draw its own.
(put 'openstack--pending 'permanent-local t)

(defvar-local openstack--fetch-marker nil
  "Identity marker of the fetch currently in flight.
The callbacks of `openstack--refresh' capture it and drop out
when it no longer matches: a fetch superseded by a mode change
must not render through the new mode's renderer nor clear its
state.")

(defvar-local openstack--refresh-requested nil
  "Non-nil when a refresh was requested while one was already running.
The value is `:force' for a fresh refresh and `:cached' for an
ordinary request.  The request is served as soon as the running
fetch completes, so a manual refresh is never silently swallowed.")

(defvar openstack--refresh-force nil
  "Non-nil while a refresh must bypass the show cache.
Bound dynamically by `openstack--refresh' around the fetcher.")

(defvar-local openstack--last-data nil
  "Data rendered into the current buffer by the last refresh.")

(defvar-local openstack--rendered nil
  "Non-nil once `openstack-render-function' ran in this buffer.")

(defvar openstack--previous-data nil
  "Data rendered into the buffer by the previous refresh.
Bound around rendering by `openstack--refresh-done', so the
renderers can mark the fields whose value changed.  Deliberately
not buffer-local.")

(defvar openstack--previous-index nil
  "Hash table that maps a resource ID of `openstack--previous-data' to its row.
Bound beside `openstack--previous-data' by the render pipeline, so
a table marks the changed cells of a render in one lookup per cell
instead of one scan of every previous row per cell.")

(defvar openstack-state-change-functions nil
  "Abnormal hook run when a refresh changes a status value.
Each function receives a plist with :buffer, :id, :field, :old
and :new.  Add `openstack-notify-state-change' for messages and
desktop notifications.")

(defvar-local openstack--last-fetch-time nil
  "Time of the last fetch of the current buffer as a `float-time'.")

(defvar-local openstack--last-error nil
  "Error condition reported by the last fetch, or nil when none.")

(defvar-local openstack-error-display-function
    #'openstack--display-error-in-header
  "Function that shows the last fetch error in the current buffer.
It receives the error condition, or nil to clear the display.
The default writes the header line; `openstack-list-mode' replaces
it, because the list modes use the header line for the column
labels and report the error in the mode line instead.")

;; Declared here because `openstack--refresh' drops the table and the
;; expansion code that owns it lives in the collection section.
(defvar openstack-list--child-answers)
(defvar openstack-list--children-dropped)

(defvar-local openstack-render-manages-buffer nil
  "Non-nil when `openstack-render-function' prints the whole buffer.
A list-mode or detail renderer prints the buffer and keeps point
itself, so `openstack--refresh-done' must not erase before the call
nor move point after it.  A raw-text renderer, such as the console
log view, leaves this nil.")

(defvar-local openstack-collection nil
  "Non-nil when the buffer displays a collection of resources.
Collections (e.g. a server list) have no single resource ID:
`openstack--id' stays nil, and `openstack-fetch-function' receives
nil as the ID.  The commands that act on one resource read the row
object or its `openstack-id' property, so they apply here as well.
Deliberately not `permanent-local': a mode switch back to a
single-resource view must clear it.")

(defvar openstack-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "c") #'openstack-copy-id)
    (define-key map (kbd "w") #'openstack-open-web)
    (define-key map (kbd "J") #'openstack-json-view)
    ;; Emacs 30 ships two JSON major modes, and a menu or a key that
    ;; runs either one would replace the display buffer.
    (define-key map [remap js-json-mode] #'openstack-json-view)
    (define-key map [remap json-ts-mode] #'openstack-json-view)
    (define-key map (kbd "p") #'openstack-pop)
    (define-key map (kbd "C-c C-n") #'openstack-next-sibling)
    (define-key map (kbd "C-c C-p") #'openstack-previous-sibling)
    (define-key map [mouse-9] #'openstack-next-sibling)
    (define-key map [mouse-8] #'openstack-previous-sibling)
    (define-key map [remap dired-jump] #'openstack-go-to-parent)
    (define-key map [remap dired-up-directory] #'openstack-go-to-parent)
    (define-key map (kbd "RET") #'openstack-display-at-point)
    (define-key map (kbd "o") #'openstack-open-other-window)
    (define-key map [mouse-1] #'openstack--mouse-visit)
    (define-key map [mouse-2] #'openstack-mouse-display-at-point)
    (define-key map (kbd "n") #'magit-section-forward)
    map)
  "Keymap for `openstack-mode'.
This keymap is used as the parent of the keymap installed by
`openstack-mode', which itself is a parent for derived
resource modes.  `q' and `g' are inherited from `special-mode'.
RET and `mouse-2' open the resource at point (a row in a
collection buffer), and `o' opens it in another window.
`dired-jump' and `dired-up-directory' climb one level with
`openstack-go-to-parent', so the keys that walk up a directory
tree walk up the resource hierarchy in these buffers.  \\[openstack-next-sibling] and
\\[openstack-previous-sibling] walk to the next and the previous
resource of the same collection, and the back and forward mouse
buttons run the same two commands.  `list-detail-mode-map'
contributes the detail and fold keys: `TAB' folds the section at
point, `M-n' and `M-p' move between sections, `^' goes to the
parent section and `1' to `4' show that many levels.  `n' stays
`magit-section-forward', `p' keeps `openstack-pop' and `w' opens
the dashboard page.")

(defvar openstack-bookmark-handler 'openstack-bookmark-jump
  "Symbol of the bookmark handler for resource buffers.")

(defconst openstack--saved-id-suffix " ::OpenStack"
  "Suffix appended to the ID in the bookmark record.")

(defun openstack--error-string (err)
  "Return a short message for CLI error condition ERR.
The message carries the client's standard error when it exists,
and falls back to the error message of the condition."
  (declare (side-effect-free t))
  (format "OpenStack error: %s"
          (or (plist-get (cdr err) :stderr)
              (let ((data (cdr err)))
                (and (consp data)
                     (stringp (car data))
                     (car data)))
              (error-message-string err))))

(defun openstack--display-error-in-header (err)
  "Show fetch error ERR in the header line, or clear it when ERR is nil."
  (setq header-line-format
        (and err (propertize (openstack--error-string err)
                             'face 'openstack-error))))


;;; Helper functions

(defun openstack-dashboard-url (id)
  "Return the dashboard URL for resource ID.
ID is a string; the URL is built from
`openstack-web-base-url', `openstack-id-prefix', ID and
`openstack-url-suffix'.  Signal a `user-error' when
`openstack-web-base-url' or `openstack-id-prefix' is nil, because
the resource has no Horizon page.  The Org link export and the
`openstack:' URL handler of `openstack-links.el' call this
function, so every consumer builds the same URL."
  (declare (side-effect-free t))
  (unless (and (stringp openstack-web-base-url)
               (not (string-empty-p openstack-web-base-url))
               (stringp openstack-id-prefix)
               (not (string-empty-p
                     (string-trim openstack-id-prefix "/" "/"))))
    (user-error "No OpenStack dashboard URL is available for this resource"))
  (format "%s/%s/%s%s"
          (string-trim-right openstack-web-base-url "/")
          (string-trim openstack-id-prefix "/" "/")
          id
          openstack-url-suffix))

(defun openstack--buffer-name-for-id (id)
  "Return the display buffer name for resource ID.
The name is `openstack-buffer-name' with ID appended, so distinct
resources do not overwrite each other's buffers."
  (declare (side-effect-free t))
  (format "%s <%s>" openstack-buffer-name id))

(defun openstack--resource-id (&optional errorp)
  "Return the ID of the resource in the current buffer.
Signal an error if ERRORP is non-nil and no ID is set."
  (or openstack--id
      (when errorp
        (user-error "No OpenStack resource ID is set in this buffer"))))

(defun openstack--bookmark-make-record ()
  "Return a bookmark record for the current resource buffer."
  (let ((id (openstack--resource-id t)))
    `(,(concat id openstack--saved-id-suffix)
      ;; The live buffer object must not be stored: bookmark.el
      ;; warns against it (it dies with the session) and the jump
      ;; handler rebuilds the buffer from `openstack-id' anyway.
      (openstack-id . ,id)
      (openstack-mode . ,major-mode)
      (handler . ,openstack-bookmark-handler))))

;;;###autoload
(defun openstack-bookmark-jump (bookmark)
  "Jump to the OpenStack resource described by BOOKMARK.
BOOKMARK is a bookmark record as created by
`openstack--bookmark-make-record'.  The recorded mode renders the
buffer, so a server bookmark comes back as a server buffer; a
record of an older bookmark without a mode opens the base mode."
  (let ((id (bookmark-prop-get bookmark 'openstack-id))
        (mode (bookmark-prop-get bookmark 'openstack-mode)))
    (openstack-display id mode)))


;;; Identifier

(cl-defstruct (openstack-list-row (:include list-row)
                                  (:constructor openstack-list-row-create))
  "Row of an OpenStack collection table.
TYPE is the resource type string, ID the resource ID or the
container name, DATA the parsed hash table of the row, PARENT-ID
names the parent of a child row and SCOPE-PARENT-ID names the
parent that the scope of a top-level row supplies."
  type id data parent-id scope-parent-id)

(cl-defstruct (openstack-list-message-row
               (:include list-row)
               (:constructor openstack-list-message-row-create))
  "Row that shows the placeholder or filter message TEXT."
  text)

(defun openstack-list--list-row-at-point ()
  "Return the OpenStack row at point, or nil.
A loading placeholder resolves to the parent row that owns it; a
message row answers nil because it names no resource."
  (when (and (derived-mode-p 'openstack-list-mode)
             (fboundp 'list-mode-row-at-point))
    (let* ((row (list-mode-row-at-point))
           (row (if (list-row-placeholder-p row)
                    (list-mode-parent-row-at-point)
                  row)))
      (and (openstack-list-row-p row) row))))

(defun openstack--id-property-at-point ()
  "Return the OpenStack resource ID at point, or nil.
Read the row object of a collection first, then the `openstack-id'
text property of a rendered field or row."
  (declare (side-effect-free t))
  (or (when-let* ((row (openstack-list--list-row-at-point)))
        (openstack-list-row-id row))
      (get-char-property (point) 'openstack-id)))

(defun openstack-id-thing ()
  "Return the OpenStack resource ID at point, or nil.
Read the row object or the `openstack-id' text property first,
then a UUID under point.  This function gives the value of the
`openstack-id' THING, so other packages can read an ID through
`thing-at-point'."
  (declare (side-effect-free t))
  (or (openstack--id-property-at-point)
      (thing-at-point 'uuid t)))

(defun openstack-id-bounds ()
  "Return the bounds of the OpenStack resource ID at point, or nil.
The bounds span the list row or the text that carries the
`openstack-id' text property.  Without either the bounds are
those of the UUID under point."
  (declare (side-effect-free t))
  (cond
   ((openstack-list--list-row-at-point)
    (cons (line-beginning-position) (line-end-position)))
   ((let ((id (get-char-property (point) 'openstack-id)))
      (when id
        (let ((start (if (and (> (point) (point-min))
                              (equal id (get-char-property
                                         (1- (point)) 'openstack-id)))
                         (or (previous-single-property-change
                              (point) 'openstack-id nil (point-min))
                             (point-min))
                       (point)))
              (end (if (and (< (point) (point-max))
                            (equal id (get-char-property
                                       (1+ (point)) 'openstack-id)))
                       (or (next-single-property-change
                            (point) 'openstack-id nil (point-max))
                           (point-max))
                     (1+ (point)))))
          (cons start end)))))
   (t (bounds-of-thing-at-point 'uuid))))

(put 'openstack-id 'thing-at-point #'openstack-id-thing)
(put 'openstack-id 'bounds-of-thing-at-point #'openstack-id-bounds)

;;; Resource at point

(defconst openstack--link-regexp "\\`openstack:/*"
  "Regexp that matches the scheme of an `openstack:TYPE/ID' link.
The pattern repeats the scheme of `openstack-url-regexp', because
the optional links layer requires this file and must not be a load
dependency of it.")

(defconst openstack--url-regexp "\\(?:openstack:\\|https?://\\)[^] \t\n\"'<>()[|]+"
  "Regexp that matches a URL that a reader placed as plain text.
The two families are the `openstack:TYPE/ID' link and the dashboard
page that `openstack-dashboard-url' builds.  The excluded
characters cover the delimiters around a URL in prose and in a
markup link, so `[[openstack:server/ID][name]]' yields the URL
alone and not the Org link syntax after it.  A literal `]' leads
the character class because that is where a regexp allows one.")

(defun openstack--dashboard-prefix (type)
  "Return the dashboard path prefix of resource TYPE, or nil.
The value comes from the `:id-prefix' of the definition of TYPE,
with the slashes trimmed.  A nil `:id-prefix' means TYPE has no
core Horizon page."
  (declare (side-effect-free t))
  (when-let* ((prefix (plist-get (openstack-resource-definition type)
                                 :id-prefix)))
    (string-trim prefix "/" "/")))

(defun openstack--dashboard-suffix (type)
  "Return the dashboard path suffix of resource TYPE.
The value comes from the `:url-suffix' of the definition of TYPE."
  (declare (side-effect-free t))
  (or (plist-get (openstack-resource-definition type) :url-suffix) ""))

(defun openstack--dashboard-url-of (type id)
  "Return the dashboard URL of the TYPE resource with ID.
Read `:id-prefix' and `:url-suffix' from the definition of TYPE, so
a reference builds the URL of its own type.  A buffer that already
displays TYPE keeps its buffer-local settings, because a deployment
may override them there.  Without TYPE, use the buffer-local
settings alone through `openstack-dashboard-url'.  An unknown TYPE
signals a `user-error'."
  (declare (side-effect-free t))
  (if (or (null type)
          (equal type (openstack-resource-type-for-mode major-mode)))
      (openstack-dashboard-url id)
    (unless (openstack-resource-definition type)
      (user-error "Unknown OpenStack resource type: %s" type))
    (let ((openstack-id-prefix (openstack--dashboard-prefix type))
          (openstack-url-suffix (openstack--dashboard-suffix type)))
      (openstack-dashboard-url id))))

(defun openstack--dashboard-object (url)
  "Return the (TYPE . ID) pair that dashboard URL names, or nil.
Read the record only: no client call.  The longest `:id-prefix' of
`openstack-resource-types' wins, so the subnets of a network beat
the network itself.  Return nil for a URL outside
`openstack-web-base-url' and for a path that two types share."
  (declare (side-effect-free t))
  (when (and (stringp openstack-web-base-url)
             (not (string-empty-p openstack-web-base-url)))
    (let ((base (string-trim-right openstack-web-base-url "/")))
      (when (and (stringp url)
                 (string-prefix-p (concat base "/") url))
        (let* ((path (string-trim-left (substring url (length base)) "/"))
               (best nil)
               (best-length -1)
               (ambiguous nil))
          (dolist (type (mapcar #'car openstack-resource-types))
            (when-let* ((prefix (openstack--dashboard-prefix type)))
              (let* ((head (if (string-empty-p prefix) ""
                             (concat prefix "/")))
                     (rest (and (string-prefix-p head path)
                                (substring path (length head))))
                     (suffix (openstack--dashboard-suffix type)))
                (when (and rest
                           (not (string-empty-p rest))
                           (string-suffix-p suffix rest)
                           (not (string-search
                                 "/" (substring rest 0 (- (length rest)
                                                          (length suffix))))))
                  (cond ((> (length head) best-length)
                         (setq best (cons type rest)
                               best-length (length head)
                               ambiguous nil))
                        ((= (length head) best-length)
                         (setq ambiguous t)))))))
          (when (and best (not ambiguous))
            (let ((id (cdr best))
                  (suffix (openstack--dashboard-suffix (car best))))
              (cons (car best)
                    (substring id 0 (- (length id)
                                       (length suffix)))))))))))

(defun openstack--link-object (url)
  "Return the (TYPE . ID) pair that the `openstack:' URL URL names.
A URL with the ID alone yields a nil TYPE, which
`openstack-open-id' resolves through the cache."
  (declare (pure t) (side-effect-free t))
  (save-match-data
    (when (and (stringp url) (string-match openstack--link-regexp url))
      (let* ((path (substring url (match-end 0)))
             (slash (string-search "/" path)))
        (if slash
            (cons (substring path 0 slash) (substring path (1+ slash)))
          (cons nil path))))))

(defun openstack--url-object (url)
  "Return the (TYPE . ID) pair that URL names, or nil.
URL is an `openstack:TYPE/ID' link or a dashboard page that
`openstack-dashboard-url' builds."
  (declare (side-effect-free t))
  (or (openstack--link-object url)
      (openstack--dashboard-object url)))

(defun openstack--url-at-point ()
  "Return the URL text at point, or nil.
Read a URL that a reader placed as plain text in any buffer, such
as an `openstack:TYPE/ID' link in a message or a dashboard page in
a log line.  Return nil when point stands outside the URL."
  (declare (side-effect-free t))
  (save-excursion
    (save-match-data
      (let ((origin (point))
            (end (line-end-position))
            found)
        (goto-char (line-beginning-position))
        (while (and (not found)
                    (re-search-forward openstack--url-regexp end t))
          (when (<= (match-beginning 0) origin (match-end 0))
            (setq found (replace-regexp-in-string
                         "[.,;:!?]+\\'" ""
                         (buffer-substring-no-properties
                          (match-beginning 0) (match-end 0))))))
        found))))

(defun openstack--property-object ()
  "Return (TYPE ID property) from the row or text properties at point.
A collection row carries its type and ID on the row object."
  (if-let* ((row (openstack-list--list-row-at-point)))
      (list (openstack-list-row-type row)
            (openstack-list-row-id row)
            'property)
    (let* ((line (and openstack-collection (line-beginning-position)))
           (id (or (openstack--id-property-at-point)
                   (and line (get-text-property line 'openstack-id)))))
      (when id
        (list (or (get-char-property (point) 'openstack-ref-type)
                  (and line (get-text-property line 'openstack-ref-type)))
              id
              'property)))))

(defun openstack--point-object ()
  "Return (TYPE ID SOURCE) of the OpenStack resource at point, or nil.
SOURCE is `property' for a text property, `buffer' for the display
buffer and `url' for a URL.  The text property wins, because it
names the resource that the reader sees, and the identity of the
display buffer serves next."
  (let ((property (openstack--property-object))
        (buffer-type (openstack-resource-type-for-mode major-mode)))
    (cond
     ((and property (car property)) property)
     (property (list buffer-type (nth 1 property) 'property))
     (openstack--id (list buffer-type openstack--id 'buffer))
     ((when-let* ((url (openstack--url-at-point)))
        (when-let* ((object (openstack--url-object url)))
          (list (car object) (cdr object) 'url)))))))

(defvar openstack-list--scope)

(defun openstack--object-parent (type)
  "Return the parent ID of the resource of TYPE at point, or nil.
A child row of a collection table carries its parent in its row
object.  A row of a scoped table sits below the parent of the
table, so the scope names the parent when it holds the parent type
of TYPE."
  (declare (side-effect-free t))
  (or (when-let* ((row (openstack-list--list-row-at-point)))
        (openstack-list-row-parent-id row))
      (get-char-property (point) 'openstack-ref-parent)
      (and openstack-collection
           (get-text-property (line-beginning-position)
                              'openstack-ref-parent))
      (and openstack-collection
           type
           (let ((scope openstack-list--scope))
             (and scope
                  (equal (plist-get scope :type)
                         (openstack-resource-parent-type type))
                  (plist-get scope :id))))))

(defun openstack--object-at-point (&optional type)
  "Return (TYPE ID SOURCE) of the OpenStack resource at point, or nil.
TYPE, when non-nil, names the wanted resource type.  A target of
another type signals a `user-error', because a silent fallback
would act on a different resource than point names."
  (when-let* ((object (openstack--point-object)))
    (when (and type (car object) (not (equal (car object) type)))
      (user-error "Point names a %s, not a %s" (car object) type))
    object))

;;; Commands

(defun openstack--display-resource (type id)
  "Display the OpenStack resource of TYPE with ID.
TYPE nil opens the resource through `openstack-show-command'.  A
known TYPE opens through its registered display command; a missing
or unknown command signals a `user-error'."
  (let ((entry (and type (openstack-resource-type type))))
    (cond
     ((null type) (funcall openstack-show-command id))
     (entry
      (let ((display (nth 2 entry)))
        (unless display
          (user-error "No display command for resource type %s" type))
        (funcall display id)))
     (t (user-error "No display command for resource type %s" type)))))

(defun openstack--mouse-visit (event)
  "Move point to mouse EVENT and follow the value or button there.
An ordinary field keeps only the new point."
  (interactive "e" openstack-mode)
  (mouse-set-point event)
  (cond
   ((list-value-at-point)
    (list-detail-visit-value))
   ((button-at (point))
    (push-button (point)))))

(defun openstack-render-default (id data)
  "Insert the default display of resource ID with DATA.
The default renderer prints the detail map of DATA with no leading
field order.  This is the default value of `openstack-render-function';
derived modes provide their own renderer by setting that variable."
  (openstack--render-detail
   (openstack-detail-row-create
    :key id
    :id id
    :data data)))

(defun openstack-fetch-default (_id success-fn _error-fn)
  "Fetch nothing and complete immediately with nil data.
This is the default value of `openstack-fetch-function'; derived
resource modes provide their own fetcher to pull resource data
with `openstack-cli-async-request'.  SUCCESS-FN is called with
nil; ERROR-FN is unused."
  (funcall success-fn nil))

;;; Reading resources

(defcustom openstack-read-annotation-fields '("Status" "Size" "Flavor")
  "List row fields that annotate an ID in the completion prompt.
The prompt shows the values of these fields, in this order, next
to the candidate that names the row.  A field that the row does
not hold stays out of the annotation."
  :type '(repeat string)
  :group 'openstack)

(defvar openstack-read-id-history nil
  "History of the OpenStack ID prompts.
Every prompt of `openstack-read-id' shares it, so `M-p' recalls
the ID that the user opened last.")

(defvar openstack-read-resource-history nil
  "History of the prompt that reads any OpenStack resource.")

(defvar openstack-read-type-history nil
  "History of the prompt that reads an OpenStack resource type.
`openstack-links' reads a type for an `openstack:' link with it, so
a hand-written prompt shares the answers of the link prompt.")

(defun openstack-read--row-label (row)
  "Return the completion label of list ROW.
A named row labels as \"name (id)\"; an unnamed row labels by ID."
  (declare (side-effect-free t))
  (let ((id (openstack-resource-row-id row))
        (name (openstack-resource-name row)))
    (if (and (stringp name)
             (not (string-empty-p name))
             (not (equal name id)))
        (format "%s (%s)" name id)
      id)))

(defun openstack-read--choices-with-rows (type)
  "Return completion candidates of resource TYPE as (LABEL . ROW).
The label names the row, and the value keeps the row itself, so
an annotation reads the row that the user sees and no cache
lookup runs per candidate."
  (declare (side-effect-free t))
  (cl-loop for row in (openstack-resource-list-cached type)
           for id = (openstack-resource-row-id row)
           when id
           collect (cons (openstack-read--row-label row) row)))

(defun openstack-read-choices (type)
  "Return completion candidates of resource TYPE as (LABEL . ID)."
  (declare (side-effect-free t))
  (mapcar (lambda (choice)
            (cons (car choice)
                  (openstack-resource-row-id (cdr choice))))
          (openstack-read--choices-with-rows type)))

(defun openstack-read--category (type)
  "Return the completion category symbol of resource TYPE.
Every type gets its own category, so `completion-category-overrides'
and a completion UI that reads categories treat the servers, the
volumes and the images as different kinds of object."
  (declare (pure t) (side-effect-free t))
  (intern (format "openstack-%s" type)))

(defun openstack-read--any-choices ()
  "Return completion candidates of every cached resource type.
Each candidate is (LABEL . PLIST), where PLIST holds :type, :id and
:row.  The label names the type first, so a server, a volume and a
container with the same name stay apart."
  (declare (side-effect-free t))
  (let (choices)
    (dolist (type (mapcar #'car openstack-resource-types)
                 (nreverse choices))
      (dolist (choice (openstack-read--choices-with-rows type))
        (let ((id (openstack-resource-row-id (cdr choice))))
          (when id
            (push (cons (format "%s %s" type (car choice))
                        (list :type type :id id :row (cdr choice)))
                  choices)))))))

(defun openstack-read--any-choices-table (choices)
  "Return a completion table over CHOICES of every resource type.
CHOICES is a list of (LABEL . PLIST) pairs.  The table answers the
`metadata' action with the annotation function of the row of each
choice and with one category, because the prompt mixes the types."
  (declare (side-effect-free t))
  (lambda (string predicate action)
    (if (eq action 'metadata)
        `(metadata (category . openstack-resource)
                   (annotation-function
                    . ,(lambda (candidate)
                         (let ((choice (assoc candidate choices)))
                           (when choice
                             (let ((row (plist-get (cdr choice) :row)))
                               (when row
                                 (openstack-read--annotation row))))))))
      (complete-with-action action choices string predicate))))

(defun openstack-read--annotation (row)
  "Return the annotation string of list ROW, or nil.
The string holds the values of `openstack-read-annotation-fields'
that ROW provides, separated by a comma."
  (declare (side-effect-free t))
  (when (hash-table-p row)
    (let (values)
      (dolist (field openstack-read-annotation-fields)
        (let ((value (openstack-resource-field row field)))
          (when (and (stringp value) (not (string-empty-p value)))
            (push value values))))
      (when values
        (concat "  " (mapconcat #'identity (nreverse values) ", "))))))

(defun openstack--collection-rows (type)
  "Return the cached rows of resource TYPE as list-mode rows.
Signal a client failure as a message and an empty list, so the
prompt still accepts a raw ID."
  (condition-case err
      (openstack-list--raw-rows-to-list
       type (openstack-resource-list-cached type))
    (error
     (message "%s" (error-message-string err))
     nil)))

(defun openstack--collection-row-label (row _context)
  "Return the completion label of the OpenStack list ROW."
  (let* ((data (openstack-list-row-data row))
         (id (openstack-list-row-id row)))
    (or (and (hash-table-p data)
             (openstack-read--row-label data))
        id)))

(defun openstack--collection-annotation (row _context)
  "Return the completion annotation of the OpenStack list ROW."
  (openstack-read--annotation (openstack-list-row-data row)))

(defun openstack--collection-resolve (type input)
  "Return a list row of resource TYPE for raw INPUT."
  (openstack-list-row-create
   :key (list type input)
   :type type
   :id input
   :data nil))

(defun openstack--collection-open (type context)
  "Display the collection table of resource TYPE for CONTEXT.
CONTEXT is a plist with :arg, the prefix argument, and :scope, the
parent scope plist that `openstack-go-to-parent' builds."
  (let* ((definition (openstack--definition-or-error type))
         (list-mode (plist-get definition :list-mode))
         (list-buffer-name (symbol-value
                            (plist-get definition :list-buffer-name)))
         (arg (plist-get context :arg))
         (scope (plist-get context :scope))
         (buffer-name (if scope
                          (openstack-list--scope-buffer-name
                           list-buffer-name scope)
                        list-buffer-name))
         (buf (get-buffer-create buffer-name))
         (origin (current-buffer)))
    (with-current-buffer buf
      (funcall list-mode)
      (setq-local openstack-list--prefix-arguments
                  (and arg (plist-get definition :list-prefix-arguments)))
      (setq-local openstack-list--scope scope)
      (setq-local openstack--origin-buffer origin)
      (openstack--refresh))
    (pop-to-buffer buf)))

(defun openstack--collection (type)
  "Return the `list-collection' of OpenStack resource TYPE.
The collection reads the cached `RESOURCE list' rows for
completion, labels and annotates them as the ID prompt does,
resolves a raw ID to a list row, visits a resource through the
row's `list-row-visit' method and opens the type's table."
  (list-collection-create
   :name (intern (format "OpenStack %s" type))
   :category (openstack-read--category type)
   :history 'openstack-read-id-history
   :rows (lambda (_context) (openstack--collection-rows type))
   :label #'openstack--collection-row-label
   :annotation #'openstack--collection-annotation
   :resolve (lambda (input _context)
              (openstack--collection-resolve type input))
   :open (lambda (context)
           (openstack--collection-open type context))))

;;;###autoload
(defun openstack-read-id (type &optional prompt)
  "Read the ID of an OpenStack resource of TYPE.
PROMPT defaults to a message naming TYPE.  Offer the names of the
cached `RESOURCE list' rows, so the user picks \"web-1 (UUID)\"
instead of a bare UUID.  Annotate each candidate with the fields
of `openstack-read-annotation-fields', and announce the category
`openstack-read--category' names for TYPE, so a completion UI
sorts and annotates the candidates of one type together.  The
prompt keeps its answers in `openstack-read-id-history'.  A raw
ID typed at the prompt wins, and a client failure falls back to a
plain prompt."
  (openstack-list-row-id
   (list-collection-read-row
    (openstack--collection type)
    (or prompt (format "OpenStack %s ID: " type)))))

;;;###autoload
(defun openstack-read-resource (&optional prompt)
  "Read any OpenStack resource from the cached lists.
PROMPT defaults to \"OpenStack resource: \".  Every candidate names
its resource type, the name of the resource and its ID, so one
prompt opens a server, a volume or a subnet without naming a type
first.  Annotate each candidate with the fields of
`openstack-read-annotation-fields'.  Return a plist with :type and
:id.  A typed ID that no candidate names resolves its type through
`openstack-resource-cached-type', which reads the cache only."
  (let* ((choices (openstack-read--any-choices))
         (answer (completing-read (or prompt "OpenStack resource: ")
                                  (openstack-read--any-choices-table choices)
                                  nil nil nil
                                  'openstack-read-resource-history)))
    (if-let* ((choice (cdr (assoc answer choices))))
        (list :type (plist-get choice :type)
              :id (plist-get choice :id))
      (let ((type (and (not (string-empty-p answer))
                       (openstack-resource-cached-type answer))))
        (unless type
          (user-error "No OpenStack resource named %s" answer))
        (list :type type :id answer)))))

;;;###autoload
(defun openstack-read-refresh (&optional type)
  "Refill the cache of `RESOURCE list' rows.
With TYPE, refresh only the rows of that type; otherwise refresh
every type in `openstack-resource-types'."
  (interactive)
  (let ((types (if type
                   (list type)
                 (mapcar #'car openstack-resource-types))))
    (openstack-resource-invalidate type)
    (dolist (one types)
      (openstack-resource-list-cached one))
    (message "Refreshed the OpenStack cache of %s"
             (mapconcat #'identity types ", "))))

;;;###autoload
(defun openstack-open-id (id &optional type)
  "Display the OpenStack resource with ID.
TYPE names the resource type of ID.  Without TYPE, resolve it
through `openstack-resource-cached-type', which reads the cache
only.  Interactive use reads any cached resource through
`openstack-read-resource', so one prompt opens a server, a volume
or a subnet.  Signal `user-error' for an unknown TYPE and for an
ID that no cached type holds.  Run `openstack-read-refresh' to
fill the cache when the cloud holds the ID."
  (interactive
   (let ((resource (openstack-read-resource)))
     (list (plist-get resource :id) (plist-get resource :type))))
  (let ((type (or type (openstack-resource-cached-type id))))
    (unless type
      (user-error "Unknown OpenStack resource ID: %s; %s"
                  id "run M-x openstack-read-refresh"))
    (openstack--display-resource type id)))

;; The client prints field names in lower case for `RESOURCE show'
;; and in title case for `RESOURCE list', so the status helpers
;; compare names and values without case.

(defun openstack--status-field-p (field)
  "Return non-nil when FIELD holds a status value."
  (declare (side-effect-free t))
  (cl-some (lambda (name) (string-equal-ignore-case name field))
           openstack-status-fields))

(defun openstack--status-face (field value)
  "Return the status face of FIELD with VALUE, or nil.
Only a field named in `openstack-status-fields' takes a face, and
`openstack-status-faces' supplies it."
  (declare (side-effect-free t))
  (when (and (stringp value) (openstack--status-field-p field))
    (cdr (assoc-string value openstack-status-faces t))))

(defun openstack--field-changed-p (field value)
  "Return non-nil when FIELD holds a VALUE other than last render."
  (declare (side-effect-free t))
  (and openstack--previous-data
       (hash-table-p openstack--previous-data)
       (not (openstack--data-equal-p
             value (gethash field openstack--previous-data)))))

(defun openstack--date-field-p (field)
  "Return non-nil when FIELD holds a date value.
The client spells a list column with spaces where `RESOURCE show'
uses underscores, so both spellings match."
  (declare (side-effect-free t))
  (let ((name (string-replace " " "_" field)))
    (cl-some (lambda (other) (string-equal-ignore-case other name))
             openstack-date-fields)))

(defun openstack--date-time (field value)
  "Return date FIELD VALUE as an Emacs time value, or nil."
  (when (and (openstack--date-field-p field)
             (stringp value)
             (not (string-empty-p value)))
    (ignore-errors (date-to-time value))))

(defun openstack--id-field-p (field)
  "Return non-nil when FIELD names the ID of the resource.
`RESOURCE show' spells the field `id' and `RESOURCE list' spells
the column `ID', so the comparison ignores case."
  (declare (pure t) (side-effect-free t))
  (string-equal-ignore-case field "id"))

(defun openstack--reference-type (field &optional type value data)
  "Return the resource type that the values of FIELD name, or nil.
TYPE, VALUE and DATA describe the current resource.  A
`:reference-resolver' of TYPE may override the mapped type of
`openstack-reference-fields', which stays the fallback.  The field
name comparison ignores case and treats spaces as underscores."
  (let ((mapped (cdr (assoc-string (string-replace " " "_" field)
                                   openstack-reference-fields t))))
    (or (and mapped type
             (when-let* ((resolver
                          (plist-get (openstack-resource-definition type)
                                     :reference-resolver)))
               (funcall resolver field value data)))
        mapped)))

(defun openstack--cell-face (field value changed)
  "Return the face list for FIELD with VALUE.
CHANGED marks a value that differs from the previous refresh, so
a status, ID or date face and the change face combine."
  (declare (side-effect-free t))
  (let ((special (or (openstack--status-face field value)
                     (and (openstack--id-field-p field)
                          'openstack-id)
                     (and (stringp value)
                          (openstack--date-field-p field)
                          'openstack-date))))
    (cond ((and changed special)
           (list 'openstack-field-changed special))
          (changed 'openstack-field-changed)
          (special special))))

(defun openstack--row-match (rows row)
  "Return the row of ROWS that carries the same ID as ROW, or nil.
ROWS is `openstack--previous-data' when the render pipeline bound
it, which also binds its ID index in `openstack--previous-index'."
  (declare (side-effect-free t))
  (when-let* ((id (and (hash-table-p row)
                       (openstack--hash-field row "id"))))
    (let ((index (and (eq rows openstack--previous-data)
                      openstack--previous-index)))
      (if index
          (gethash id index)
        (cl-find-if (lambda (other)
                      (and (hash-table-p other)
                           (equal id (openstack--hash-field other "id"))))
                    rows)))))

(defun openstack--row-index (rows)
  "Return a hash table that maps the ID of each row of ROWS to that row.
A row without an ID field stays out of the index, so a collection
that has no IDs, such as the Swift containers, matches no row."
  (declare (side-effect-free t))
  (let ((index (make-hash-table :test #'equal)))
    (dolist (row rows index)
      (when (hash-table-p row)
        (when-let* ((id (openstack--hash-field row "id")))
          (puthash id row index))))))

(defun openstack--row-status-changes (old-row row)
  "Return the status changes of OLD-ROW that ROW now shows.
Each element is a list of ID, FIELD, old value and new value."
  (declare (side-effect-free t))
  (let ((id (or (and (hash-table-p row) (openstack--hash-field row "id"))
                openstack--id)))
    (cl-loop for field in openstack-status-fields
             for old = (and (hash-table-p old-row)
                            (openstack--hash-field old-row field))
             for new = (and (hash-table-p row)
                            (openstack--hash-field row field))
             when (and (stringp old) (stringp new)
                       (not (string-equal old new)))
             collect (list id field old new))))

(defun openstack--status-changes (previous data)
  "Return the status changes between PREVIOUS and DATA.
PREVIOUS and DATA are the results of two consecutive refreshes: a
hash table for a resource buffer, a list of rows for a collection
buffer.  Each element is a list of ID, FIELD, old value and new
value."
  (declare (side-effect-free t))
  (cond
   ((and (hash-table-p previous) (hash-table-p data))
    (openstack--row-status-changes previous data))
   ((and (listp previous) (listp data))
    (let (changes)
      (dolist (row (cl-remove-if-not #'hash-table-p data)
                   (nreverse changes))
        (when-let* ((old-row (openstack--row-match previous row)))
          (dolist (change (openstack--row-status-changes old-row row))
            (push change changes))))))))

(defun openstack--notify-state-changes (data previous)
  "Run `openstack-state-change-functions' for the changes in DATA.
PREVIOUS holds the data of the last render.  Every status value
that differs calls the hook once, with the buffer, the resource
ID, the field and the old and the new value."
  (dolist (change (openstack--status-changes previous data))
    (pcase-let ((`(,_ ,field ,old ,new) change))
      (run-hook-with-args 'openstack-state-change-functions
                          :buffer (current-buffer)
                          :id (car change)
                          :field field
                          :old old
                          :new new))))

(defun openstack-notify-state-change (&rest plist)
  "Report one OpenStack state change from PLIST.
PLIST carries :buffer, :id, :field, :old and :new, as the
`openstack-state-change-functions' hook passes them.  Print a
message and, on a graphical display, send a desktop
notification."
  (let ((id (plist-get plist :id))
        (field (plist-get plist :field))
        (old (plist-get plist :old))
        (new (plist-get plist :new)))
    (message "OpenStack %s: %s %s to %s" id field old new)
    (when (display-graphic-p)
      (ignore-errors
        (notifications-notify
         :title (format "OpenStack %s %s" field new)
         :body (format "%s changed from %s to %s" id old new))))))

(defun openstack--transitional-state-p (state)
  "Return non-nil when STATE still changes."
  (declare (side-effect-free t))
  (and (stringp state)
       (cl-some (lambda (name) (string-equal-ignore-case name state))
                openstack-transitional-states)))

(defun openstack--transitional-row-p (row)
  "Return non-nil when a status field of ROW still changes."
  (declare (side-effect-free t))
  (and (hash-table-p row)
       (cl-some (lambda (field)
                  (openstack--transitional-state-p
                   (openstack--hash-field row field)))
                openstack-status-fields)))

(defun openstack--transitional-p (data)
  "Return non-nil when DATA holds a status that still changes.
DATA is the hash table of a resource or the list of rows of a
collection."
  (declare (side-effect-free t))
  (cond
   ((hash-table-p data) (openstack--transitional-row-p data))
   ((listp data) (cl-some #'openstack--transitional-row-p data))
   (t nil)))

(defun openstack--refresh-delay ()
  "Return the seconds to wait before the next automatic refresh.
A buffer with a status from `openstack-transitional-states' polls
every `openstack-refresh-fast-interval' seconds, up to the upper
bound of `openstack-refresh-interval'."
  (declare (side-effect-free t))
  (if (openstack--transitional-p openstack--last-data)
      (min openstack-refresh-fast-interval openstack-refresh-interval)
    openstack-refresh-interval))

(defun openstack-list--cancel-children ()
  "Cancel the in-flight child fetches of the current collection buffer."
  (when (hash-table-p openstack-list--child-answers)
    (maphash (lambda (_key state)
               (when-let* ((handle (plist-get state :process)))
                 (openstack-resource-cancel handle)))
             openstack-list--child-answers)))

(defun openstack--refresh (&optional force)
  "Fetch fresh data for the current buffer and render it.
Runs `openstack-fetch-function' with the resource ID and the two
callbacks that finish the refresh; the fetch may complete later
and must then call exactly one of them.  Collection buffers (see
`openstack-collection') refresh without an ID: their fetcher
receives nil.  Nothing happens when neither an ID nor the
collection flag is set.  With FORCE, bypass the show cache and
ask the client.  A refresh requested while a fetch is already in
flight is remembered and served when that fetch completes.  A
fetcher that signals counts as a failed fetch; when the fetcher
returns a handle, it is remembered so `openstack--kill-pending'
can cancel it."
  (when openstack-collection
    ;; A refresh reads the cloud again, so the child rows of an
    ;; expanded row go as well.  Remember an expanded table so an
    ;; equal top-level answer still rebuilds the rows and fetches them.
    (when (or (and (hash-table-p openstack-list--child-answers)
                   (> (hash-table-count openstack-list--child-answers) 0))
              (and (derived-mode-p 'openstack-list-mode)
                   (cl-some (lambda (row)
                              (and (openstack-list-row-p row)
                                   (list-row-expanded row)))
                            list-mode-rows)))
      (setq-local openstack-list--children-dropped t))
    (openstack-list--cancel-children)
    (setq-local openstack-list--child-answers nil))
  (cond
   ((and (null openstack--id) (not openstack-collection)) nil)
   (openstack--pending
    ;; A manual refresh during a running fetch must not be lost.
    (setq openstack--refresh-requested
          (if (or force (eq openstack--refresh-requested :force))
              :force
            :cached)))
   (t
    (let* ((buf (current-buffer))
           (id openstack--id)
           (marker (list nil))
           (settled nil))
      (setq openstack--pending t
            openstack--fetch-marker marker)
      (let ((handle
             (let ((openstack--refresh-force force))
               (condition-case thrown
                   (funcall openstack-fetch-function
                            id
                            (lambda (data)
                              ;; Settled before done: `openstack--refresh-done'
                              ;; clears `openstack--pending', and the setq below
                              ;; must not resurrect it.
                              (setq settled t)
                              (openstack--refresh-done buf marker id data nil))
                            (lambda (err)
                              (setq settled t)
                              (openstack--refresh-done buf marker id nil err)))
                 (error
                  ;; A fetcher that signals must not freeze the buffer.
                  (setq settled t)
                  (openstack--refresh-done buf marker id nil thrown)
                  nil)))))
        (when (eq openstack--fetch-marker marker)
          (setq openstack--pending (and (not settled) (or handle t)))))))))

;;; JSON view

(defvar-local openstack--json-buffer nil
  "JSON view buffer linked to this display buffer.
`openstack-json-view' sets it, and `openstack--refresh-done'
redraws the linked buffer after a fetch.")

(defvar-local openstack-json--source nil
  "OpenStack display buffer whose last fetch this JSON buffer shows.")

(defvar openstack-json-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "q") #'quit-window)
    map)
  "Keymap for `openstack-json-mode'.")

(defun openstack-json--buffer-name (source)
  "Return the JSON view buffer name for SOURCE."
  (declare (side-effect-free t))
  (format "%s JSON" (buffer-name source)))

(defun openstack-json--string (data &optional collection)
  "Return DATA as pretty printed JSON text.
COLLECTION marks DATA that a collection fetch returned, whose
empty nil result prints as an empty JSON array."
  (declare (side-effect-free t))
  (with-temp-buffer
    (if (and collection (null data))
        (insert "[]")
      (when data
        (insert (json-encode data))
        (json-pretty-print-buffer)))
    (buffer-string)))

(defun openstack-json--render (data &optional collection)
  "Replace the current buffer with DATA as pretty printed JSON.
COLLECTION marks DATA that a collection fetch returned, whose
empty nil result prints as an empty JSON array."
  (let ((inhibit-read-only t))
    (erase-buffer)
    (insert (openstack-json--string data collection))
    (goto-char (point-min))
    ;; A read-only view has nothing to save: keep the buffer out of
    ;; the modification state, so exiting asks no question.
    (set-buffer-modified-p nil)))

(defun openstack-json--redraw (source)
  "Redraw the JSON view linked to SOURCE from its last fetch."
  (when-let* ((json (buffer-local-value 'openstack--json-buffer source)))
    (when (buffer-live-p json)
      (with-current-buffer json
        (when (eq openstack-json--source source)
          (openstack-json--render
           (buffer-local-value 'openstack--last-data source)
           (buffer-local-value 'openstack-collection source)))))))

(defun openstack-json--revert (&rest _args)
  "Redraw the current JSON buffer from its OpenStack display buffer."
  (when (buffer-live-p openstack-json--source)
    (openstack-json--render
     (buffer-local-value 'openstack--last-data openstack-json--source)
     (buffer-local-value 'openstack-collection openstack-json--source))))

(define-derived-mode openstack-json-mode js-json-mode "OpenStack JSON"
  "Major mode for the JSON view of an OpenStack buffer.
The buffer shows the last fetch result of the OpenStack display
buffer in `openstack-json--source' as pretty printed JSON.  It
is read-only; `openstack-json-view' creates it, and a refresh of
the display buffer redraws it."
  :group 'openstack
  :interactive nil
  (openstack--detach-directory)
  (setq-local revert-buffer-function #'openstack-json--revert)
  (setq buffer-read-only t))

;;;###autoload
(defun openstack-json-view ()
  "Show the JSON data behind the current OpenStack buffer.
The new buffer holds the pretty printed JSON of the last fetch of
this buffer, whether it displays a resource or a collection.
The command reuses the buffer it created before: a second call
switches to that buffer instead of making another one, and a
refresh of this buffer redraws it."
  (interactive nil openstack-mode openstack-list-mode)
  (unless (derived-mode-p 'openstack-mode 'openstack-list-mode)
    (user-error "Not an OpenStack buffer"))
  (unless openstack--rendered
    (user-error "No OpenStack data to show yet"))
  (let* ((source (current-buffer))
         (name (openstack-json--buffer-name source))
         (buffer (get-buffer name)))
    (if (and (buffer-live-p buffer)
             (with-current-buffer buffer
               (eq major-mode 'openstack-json-mode)))
        (with-current-buffer buffer
          (unless (eq openstack-json--source source)
            (setq-local openstack-json--source source)
            (openstack-json--render
             (buffer-local-value 'openstack--last-data source)
             (buffer-local-value 'openstack-collection source))))
      (setq buffer (get-buffer-create (generate-new-buffer-name name)))
      (with-current-buffer buffer
        (openstack-json-mode)
        (setq-local openstack-json--source source)
        (openstack-json--render
         (buffer-local-value 'openstack--last-data source)
         (buffer-local-value 'openstack-collection source))))
    (setq-local openstack--json-buffer buffer)
    (pop-to-buffer buffer)))

;;; Point keeping

(defun openstack--export-file-name ()
  "Return the default file name of a JSON export.
The name holds the resource type and the ID, or `list' for a
collection buffer."
  (declare (side-effect-free t))
  (let ((type (or (openstack-resource-type-for-mode major-mode)
                  "openstack")))
    (expand-file-name
     (if openstack-collection
         (format "%s-list.json" type)
       (format "%s-%s.json" type (or openstack--id "resource")))
     default-directory)))

;;;###autoload
(defun openstack-export-json (file)
  "Write the last fetch of the current buffer to FILE as JSON.
The text matches the view of `openstack-json-view', so an empty
collection writes `[]'.  FILE defaults to a name built from the
resource type and the ID, or from the type and `list' in a
collection buffer."
  (interactive
   (list (read-file-name "Export OpenStack JSON to: " nil
                         (openstack--export-file-name)))
   openstack-mode openstack-list-mode)
  (unless (derived-mode-p 'openstack-mode 'openstack-list-mode)
    (user-error "Not an OpenStack buffer"))
  (unless openstack--rendered
    (user-error "No OpenStack data to show yet"))
  (write-region (openstack-json--string openstack--last-data
                                        openstack-collection)
                nil file nil 'silent)
  (message "Wrote %s" (abbreviate-file-name file)))

;;; Point keeping

;; A render erases the buffer, so `openstack--refresh-done' records the
;; section of point before the render and restores it after the render.
;; The record names the section and not a buffer position:
;; `magit-section-goto-successor' finds the section of the same ident
;; in the new tree, so a field that appears above point keeps the
;; reader on the same field, and a second window that shows the buffer
;; keeps its own place.  A section that the new render dropped moves
;; point to the start of the buffer.

(defun openstack--point-record (&optional position)
  "Return a record of the line at POSITION, or nil.
POSITION defaults to point.  The record holds the section of the
line, the number of lines from the start of that section to the
line and the column of POSITION.  Return nil when no section
covers POSITION, because then there is no place to keep."
  (declare (side-effect-free t))
  (let ((position (or position (point))))
    (when-let* ((section (magit-section-at position)))
      (list :section section
            :line (- (line-number-at-pos position)
                     (line-number-at-pos (oref section start)))
            :column (- position
                       (save-excursion
                         (goto-char position)
                         (line-beginning-position)))))))

(defun openstack--section-position (record)
  "Return the buffer position that RECORD names, or nil.
The position is where `magit-section-goto-successor' lands for the
section of RECORD, moved down by its recorded line count.  Return
nil when the new tree holds no section of that ident."
  (when (and record (bound-and-true-p magit-root-section))
    (save-excursion
      (when (magit-section-goto-successor (plist-get record :section)
                                          (plist-get record :line)
                                          (plist-get record :column))
        (point)))))

(defun openstack--restore-point (record)
  "Move point to the position that RECORD describes.
A nil RECORD moves point to the start of the buffer, because no
section covered point before the render."
  (goto-char (or (openstack--section-position record) (point-min))))

(defun openstack--window-records ()
  "Return the point record of every other window that shows the buffer.
Every window but the selected one contributes one cons of the
window and its record.  The selected window needs no entry,
because its point is the point of the buffer.  A window whose line
has no identity contributes a nil record."
  (declare (side-effect-free t))
  (let ((buffer (current-buffer))
        (selected (selected-window))
        records)
    (dolist (window (get-buffer-window-list buffer nil t))
      (unless (eq window selected)
        (push (cons window (openstack--point-record (window-point window)))
              records)))
    records))

(defun openstack--restore-window-points (records)
  "Move the point of every window of RECORDS to its recorded line.
A window whose line is gone shows the start of the buffer, and a
dead window stays alone."
  (dolist (record records)
    (let ((window (car record)))
      (when (window-live-p window)
        (set-window-point window
                          (or (openstack--section-position (cdr record))
                              (point-min)))))))

(defun openstack--refresh-done (buf marker id data err)
  "Complete the fetch of BUF marked MARKER for ID with DATA or ERR.
Called by the callbacks of `openstack--refresh'.  ERR is the error
condition of a failed fetch: the last good content stays in the
buffer and the error goes to the buffer's status display (see
`openstack-error-display-function').  Rendering is skipped when
DATA has the same content as the previously rendered data,
keeping point, marks, folds and window start intact.  A render
records the section of point before it erases the buffer and finds
that section again afterwards, so a field that appeared above point
does not carry the reader away; every other window that shows BUF
keeps the line of its own point.  A refresh requested while this
fetch ran is served now.  Do nothing when BUF is already dead or
when MARKER is stale, i.e. when the fetch was superseded while it
ran."
  (when (buffer-live-p buf)
    (with-current-buffer buf
      (when (eq marker openstack--fetch-marker)
        (setq openstack--pending nil
              openstack--fetch-marker nil
              openstack--last-fetch-time (float-time)
              openstack--last-error err)
        (funcall openstack-error-display-function err)
        (let* ((dropped (and openstack-collection
                             openstack-list--children-dropped))
               (same (and openstack--rendered
                          (openstack--data-equal-p data openstack--last-data))))
          (setq-local openstack-list--children-dropped nil)
          (cond
           (err
            (when (and dropped openstack--rendered
                       openstack-render-manages-buffer)
              (let ((openstack--previous-data openstack--last-data)
                    (openstack--previous-index
                     (and (listp openstack--last-data)
                          (openstack--row-index openstack--last-data))))
                (funcall openstack-render-function id openstack--last-data))))
           ((or (not same) dropped)
            (let* ((previous (and openstack--rendered openstack--last-data))
                   (openstack--previous-data previous)
                   (openstack--previous-index
                    (and (listp previous) (openstack--row-index previous))))
              (setq openstack--last-data data
                    openstack--rendered t)
              (if openstack-render-manages-buffer
                  ;; The renderer prints the buffer itself and keeps the
                  ;; position by row identity: no erase, no point move.
                  (funcall openstack-render-function id data)
                (let* ((record (openstack--point-record))
                       (windows (openstack--window-records))
                       (window (get-buffer-window buf 0))
                       (start (and (window-live-p window)
                                   (window-start window))))
                  (let ((inhibit-read-only t))
                    (erase-buffer)
                    ;; The renderer builds a new tree: the old one points
                    ;; into text that no longer exists.
                    (setq magit-root-section nil)
                    (funcall openstack-render-function id data))
                  ;; Showing the root applies the folds that the visibility
                  ;; cache restored while the renderer created sections.
                  ;; The bind keeps that walk itself out of the cache.
                  (when magit-root-section
                    (let ((magit-section-cache-visibility nil))
                      (magit-section-show magit-root-section)))
                  (openstack--restore-point record)
                  (openstack--restore-window-points windows)
                  (when (window-live-p window)
                    (set-window-start window (min start (point-max))))))
              (openstack--notify-state-changes data openstack--previous-data)
              ;; Rendering changed the text, not the user's file: a
              ;; read-only display buffer stays unmodified.
              (set-buffer-modified-p nil)
              (openstack-json--redraw buf)))))
        (when openstack--refresh-requested
          (let ((force (eq openstack--refresh-requested :force)))
            (setq openstack--refresh-requested nil)
            (openstack--refresh force)))))))

(defun openstack--buffer-stale-p (&optional _noconfirm)
  "Return non-nil when the resource display is due for a refresh.
Used as `buffer-stale-function' by `auto-revert-mode'.  A refresh
is due when none ran yet or when the last one is older than the
delay of `openstack--refresh-delay': `openstack-refresh-interval'
seconds, or `openstack-refresh-fast-interval' while a status
still changes.  An in-flight fetch is never interrupted, and with
`openstack-refresh-visible-only' a buffer that no window
displays is never stale."
  (declare (side-effect-free t))
  (and (not openstack--pending)
       (or (not openstack-refresh-visible-only)
           (get-buffer-window (current-buffer) t))
       (or (null openstack--last-fetch-time)
           (>= (- (float-time) openstack--last-fetch-time)
               (openstack--refresh-delay)))))

(defun openstack--kill-pending ()
  "Cancel an in-flight fetch and forget its handle.
Called from `kill-buffer-hook' and when entering the mode: a dead
buffer, or a new fetcher superseding the old one, must not leave
the fetcher's request running."
  (when openstack--pending
    (openstack-resource-cancel openstack--pending))
  (openstack-list--cancel-children)
  (setq openstack--pending nil
        openstack--fetch-marker nil
        openstack--refresh-requested nil))
(put 'openstack--kill-pending 'permanent-local-hook t)

;;;###autoload
(defun openstack-buffer (id &optional mode)
  "Return the display buffer of the OpenStack resource with ID.
The buffer is named by `openstack--buffer-name-for-id' and put into
MODE, defaulting to `openstack-mode'.  Derived modes are entered by
passing their symbol, which activates their specialized fetcher and
renderer (see `openstack-server-display').  The parent ID of
`openstack--display-parent' becomes `openstack--show-parent', so a
resource that the client shows through its parent fetches at
once.  The content is fetched with `openstack-fetch-function' and
rendered with
`openstack-render-function'.  Opening reads the show cache
synchronously: a fresh entry renders at once, and a missing or
stale one waits for the fetch and renders once.  This function
selects no window, so a caller can read the buffer or show it
itself; the command `openstack-display' pops it."
  (let ((buf (get-buffer-create (openstack--buffer-name-for-id id)))
        (origin (current-buffer))
        (parent openstack--display-parent))
    (with-current-buffer buf
      (funcall (or mode #'openstack-mode))
      (setq-local openstack--id id)
      (setq-local openstack--show-parent parent)
      (setq-local openstack--origin-buffer origin)
      (openstack--refresh))
    buf))

;;;###autoload
(defun openstack-display (id &optional mode)
  "Display the OpenStack resource with ID in a dedicated buffer.
The buffer comes from `openstack-buffer', which fetches the content
and keeps it up to date in MODE; this command pops it into a window."
  (interactive "sOpenStack resource ID: ")
  (pop-to-buffer (openstack-buffer id mode)))

;;;###autoload
(defun openstack-copy-id (&optional link)
  "Copy the ID of the OpenStack resource at point to the kill ring.
Point names the resource through a collection row object or the
`openstack-id' text property, the identity of the display buffer,
or an `openstack:TYPE/ID' link or dashboard URL, so the command
serves a detail buffer, a row of a collection table and a link in
any buffer.  With LINK, copy the
`openstack:TYPE/ID' form that the Org link type and the
`openstack:' URL scheme read instead.

With an active region in a collection buffer, copy every selected
row, one per line, in row order."
  (interactive "P")
  (let ((objects (openstack-list--region-objects)))
    (cond
     ((cdr objects)
      (let ((texts (mapcar (lambda (object)
                             (let ((id (nth 1 object))
                                   (type (nth 0 object)))
                               (if (and link type)
                                   (format "openstack:%s/%s" type id)
                                 id)))
                           objects)))
        (kill-new (mapconcat #'identity texts "\n"))
        (message "Copied %d OpenStack resource ID%s" (length texts)
                 (if (= (length texts) 1) "" "s"))))
     (t
      (let ((object (or (car objects) (openstack--object-at-point))))
        (unless object
          (user-error "No OpenStack resource at point"))
        (let ((id (nth 1 object))
              (type (nth 0 object)))
          (if (and link type)
              (let ((text (format "openstack:%s/%s" type id)))
                (kill-new text)
                (message "Copied OpenStack link: %s" text))
            (kill-new id)
            (message "Copied OpenStack resource ID: %s" id))))))))

;;;###autoload
(defun openstack-open-web ()
  "Open the dashboard page of the OpenStack resource at point.
Point names the resource through a collection row object or the
`openstack-id' text property, the identity of the display buffer,
or an `openstack:TYPE/ID' link or dashboard URL, so the command
serves a detail buffer, a row of a collection table and a link in
any buffer.  A reference opens the
page of its own resource type, so the subnets of a network reach
the subnet page.

With an active region in a collection buffer, open the page of
every selected row."
  (interactive)
  (let ((objects (openstack-list--region-objects)))
    (if (cdr objects)
        (progn
          (dolist (object objects)
            (browse-url (openstack--dashboard-url-of (nth 0 object)
                                                     (nth 1 object))))
          (message "Opened %d OpenStack pages" (length objects)))
      (let ((object (or (car objects) (openstack--object-at-point))))
        (unless object
          (user-error "No OpenStack resource at point"))
        (browse-url (openstack--dashboard-url-of (nth 0 object)
                                                 (nth 1 object)))))))

;;;###autoload
(defun openstack-pop ()
  "Pop back to the buffer that displayed the resource."
  (interactive nil openstack-mode)
  (let ((origin openstack--origin-buffer))
    (cond ((buffer-live-p origin)
           (pop-to-buffer origin))
          (t
           (user-error "The origin buffer for this resource is gone")))))

;;;###autoload
(defun openstack-set-id (id)
  "Set the ID of the current buffer's OpenStack resource to ID."
  (interactive "sOpenStack resource ID: " openstack-mode)
  (setq-local openstack--id id)
  (message "Set OpenStack resource ID: %s" id))

;;;###autoload
(defun openstack-display-at-point ()
  "Display the OpenStack resource at point.
Point names the resource through a collection row object or the
`openstack-id' text property, the identity of the display buffer,
or an `openstack:TYPE/ID' link or dashboard URL, so the command
opens a resource from a detail buffer, from a row of a collection
table and from a link in any buffer.  The renderers attach the
property to the ID field line and to the IDs of a
`openstack-reference-fields' field, and collection rows carry their
type and ID on the row object.  A reference carries its resource type in the
`openstack-ref-type' property: when `openstack-resource-types'
holds a display command for that type, this command runs it, so
a subnet opens in a subnet buffer.  Every other target opens with
the buffer-local `openstack-show-command', which a collection mode
binds to its resource's display command, defaulting to
`openstack-display'.  The parent of the target, when point names
one, travels in `openstack--display-parent', so a resource that
the client shows through its parent opens from its table row."
  (interactive nil openstack-mode openstack-list-mode)
  (let ((object (openstack--object-at-point)))
    (unless object
      (user-error "No OpenStack resource at point"))
    (let* ((id (nth 1 object))
           (type (nth 0 object))
           (openstack--display-parent (and type
                                           (openstack--object-parent type))))
      (openstack--display-resource type id))))

;;;###autoload
(defun openstack-mouse-display-at-point (event)
  "Display the OpenStack resource at the position of mouse EVENT.
Like `openstack-display-at-point', but takes the position from
the click, which need not be point."
  (interactive "e" openstack-mode openstack-list-mode)
  (let* ((position (event-end event))
         (window (posn-window position))
         (pos (posn-point position)))
    (with-current-buffer (window-buffer window)
      (save-excursion
        (goto-char pos)
        (openstack-display-at-point)))))

;;;###autoload
(defun openstack-open-other-window ()
  "Display the OpenStack resource at point in another window.
Do what RET does, in a window other than the selected one, as
`dired-find-file-other-window' does: `openstack-display-at-point'
opens a resource from a detail buffer, from a row of a collection
table and from a link in any buffer.  A window that shows the
buffer already is reused, else a new window is split off.

Every display path ends in `pop-to-buffer', so one binding of
`display-buffer-overriding-action' reaches the resource buffer and
the collection buffer that a climb opens."
  (interactive nil openstack-mode openstack-list-mode)
  (let ((display-buffer-overriding-action
         '((display-buffer-reuse-window display-buffer-pop-up-window)
           (inhibit-same-window . t))))
    (openstack-display-at-point)))


;;; Generic resource fetch and render

(defun openstack-show-fetch (type id success-fn error-fn &optional parent-id)
  "Fetch the details of resource TYPE with ID for a display buffer.
TYPE names a key of `openstack-resource-definitions', e.g.
`server' or `volume'.  On an ordinary open, read the show cache
with `openstack-resource-show-cached', which completes
synchronously and renders once.  With `openstack--refresh-force',
fetch with `openstack-resource-show-async' and update the cache
when the answer arrives.  Call SUCCESS-FN with the parsed JSON,
or ERROR-FN with an `openstack-cli-error' condition.  PARENT-ID
fills the `:parent' slot of the `:show-arguments' template of the
definition.  Return the transport request handle of a forced
fetch, so the display machinery can cancel it, and nil when the
answer came from the cache.  Derived resource modes wrap this
with their own type as their `openstack-fetch-function'."
  (if openstack--refresh-force
      (openstack-resource-show-async type id success-fn error-fn parent-id)
    (condition-case err
        (funcall success-fn
                 (openstack-resource-show-cached type id nil parent-id))
      (error (funcall error-fn err)))
    nil))

(defvar-local openstack-value-formatters nil
  "Alist of field name to formatter function for the show renderer.
A formatter converts a field value to display text and wins over
`openstack--format-value'.  Field names compare without case, so
`size' covers both the show field and a list column of that name.
A resource definition sets it through `:value-formatters'.")

(defun openstack--format-size (value)
  "Return byte count VALUE in human readable form.
A digit-only string converts first; a non-numeric VALUE falls back
to `openstack--format-value'."
  (declare (side-effect-free t))
  (let ((number (cond ((numberp value) value)
                      ((and (stringp value)
                            (string-match-p "\\`[0-9]+\\'" value))
                       (string-to-number value)))))
    (if number
        (file-size-human-readable number)
      (openstack--format-value value))))

(defun openstack--plain-list-p (value)
  "Return non-nil when VALUE is a non-empty list of plain values.
A plain value is a string, a number, a boolean or nil.  A list
that holds a hash table or another list stays JSON."
  (declare (pure t) (side-effect-free t))
  (and (consp value)
       (seq-every-p (lambda (item)
                      (or (stringp item) (numberp item)
                          (eq item t) (null item)))
                    value)))

(defun openstack--format-value (value &optional field)
  "Return the display text of one resource field VALUE.
FIELD, when non-nil, looks up a formatter in
`openstack-value-formatters' first, then formats a date field in
local time through `list-format-time'.  Strings and numbers are
shown as they are (an empty string as a dash); booleans and a
list of plain values such as the `tags' of an image print as
text; a field that `openstack-reference-fields' names prints as
links instead; nested lists, hash tables and anything else fall
back to their JSON encoding."
  (declare (side-effect-free t))
  (let ((formatter (and field
                        (cdr (assoc (downcase field)
                                    openstack-value-formatters))))
        (time (and field (openstack--date-time field value))))
    (cond
     (formatter (funcall formatter value))
     (time (list-format-time list-time-default-format time))
     ((null value) "-")
     ((stringp value) (if (string-empty-p value) "-" value))
     ((numberp value) (number-to-string value))
     ((eq value t) "true")
     ((openstack--plain-list-p value)
      (mapconcat #'openstack--format-value value ", "))
     (t (json-encode value)))))

;;; Text buttons

;; An ID in a display buffer is a text button of the type
;; `openstack-object'.  The type carries the mouse face, the follow link
;; rule and the action, so a renderer names no mouse face of its own and
;; the button works with `push-button', `C-h .' and `next-button'.  The
;; mode keymap keeps RET and `mouse-2'.  Button properties are plain
;; symbols here, because `define-button-type' reserves the keyword
;; `:type' and `:supertype' alone.  The type keeps no keymap, because an
;; inherited `button-map' would bind RET and TAB and shadow the mode
;; keymap of a list row.

(defun openstack--button-push (button)
  "Open the OpenStack resource of BUTTON.
A collection buffer opens the row of the table, and every other
buffer opens the resource at point, as `openstack-display-at-point'
documents."
  (when (or (integerp button) (markerp button))
    (goto-char button))
  (openstack-display-at-point))

(defun openstack--button-follow-mouse-1-p (_position)
  "Return non-nil when one click follows the button at POSITION.
A collection buffer keeps the left click for the selection of a
row, so a reader opens a row with RET or the middle button."
  (declare (side-effect-free t))
  (not (derived-mode-p 'openstack-list-mode)))

(define-button-type 'openstack-object
  'action #'openstack--button-push
  'face nil
  'mouse-face 'highlight
  'follow-link #'openstack--button-follow-mouse-1-p
  'keymap nil)

(defun openstack--button-string (text &optional help)
  "Return TEXT as an OpenStack object button.
HELP is the text of the tooltip."
  (declare (pure t) (side-effect-free t))
  (make-text-button text nil :type 'openstack-object 'help-echo help))

;;; Root sections

;; The raw-text console log view writes one root section through
;; `magit-section'.  Resource show buffers print detail maps through
;; `list-mode-detail' and never use this helper.

(defvar-local openstack--buffer-kind 'openstack-show
  "Symbol that names the kind of the current display buffer.
The root section of a raw-text render carries it as its value, so
two buffer kinds that share a value share the fold cache of
`magit-section-visibility-cache'.")

(defun openstack--insert-root (insert-fn)
  "Insert the root section of the current buffer around INSERT-FN.
The value of the section is `openstack--buffer-kind'.  The buffer
inserts once and then only reads, so the section positions need no
marker and a heading never carries a rewritten child count."
  (let ((magit-section-inhibit-markers t)
        (magit-section-show-child-count nil))
    (magit-insert-section (openstack-detail openstack--buffer-kind)
      (funcall insert-fn))))

;;; Detail rows and maps

(cl-defstruct (openstack-detail-row (:include list-row)
                                    (:constructor openstack-detail-row-create))
  "Row that supplies the detail map of one OpenStack show buffer.
TYPE is the resource type string, ID the resource ID, DATA the
parsed show hash table, FIELDS the leading field names,
FORMATTERS the value formatters of the resource definition and
PARENT-ID the parent ID of the resource, if any."
  type id data fields formatters parent-id)

(cl-defstruct (openstack-link (:constructor openstack-link-create))
  "Typed value that prints TEXT and visits an OpenStack resource.
TYPE and ID name the target resource and PARENT is its parent ID,
if the target needs one."
  text type id parent)

(cl-defmethod list-value-text ((value openstack-link))
  "Return the button text of the link VALUE."
  (let ((text (copy-sequence (openstack-link-text value))))
    (put-text-property 0 (length text) 'list-value value text)
    text))

(cl-defmethod list-value-visit ((value openstack-link))
  "Display the OpenStack resource of the link VALUE."
  (let ((openstack--display-parent (openstack-link-parent value)))
    (openstack--display-resource (openstack-link-type value)
                                 (openstack-link-id value))))

(defun openstack--detail-link (text type id parent-id)
  "Return TEXT as a typed link to resource TYPE with ID.
PARENT-ID is the parent ID of the target resource, if any."
  (list-value-text (openstack-link-create
                    :text text :type type :id id :parent parent-id)))

(defun openstack--date-value (field value face)
  "Return date FIELD VALUE as a `list-time' value, or nil.
FACE paints a plain stamp."
  (when-let* ((time (openstack--date-time field value)))
    (list-time-create :time time :face face)))

(defun openstack--detail-text (text face)
  "Return TEXT with FACE under both face properties."
  (if face
      (propertize text 'face face 'font-lock-face face)
    text))

(defun openstack--detail-leaf (field value changed)
  "Return FIELD with VALUE as display text and its face.
CHANGED marks a value that differs from the last refresh."
  (let* ((face (openstack--cell-face field value changed))
         (date (openstack--date-value field value face)))
    (if date
        (list-value-text date)
      (openstack--detail-text
       (openstack--format-value value field) face))))

(defun openstack--detail-reference (field value changed parent-id
                                      target-type)
  "Return reference FIELD with VALUE as a typed link value.
CHANGED marks a value that differs from the last refresh.
PARENT-ID is the parent ID of the referenced resource, if any.
TARGET-TYPE is the resource type of the reference."
  (let* ((id (if (stringp value) value (format "%s" value)))
         (face (if changed
                   '(openstack-field-changed openstack-id)
                 'openstack-id))
         (help (if target-type
                   (format "Open %s %s" target-type id)
                 (format "Open %s" id)))
         (button (openstack--button-string
                  (propertize (openstack--format-value value field)
                              'face face
                              'openstack-id id
                              'openstack-ref-type target-type
                              'openstack-ref-parent parent-id)
                  help)))
    (openstack--detail-link button target-type id parent-id)))

(defun openstack-list--scope-parent-id (type)
  "Return the parent ID that the current table scope gives TYPE.
Return nil when the scope names no parent of TYPE."
  (let ((scope (bound-and-true-p openstack-list--scope)))
    (and type scope
         (equal (plist-get scope :type)
                (openstack-resource-parent-type type))
         (plist-get scope :id))))

(defun openstack--reference-parent-id (target type id)
  "Return the parent resource identity of reference TARGET.
TARGET names the referenced resource type; TYPE names the current
resource type and ID is its ID.  Return ID when TYPE owns TARGET
as a child of the current resource."
  (let* ((parent (and target
                      (plist-get (openstack-resource-definition target)
                                 :parent))))
    (and type id parent
         (equal (plist-get parent :type) type)
         id)))

(defun openstack--detail-references (field value type id data)
  "Return the detail value of reference FIELD with VALUE.
TYPE, ID and DATA describe the current resource, so a child
reference carries it as its parent.  A single ID becomes one link.
A list of IDs becomes a section map whose keys are the links, so
every ID keeps its own line."
  (let* ((changed (openstack--field-changed-p field value))
         (target (openstack--reference-type field type value data))
         (parent-id (openstack--reference-parent-id target type id))
         (values (if (stringp value) (list value) value)))
    (cond
     ((null values) "")
     ((= (length values) 1)
      (openstack--detail-reference field (car values) changed parent-id
                                   target))
     (t
      (mapcar (lambda (item)
                (cons (openstack--detail-reference field item changed
                                                  parent-id target)
                      nil))
              values)))))

(defun openstack--record-list-p (value)
  "Return non-nil when VALUE is a non-empty list of hash tables."
  (declare (pure t) (side-effect-free t))
  (and (listp value) value (seq-every-p #'hash-table-p value)))

(defun openstack--address-list-p (field value)
  "Return non-nil when FIELD names addresses and VALUE holds them.
VALUE is a hash table that maps a network name to a list of
address records, as `openstack server show' reports `addresses'."
  (declare (side-effect-free t))
  (and (hash-table-p value)
       (string-equal-ignore-case field "addresses")))

(defun openstack--address-strings (records)
  "Return the `addr' values of the address RECORDS, sorted.
Return nil when RECORDS is no list of address records or holds no
address."
  (declare (side-effect-free t))
  (when (openstack--record-list-p records)
    (let ((addresses (delq nil
                           (mapcar (lambda (record)
                                     (openstack-resource-field record "addr"))
                                   records))))
      (when addresses
        (sort addresses #'string<)))))

(defun openstack--detail-record-key (key)
  "Return record or property KEY with the field-name face."
  (if (stringp key)
      (openstack--detail-text key 'openstack-field-name)
    key))

(defun openstack--detail-records (records &optional previous)
  "Return RECORDS as a detail section map.
PREVIOUS is the matching record list of the last refresh, or nil.
Each record gets a numbered key, and its keys are sorted and
aligned by the map renderer."
  (let ((keys nil)
        (index 0)
        rows)
    (dolist (record records)
      (maphash (lambda (key _value)
                 (cl-pushnew key keys :test #'equal))
               record))
    (setq keys (sort keys #'string<))
    (dolist (record records)
      (setq index (1+ index))
      (let ((previous-record (and (openstack--record-list-p previous)
                                  (nth (1- index) previous)))
            fields)
        (dolist (key keys)
          (let* ((value (gethash key record))
                 (changed (and value openstack--previous-data
                               (not (and (hash-table-p previous-record)
                                         (openstack--data-equal-p
                                          value
                                          (gethash key previous-record
                                                   'openstack--missing)))))))
            (when value
              (push (cons (openstack--detail-record-key key)
                          (openstack--detail-leaf key value changed))
                    fields))))
        (push (cons (number-to-string index) (nreverse fields)) rows)))
    (nreverse rows)))

(defun openstack--detail-properties (properties)
  "Return PROPERTIES, a hash table, as a detail section map.
Keys sort by name, and a record list value becomes a nested
section map.  An empty hash table stays an empty section."
  (let ((previous (and (hash-table-p openstack--previous-data)
                       (openstack--hash-field openstack--previous-data
                                             "properties")))
        pairs)
    (dolist (key (sort (hash-table-keys properties) #'string<))
      (let* ((value (gethash key properties))
             (previous-value (and (hash-table-p previous)
                                  (gethash key previous)))
             (changed (and openstack--previous-data
                           (not (and (hash-table-p previous)
                                     (openstack--data-equal-p
                                      value
                                      (gethash key previous
                                               'openstack--missing)))))))
        (push (cons (openstack--detail-record-key key)
                    (if (openstack--record-list-p value)
                        (openstack--detail-records value previous-value)
                      (openstack--detail-leaf key value changed)))
              pairs)))
    (if pairs (nreverse pairs) (make-hash-table :test #'equal))))

(defun openstack--detail-addresses (networks)
  "Return NETWORKS as a detail section map.
Each network key holds its sorted addresses separated by commas,
or a dash when it holds none.  An empty hash table stays an empty
section."
  (let (pairs)
    (maphash
     (lambda (name records)
       (push (cons name
                   (or (let ((addresses (openstack--address-strings records)))
                         (and addresses
                              (mapconcat #'identity addresses ", ")))
                       "-"))
             pairs))
     networks)
    (if pairs
        (sort pairs (lambda (a b) (string< (car a) (car b))))
      (make-hash-table :test #'equal))))

(defun openstack--row-kind (field value &optional type data)
  "Return the kind of the detail value of FIELD with VALUE.
TYPE and DATA describe the current resource.  `properties' marks
the metadata hash table, `addresses' the hash of network name to
address records of a server, `records' a list of hash tables,
`references' a resource ID or a list of them, as
`openstack-reference-fields' or the `:reference-resolver' of TYPE
names it, and nil a plain field."
  (cond
   ((and (hash-table-p value)
         (string-equal-ignore-case field "properties"))
    'properties)
   ((openstack--address-list-p field value)
    'addresses)
   ((openstack--record-list-p value)
    'records)
   ((and (openstack--reference-type field type value data)
         (or (openstack--plain-list-p value)
             (and (stringp value) (not (string-empty-p value)))))
    'references)))

(defun openstack--detail-value (field value type id data)
  "Return FIELD with VALUE as a detail map value.
TYPE and ID describe the current resource and DATA holds its fields."
  (pcase (openstack--row-kind field value type data)
    ('properties (openstack--detail-properties value))
    ('addresses (openstack--detail-addresses value))
    ('records (openstack--detail-records
               value
               (and (hash-table-p openstack--previous-data)
                    (openstack--hash-field openstack--previous-data field))))
    ('references (openstack--detail-references field value type id data))
    (_ (openstack--detail-leaf field value
                               (openstack--field-changed-p field value)))))

(defun openstack--detail-drop-field (keys field)
  "Return KEYS without a key that matches FIELD ignoring case."
  (cl-remove-if (lambda (key)
                  (and (stringp key)
                       (string-equal-ignore-case key field)))
                keys))

(defun openstack--detail-map (type id data fields &optional parent-id)
  "Return the detail map of resource TYPE with ID and DATA.
FIELDS names the fields shown first; the rest follow sorted by
name.  The map starts with Name and ID fields when DATA and ID
hold them.  PARENT-ID is the parent ID of the resource, if any."
  (let* ((data (and (hash-table-p data) data))
         (id (or id (and data (openstack-resource-id data))))
         (name (and data (openstack-resource-name data)))
         (remaining (if data
                        (sort (copy-sequence (hash-table-keys data))
                              #'string<)
                      nil))
         entries)
    (when name
      (push (cons "Name"
                  (openstack--detail-leaf
                   "name" name (openstack--field-changed-p "name" name)))
            entries)
      (setq remaining (openstack--detail-drop-field remaining "name")))
    (when id
      (let* ((previous (and (hash-table-p openstack--previous-data)
                            (openstack-resource-id openstack--previous-data)))
             (changed (and previous (not (equal id previous))))
             (help (format "Open %s" id))
             (button (openstack--button-string
                      (propertize (openstack--detail-leaf "id" id changed)
                                  'openstack-id id
                                  'openstack-ref-type type
                                  'openstack-ref-parent parent-id)
                      help)))
        (push (cons "ID"
                    (openstack--detail-link button type id parent-id))
              entries))
      (setq remaining (openstack--detail-drop-field remaining "id")))
    (dolist (field fields)
      (let ((key (cl-find-if
                  (lambda (candidate)
                    (and (stringp candidate)
                         (string-equal-ignore-case candidate field)))
                  remaining)))
        (when key
          (setq remaining (cl-remove-if
                           (lambda (candidate) (equal candidate key))
                           remaining))
          (let ((value (and data (gethash key data))))
            (when value
              (push (cons key (openstack--detail-value key value
                                                       type id data))
                    entries))))))
    (dolist (key remaining)
      (let ((value (and data (gethash key data))))
        (when value
          (push (cons key (openstack--detail-value key value type id data))
                entries))))
    (nreverse entries)))

(cl-defmethod list-row-details ((row openstack-detail-row))
  "Return the detail map of the show row ROW."
  (let ((openstack-value-formatters (openstack-detail-row-formatters row)))
    (openstack--detail-map (openstack-detail-row-type row)
                           (openstack-detail-row-id row)
                           (openstack-detail-row-data row)
                           (openstack-detail-row-fields row)
                           (openstack-detail-row-parent-id row))))

(cl-defmethod list-row-details ((row openstack-list-row))
  "Return the detail map of the collection row ROW."
  (let* ((type (openstack-list-row-type row))
         (definition (openstack-resource-definition type))
         (fields (and definition (openstack-resource-fields type)))
         (parent (or (openstack-list-row-parent-id row)
                     (openstack-list-row-scope-parent-id row)
                     (openstack-list--scope-parent-id type)))
         (openstack-value-formatters
          (plist-get definition :value-formatters)))
    (openstack--detail-map type
                           (openstack-list-row-id row)
                           (openstack-list-row-data row)
                           fields
                           parent)))

(defun openstack--detail-map-string (map)
  "Return MAP rendered as the text of a detail buffer."
  (with-temp-buffer
    (list-detail-mode)
    (setq-local list-detail-row
                (openstack-detail-row-create :key "render"))
    (list-detail-render (or map (make-hash-table :test #'equal)))
    (let ((text (buffer-substring (point-min) (point-max)))
          (position 0))
      (remove-text-properties 0 (length text)
                              '(magit-section nil keymap nil) text)
      (while (< position (length text))
        (let ((next (or (next-single-property-change position 'face text)
                        (length text))))
          (when (eq (get-text-property position 'face text)
                    'list-detail-label)
            (put-text-property position next 'face
                               'openstack-field-name text)
            (put-text-property position next 'font-lock-face
                               'openstack-field-name text))
          (setq position next)))
      text)))

(defun openstack--render-detail (row)
  "Install ROW as `list-detail-row' and render its detail map.
Keep the point, column and window start of every window that shows
the buffer."
  (let* ((windows (openstack--window-records))
         (starts (mapcar (lambda (window)
                           (cons window (window-start window)))
                         (get-buffer-window-list (current-buffer) nil t)))
         (section (magit-current-section))
         (ident (and section (magit-section-ident section)))
         (column (current-column)))
    (setq-local list-detail-row row)
    (list-detail-render)
    (if (and ident
             (when-let* ((current (magit-current-section)))
               (equal (magit-section-ident current) ident)))
        (move-to-column column)
      (goto-char (point-min)))
    (openstack--restore-window-points windows)
    (dolist (entry starts)
      (when (window-live-p (car entry))
        (set-window-start (car entry)
                          (min (cdr entry) (point-max)))))
    (set-buffer-modified-p nil)))

(defun openstack-resource-render (type data &optional id)
  "Return the display text of resource TYPE with DATA as a string.
DATA is the parsed JSON of `openstack-resource-show', or nil.  ID
names the resource; it defaults to the id field of DATA, then to
its name field.  The field order and the value formatters come
from the definition, so this function and the show mode of TYPE
write the same text.  Signal `openstack-resource-error' for an
unknown TYPE."
  (let* ((definition (openstack--definition-or-error type))
         (formatters (plist-get definition :value-formatters))
         (id (or id
                 (openstack-resource-id data)
                 (openstack-resource-name data))))
    (let ((openstack-value-formatters formatters))
      (openstack--detail-map-string
       (openstack--detail-map type id data
                              (openstack-resource-fields type))))))

;;; Imenu

(defun openstack--imenu-index ()
  "Return an imenu index of the top-level fields and sections."
  (let (index)
    (when (bound-and-true-p magit-root-section)
      (magit-map-sections
       (lambda (section)
         (let ((value (oref section value)))
           (when (and (consp value) (= (length value) 1))
             (push (cons (substring-no-properties
                          (format "%s" (car value)))
                         (oref section start))
                   index))))
       magit-root-section))
    (sort index (lambda (a b) (< (cdr a) (cdr b))))))

;;; Collection helpers

;; The table renderer and the collection base mode live further down
;; in this file, after the base mode: `openstack-list-mode' derives
;; from `list-mode' and calls `openstack--init-display-buffer'.

;;; Major mode

(defun openstack--detach-directory ()
  "Move the current buffer to the temporary directory.
A display buffer shows data from a cloud, not a file: it belongs
to no project, so `project.el', version control and language
servers stay out of it.  The local `default-directory' points at
the variable `temporary-file-directory'.  Every mode that creates
a buffer outside `openstack--init-display-buffer' calls this
function itself."
  (setq-local default-directory
              (file-name-as-directory temporary-file-directory)))

(defun openstack--init-display-buffer ()
  "Prepare the current buffer for displaying OpenStack data.
Shared by `openstack-mode' and `openstack-list-mode': it cancels a
fetch left over from a previous mode, wires the asynchronous
refresh into `revert-buffer', bookmark and `auto-revert-mode'.
A caller runs it after its parent mode, so these settings win
over the parent's own `revert-buffer-function'."
  (openstack--kill-pending)
  (openstack--detach-directory)
  (setq-local revert-buffer-function #'openstack--revert-buffer)
  (setq-local buffer-stale-function #'openstack--buffer-stale-p)
  ;; A narrow table truncates the ID text but keeps the full ID on
  ;; the row object and in the `openstack-id' property, so the
  ;; `uuid' thing reads it here.  The thing itself already serves
  ;; `openstack-id'.
  (setq-local thing-at-point-provider-alist
              (cons '(uuid . openstack-id-thing)
                    thing-at-point-provider-alist))
  (add-hook 'kill-buffer-hook #'openstack--kill-pending nil t)
  (when openstack-auto-revert
    ;; A refresh is asynchronous and invisible: the auto-revert
    ;; "Reverting buffer ..." message would only spam the echo area.
    (setq-local auto-revert-verbose nil)
    (auto-revert-mode 1)))

;;;###autoload
(define-derived-mode openstack-mode list-detail-mode
  "OpenStack Resource"
  "Display an OpenStack resource in the current buffer.
This is the base mode for OpenStack resource display.  It
provides ID handling: copy the ID, open the dashboard page, and
pop back to the origin buffer.

This mode is intended as a parent for resource-specific derived
modes; they inherit the ID handling and only override fetching
and rendering by setting `openstack-fetch-function' and
`openstack-render-function' to their own functions.

The buffer prints the detail map of its row through
`list-detail-mode': `TAB' folds the section at point, `n' and
`M-n' (and `M-p') move between sections, `^' goes to the parent
section and `1' to `4' show that many levels.  A refresh restores
both the fold and the point of every section by its key path.

The detail renderer attaches an `openstack-id' text property to the
ID field, to the IDs of an `openstack-reference-fields' field and
to the rows of collection buffers: RET or `mouse-2' there opens the
resource with the buffer-local `openstack-show-command';
`openstack-display-at-point' carries it out."
  :group 'openstack
  ;; Entering the mode again (a derived mode superseding this one,
  ;; or `openstack-display' on an existing buffer) replaces the
  ;; fetcher and renderer: cancel any in-flight fetch so the buffer
  ;; starts from a clean slate.
  (openstack--init-display-buffer)
  (setq-local openstack-render-manages-buffer t)
  (setq-local imenu-create-index-function #'openstack--imenu-index)
  ;; The parent mode sets `truncate-lines' so a Magit buffer clips its
  ;; lines.  A field value runs long, so this buffer wraps instead and
  ;; keeps the visual motion that the parent chose.
  (setq-local truncate-lines nil)
  ;; The parent reads `default-directory' before
  ;; `openstack--init-display-buffer' moves it to the temporary
  ;; directory, so its value belongs to no buffer.
  (setq-local list-buffers-directory nil)
  ;; Field labels inherit the custom OpenStack field-name face.
  (setq-local face-remapping-alist
              (cons '(list-detail-label . openstack-field-name)
                    (copy-sequence face-remapping-alist)))
  ;; A resource buffer bookmarks its ID; a collection buffer has none.
  (setq-local bookmark-make-record-function
              #'openstack--bookmark-make-record))

(defun openstack--revert-buffer (&rest _args)
  "Re-fetch and re-render the current OpenStack resource.
Ignoring ARGS, as required by `revert-buffer-function'.  The
refresh bypasses the show cache and is asynchronous: this function
returns immediately and the buffer updates when
`openstack-fetch-function' delivers data."
  (openstack--refresh t))


;;; Collection buffers

(defgroup openstack-list nil
  "Collection buffers of OpenStack resources."
  :prefix "openstack-list-"
  :group 'openstack)

(defcustom openstack-list-min-column-width 6
  "Narrowest width of a table column, in characters.
`list-mode' shrinks the widest columns first when the table does
not fit the window, and stops at this width or at the width of the
column label, whichever is wider, so every column keeps a readable
part of its value and its whole name."
  :type 'natnum
  :group 'openstack-list)

(defcustom openstack-list-expand-indent 2
  "Indentation of a child row of a table, in characters.
An expanded row shows the rows of the resource types that name the
type of the table as their parent.  The table indents the first
cell of a child row by this many spaces, so a reader sees the
relation."
  :type 'natnum
  :group 'openstack-list)

;;; Fetcher and columns

(defvar-local openstack-list--filter nil
  "Regexp that the current table keeps its rows to, or nil.
`openstack-list-narrow' sets it and `openstack-list-render' filters
the rows with it on every render, so a refresh keeps the filter.")

(defvar-local openstack-list--prefix-arguments nil
  "Extra client arguments that the last display command requested.
`openstack-list-fetch' appends them after the resource's
`:list-arguments'.  A display command sets them from its prefix
argument; `gr' and the automatic refresh keep them.")

(defvar-local openstack-list--scope nil
  "Parent that the rows of the current table belong to, or nil.
nil means that the table lists every resource of its type.  A
plist with these keys:

  :type       the resource type of the parent
  :id         the ID of the parent resource
  :arguments  extra client arguments that filter the rows by the
              parent

`openstack-go-to-parent' opens the parent resource from this
plist, and `openstack-list-fetch' appends the arguments, so `gr'
and the automatic refresh keep the scope.")

(defvar-local openstack-list--noun "rows"
  "Plural resource name of the current list, used in the mode line.
A derived mode sets it, for example to \"servers\".")

(defvar-local openstack-list--count 0
  "Number of top-level rows shown in the table of the current buffer.")

(defvar-local openstack-list--fields nil
  "List column order of the current table.")

(defvar-local openstack-list--display-rows nil
  "Top-level raw rows that the current table displays.")

(defvar-local openstack-list--column-layout nil
  "Column layout of the current table, used to detect field changes.")

(defvar-local openstack-list--bookmark-sort nil
  "Sort key restored by a bookmark before the first render.")

(defvar-local openstack-list--child-answers nil
  "Hash table of child answers of the current collection buffer.
The key is a cons of the parent row key and the child resource type,
the value a plist with `:state', `:rows', `:error', `:process' and
`:token'.  A refresh cancels and drops the table.")
(put 'openstack-list--child-answers 'permanent-local t)

(defvar-local openstack-list--children-dropped nil
  "Non-nil when the last refresh dropped an expanded table's children.")
(put 'openstack-list--children-dropped 'permanent-local t)

(defun openstack-list-fetch (resource _id success-fn error-fn &optional args)
  "Fetch all resources of RESOURCE type for a collection buffer.
RESOURCE names a key of `openstack-resource-definitions', e.g.
`server' or `volume'.  Run `RESOURCE list' through
`openstack-resource-list-async' and call SUCCESS-FN with the
parsed JSON (a list of resource hash tables), or ERROR-FN with
an `openstack-cli-error' condition.  ARGS appends extra client
arguments to the command, for a resource whose list needs an
option.  The buffer-local `openstack-list--prefix-arguments'
follow ARGS, so a display command can add the arguments of its
prefix argument.  The buffer-local `openstack-list--scope' also
follows, so a table filtered by a parent keeps that filter.
Return the transport request handle,
so the display machinery can cancel the fetch.  The ID argument
is ignored: a collection buffer has no single resource ID.
Collection modes wrap this with their own resource type as their
`openstack-fetch-function'."
  (openstack-resource-list-async resource success-fn error-fn
                                 (append args
                                         (plist-get openstack-list--scope
                                                    :arguments)
                                         openstack-list--prefix-arguments)))

(defun openstack-list-columns (rows fields)
  "Return the table columns of ROWS in display order.
FIELDS names the columns shown first, in that order; every
remaining field of ROWS follows, sorted by name.  The field
names are the column names of the client, for example `ID' and
`Volume Type' from `RESOURCE list', or `vip_address' from a
client that prints snake case; `openstack-list--column-label'
names them in the header."
  (declare (side-effect-free t))
  (let ((unseen (make-hash-table :test #'equal))
        (columns nil))
    (dolist (row rows)
      (maphash (lambda (key _value) (puthash key t unseen)) row))
    (dolist (field fields)
      (when (gethash field unseen)
        (remhash field unseen)
        (push field columns)))
    (let ((remaining nil))
      (maphash (lambda (key _value) (push key remaining)) unseen)
      (nconc (nreverse columns) (sort remaining #'string<)))))

;;; Collection bookmarks

(defconst openstack-list--saved-suffix " ::OpenStack list"
  "Suffix appended to the name of a collection bookmark.")

(defun openstack-list--bookmark-make-record ()
  "Return a bookmark record for the current collection buffer.
The record holds the resource type, the scope, the prefix
arguments and the sort key, so a jump reopens the table that the
user saved.  A collection has no resource ID, so the record of a
resource bookmark does not apply."
  (let* ((type (openstack-resource-type-for-mode major-mode))
         (definition (and type (openstack-resource-definition type))))
    (unless definition
      (user-error "This OpenStack buffer lists no resources"))
    `(,(format "%s%s" (capitalize (plist-get definition :noun))
               openstack-list--saved-suffix)
      (openstack-list-type . ,type)
      (openstack-list-scope . ,openstack-list--scope)
      (openstack-list-prefix-arguments . ,openstack-list--prefix-arguments)
      (openstack-list-sort-key . ,(list-mode-sort-key))
      (handler . openstack-list-bookmark-jump))))

;;;###autoload
(defun openstack-list-bookmark-jump (bookmark)
  "Jump to the OpenStack collection described by BOOKMARK.
BOOKMARK is a bookmark record as created by
`openstack-list--bookmark-make-record'.  The display command of
the resource type opens the table, scoped and sorted as the record
says."
  (let* ((type (bookmark-prop-get bookmark 'openstack-list-type))
         (definition (and type (openstack-resource-definition type)))
         (display (plist-get definition :list-display))
         (prefix (bookmark-prop-get bookmark
                                    'openstack-list-prefix-arguments))
         (scope (bookmark-prop-get bookmark 'openstack-list-scope))
         (sort (bookmark-prop-get bookmark 'openstack-list-sort-key)))
    (unless display
      (user-error "Unknown OpenStack resource type: %s" type))
    (let ((buffer (funcall display (and prefix t) scope)))
      (with-current-buffer buffer
        (if (and (derived-mode-p 'list-mode)
                 (> (length list-mode-columns) 0))
            (progn
              (setq-local openstack-list--bookmark-sort nil)
              (setq-local list-mode-default-sort-key nil)
              (condition-case nil
                  (list-mode-set-sort (car-safe sort) (cdr-safe sort))
                (user-error
                 (list-mode-set-sort nil))))
          (setq-local openstack-list--bookmark-sort sort)
          (setq-local list-mode-default-sort-key sort)))
      buffer)))

;;; Going up one level

(defun openstack--display-command (type)
  "Return the display command that `openstack-resource-types' holds for TYPE."
  (declare (side-effect-free t))
  (nth 2 (openstack-resource-type type)))

(defun openstack-list--scope-buffer-name (base scope)
  "Return the buffer name of the collection named BASE with SCOPE.
A scoped table needs its own buffer, so two parents do not
overwrite each other's table."
  (declare (pure t) (side-effect-free t))
  (format "%s <%s>" base (plist-get scope :id)))

(defun openstack--parent-scope (type data)
  "Return the scope plist of resource TYPE with show DATA, or nil.
DATA is the parsed `RESOURCE show' JSON of the resource, which
holds the ID of the parent.  Return nil when the definition names
no parent.  Signal `user-error' when the definition names one but
DATA lacks its ID, so a climb never lands in an unscoped table by
accident."
  (when (openstack-resource-parent type)
    (let ((id (openstack-resource-parent-id type data)))
      (unless id
        (user-error "The parent of this OpenStack %s is not known yet" type))
      (list :type (openstack-resource-parent-type type)
            :id id
            :arguments (openstack-resource-parent-arguments type id)))))

(defun openstack--go-to-own-list ()
  "Display the collection buffer of the current resource buffer.
When the definition names a parent, the collection keeps that
parent as its scope, so the next climb opens the parent."
  (let* ((type (openstack-resource-type-for-mode major-mode))
         (list-display (and type
                            (plist-get (openstack-resource-definition type)
                                       :list-display))))
    (unless list-display
      (user-error "This OpenStack buffer lists no resources"))
    (funcall list-display nil
             (openstack--parent-scope type openstack--last-data))))

(defun openstack--go-to-scope ()
  "Display the parent resource of the current collection buffer."
  (let ((scope openstack-list--scope))
    (unless scope
      (user-error "This OpenStack list sits at the top level"))
    (let ((display (openstack--display-command (plist-get scope :type))))
      (unless display
        (user-error "No display command for resource type %s"
                    (plist-get scope :type)))
      (funcall display (plist-get scope :id)))))

;;;###autoload
(defun openstack-go-to-parent ()
  "Open the view one level above the current OpenStack buffer.
In a resource buffer, display the collection of the resource's own
type, filtered by the parent of the resource when the definition
names one; a second call then opens that parent.  The ladder of a
server runs server, server list of its project, project.  A
collection buffer without a scope sits at the top level and
signals `user-error'."
  (interactive nil openstack-mode openstack-list-mode)
  (cond
   ((derived-mode-p 'openstack-list-mode) (openstack--go-to-scope))
   ((derived-mode-p 'openstack-mode) (openstack--go-to-own-list))
   (t (user-error "This buffer displays no OpenStack resource"))))

;;; Sibling navigation

(defun openstack--collection-label (type scope)
  "Return the human name of the collection of TYPE with SCOPE.
SCOPE is the scope plist of the table, or nil for the top-level
table of TYPE.  The commands that need an open table name it in
their `user-error'."
  (declare (pure t) (side-effect-free t))
  (if scope
      (format "%s list of %s %s"
              type (plist-get scope :type) (plist-get scope :id))
    (format "%s list" type)))

(defun openstack--same-scope-p (one other)
  "Return non-nil when the scope plists ONE and OTHER name one parent.
The client arguments of the scope stay out of the comparison, so a
table keeps its identity across a fetch."
  (declare (pure t) (side-effect-free t))
  (equal (and one (list (plist-get one :type) (plist-get one :id)))
         (and other (list (plist-get other :type) (plist-get other :id)))))

(defun openstack--collection-buffer (type scope)
  "Return the open table buffer of TYPE with SCOPE, or nil.
The lookup reads the major mode and the scope of every buffer, so a
customized buffer name or a moved buffer still answers.  A table
without a scope is the top-level collection of TYPE."
  (declare (side-effect-free t))
  (let ((mode (plist-get (openstack-resource-definition type) :list-mode)))
    (and mode
         (seq-find (lambda (buffer)
                     (with-current-buffer buffer
                       (and (eq major-mode mode)
                            (openstack--same-scope-p openstack-list--scope
                                                     scope))))
                   (buffer-list)))))

(defun openstack-list--children ()
  "Return the IDs of the top-level rows of the current table.
The function reads the rows that the buffer shows, so the sort
column decides the order and a narrowed table reports what its
reader sees."
  (declare (side-effect-free t))
  (seq-keep (lambda (pair)
              (let ((row (car pair)))
                (when (and (zerop (cdr pair))
                           (openstack-list-row-p row))
                  (openstack-list-row-id row))))
            (list-mode-visible-rows)))

(defun openstack--sibling-collection ()
  "Return the collection that holds the siblings of the current resource.
The value is a plist with :type, the resource type of the buffer,
:label, the human name of the table, and :ids, the row IDs in
display order.  The table of the resource's own type holds the
siblings, scoped to the parent that `openstack-go-to-parent' names,
so the climb and the walk share one ladder.

Signal `user-error' when the buffer displays no resource, when the
definition names a parent but the data lacks its ID, and when the
table is not open."
  (let ((type (openstack-resource-type-for-mode major-mode)))
    (unless type
      (user-error "This OpenStack buffer holds no collection"))
    (let* ((scope (openstack--parent-scope type openstack--last-data))
           (label (openstack--collection-label type scope))
           (buffer (openstack--collection-buffer type scope)))
      (unless buffer
        (user-error "Open the %s first" label))
      (list :type type
            :label label
            :ids (with-current-buffer buffer
                   (openstack-list--children))))))

(defun openstack--display-sibling (type id)
  "Display the resource TYPE with ID and keep the origin of the walk.
`openstack-pop' returns to the buffer that started the walk, not to
the neighbour that the walk came from."
  (let ((display (plist-get (openstack-resource-definition type) :display))
        (origin openstack--origin-buffer))
    (unless display
      (user-error "No display command for resource type %s" type))
    (funcall display id)
    (when (and (buffer-live-p origin)
               (derived-mode-p 'openstack-mode)
               (not (eq openstack--origin-buffer origin)))
      (setq-local openstack--origin-buffer origin))))

(defun openstack--move-sibling (n)
  "Open the sibling N entries from the resource of the current buffer.
A negative N walks back.  Signal `user-error' when the sibling
collection is not open, when the resource is not a row of that
table, and when the walk leaves the collection."
  (let* ((collection (openstack--sibling-collection))
         (ids (plist-get collection :ids))
         (label (plist-get collection :label))
         (id (openstack--resource-id t))
         (position (seq-position ids id #'equal)))
    (unless ids
      (user-error "The %s holds no resources" label))
    (unless position
      (user-error "%s is not in the %s" id label))
    (let ((target (+ position n)))
      (unless (and (<= 0 target) (< target (length ids)))
        (user-error "No %s sibling for %s"
                    (if (> n 0) "next" "previous") id))
      (openstack--display-sibling (plist-get collection :type)
                                  (nth target ids)))))

;;;###autoload
(defun openstack-next-sibling (&optional n)
  "Open the N-th next resource of the collection of this buffer.
The collection is the table of the resource's own type, scoped to
its parent when the definition names one, so a walk stays inside
the project of a server.  The open table holds the order, so the
walk fetches nothing and the sort column of that table decides the
order.  N defaults to 1, and a negative N walks back.

Signal `user-error' when the buffer displays no resource, when the
table is not open, when the resource is not a row of that table,
and when the walk leaves the collection."
  (interactive "p" openstack-mode)
  (openstack--move-sibling (or n 1)))

;;;###autoload
(defun openstack-previous-sibling (&optional n)
  "Open the N-th previous resource of the collection of this buffer.
This is `openstack-next-sibling' with the opposite direction, so it
reads the same table.  N defaults to 1, and a negative N walks
forward."
  (interactive "p" openstack-mode)
  (openstack--move-sibling (- (or n 1))))

;;; Rows and cells

(defun openstack-list--rows (rows)
  "Return ROWS as a list of hash tables.
Normalize the shapes of an empty and a single-resource list through
`openstack--rows', the one place that reads a client list answer,
then drop an element that is not a row."
  (declare (pure t) (side-effect-free t))
  (cl-remove-if-not #'hash-table-p (openstack--rows rows)))

(defun openstack-list--row-text (row)
  "Return the display text of the fields of ROW, one string."
  (declare (side-effect-free t))
  (mapconcat (lambda (key)
               (let ((value (gethash key row)))
                 (if (stringp value)
                     value
                   (openstack--format-value value))))
             (sort (hash-table-keys row) #'string<)
             " "))

(defun openstack-list--filtered-rows (rows)
  "Return the rows of ROWS that match `openstack-list--filter'.
A nil filter keeps every row.  The comparison ignores case and
reads the displayed text of every field, so a name, a status, an
ID and a tag all answer."
  (declare (side-effect-free t))
  (let ((filter openstack-list--filter))
    (if (or (null filter) (string-empty-p filter))
        rows
      (let ((case-fold-search t))
        (cl-remove-if-not (lambda (row)
                            (string-match-p filter
                                            (openstack-list--row-text row)))
                          rows)))))

(defun openstack-list--row-identity-field (row name)
  "Return the value of ROW field NAME when it is a non-empty string."
  (declare (side-effect-free t))
  (let ((value (openstack--hash-field row name)))
    (and (stringp value) (not (string-empty-p value)) value)))

(defun openstack-list--row-id (row number)
  "Return the identity of ROW, a string.
Use the resource ID of ROW, then its name, because a Swift
container has no UUID; use NUMBER for a row without either
field."
  (declare (side-effect-free t))
  (or (openstack-list--row-identity-field row "ID")
      (openstack-list--row-identity-field row "Name")
      (format "row-%d" number)))

(defun openstack-list--field-key (field)
  "Return the normalized key of FIELD for column de-duplication."
  (declare (pure t) (side-effect-free t))
  (downcase (string-replace "_" " " field)))

(defun openstack-list--dedupe-fields (fields)
  "Return FIELDS without duplicate normalized column names."
  (declare (side-effect-free t))
  (let ((seen (make-hash-table :test #'equal))
        result)
    (dolist (field fields (nreverse result))
      (let ((key (openstack-list--field-key field)))
        (unless (gethash key seen)
          (puthash key field seen)
          (push field result))))))

(defun openstack-list--make-row (type data parent-key parent-id number)
  "Return an OpenStack row for TYPE and DATA.
PARENT-KEY and PARENT-ID describe the parent of a child row, or
are nil for a top-level row.  NUMBER supplies the fallback identity
of a row without an ID or name."
  (let* ((id (openstack-list--row-id data number))
         (key (if parent-key
                  (list parent-key type id)
                (list type id))))
    (openstack-list-row-create
     :key key
     :type type
     :id id
     :data data
     :parent-id parent-id
     :scope-parent-id (and (null parent-key)
                           (openstack-list--scope-parent-id type))
     :expandable (and (null parent-key)
                      (openstack-list--child-types type)
                      t))))

(defun openstack-list--raw-rows-to-list (type rows)
  "Return top-level row objects of resource TYPE for ROWS."
  (let ((number 0))
    (mapcar (lambda (data)
              (setq number (1+ number))
              (openstack-list--make-row type data nil nil number))
            rows)))

(cl-defmethod list-row-cells ((row openstack-list-row) columns)
  "Return the cells of ROW for COLUMNS.
Each cell reads the field named by the column's `:openstack-field'
property, keeps its face and carries the resource properties used
by xref and by commands that read the row text."
  (let ((cells (make-vector (length columns) "")))
    (dotimes (index (length columns))
      (let ((column (aref columns index)))
        (when-let* ((field (plist-get (nthcdr 3 column) :openstack-field)))
          (aset cells index (openstack-list--list-cell row field)))))
    cells))

(cl-defmethod list-row-visit ((row openstack-list-row))
  "Display the resource of ROW in its show buffer."
  (let* ((type (openstack-list-row-type row))
         (id (openstack-list-row-id row))
         (entry (and type (openstack-resource-type type)))
         (openstack--display-parent
          (or (openstack-list-row-parent-id row)
              (openstack-list-row-scope-parent-id row)
              (openstack-list--scope-parent-id type))))
    (cond
     ((null type) (funcall openstack-show-command id))
     (entry (funcall (nth 2 entry) id))
     (t (user-error "No display command for resource type %s" type)))))

(cl-defmethod list-row-help-echo ((row openstack-list-row))
  "Return the tooltip of the line of ROW."
  (let* ((id (openstack-list-row-id row))
         (name (openstack-resource-name (openstack-list-row-data row))))
    (if (and (stringp name)
             (not (string-empty-p name))
             (not (equal name id)))
        (format "Open %s (%s)" name id)
      (format "Open %s" id))))

(cl-defmethod list-row-mouse-face ((_row openstack-list-row))
  "Return the face that marks the name cell of an OpenStack row."
  'highlight)

(cl-defmethod list-row-cells ((row openstack-list-message-row) columns)
  "Return the message of ROW in the first column of COLUMNS."
  (let ((cells (make-vector (length columns) "")))
    (when (> (length cells) 0)
      (aset cells 0 (or (openstack-list-message-row-text row) "")))
    cells))

(cl-defmethod list-row-visit ((_row openstack-list-message-row))
  "Signal that a message row opens no resource."
  (user-error "No OpenStack resource at point"))

(defun openstack-list--list-cell (row field)
  "Return the display cell of ROW's FIELD."
  (let* ((data (openstack-list-row-data row))
         (value (and (hash-table-p data) (openstack--hash-field data field)))
         (previous (and (listp openstack--previous-data)
                        (hash-table-p data)
                        (openstack--row-match openstack--previous-data data)))
         (old-value (and previous (openstack--hash-field previous field)))
         (changed (and previous
                       (not (openstack--data-equal-p value old-value))))
         (face (openstack--cell-face field value changed))
         (date (openstack--date-value field value face))
         (cell (copy-sequence
                (if date
                    (list-value-text date)
                  (openstack--format-value value))))
         (id (openstack-list-row-id row))
         (type (openstack-list-row-type row))
         (parent (openstack-list-row-parent-id row)))
    (when (and face (not date))
      (add-text-properties 0 (length cell) (list 'face face) cell))
    (add-text-properties
     0 (length cell)
     (append (list 'openstack-id id)
             (and type (list 'openstack-ref-type type))
             (and parent (list 'openstack-ref-parent parent)))
     cell)
    cell))

;;; Child rows

(defun openstack-list--child-table ()
  "Return the child answer table of the current buffer."
  (if (hash-table-p openstack-list--child-answers)
      openstack-list--child-answers
    (setq-local openstack-list--child-answers
                (make-hash-table :test #'equal))))

(defun openstack-list--child-types (type)
  "Return the resource types that name TYPE as their parent.
The order follows the registry, so the subnets of a network come
before its ports."
  (declare (side-effect-free t))
  (when type
    (let (types)
      (dolist (cell openstack-resource-definitions (nreverse types))
        (when (equal type (plist-get (plist-get (cdr cell) :parent) :type))
          (push (car cell) types))))))

(defun openstack-list--children-for-row (row &optional start)
  "Return the child rows of ROW, or `:pending' while a fetch runs.
When START is non-nil, start the fetch of every missing child type."
  (let* ((type (openstack-list-row-type row))
         (parent-key (list-row-key row))
         (child-types (openstack-list--child-types type))
         (table (openstack-list--child-table))
         (pending nil))
    (dolist (child-type child-types)
      (let* ((key (cons parent-key child-type))
             (state (gethash key table)))
        (when (and start (null state))
          (let ((token (list nil))
                (buffer (current-buffer))
                (parent-id (openstack-list-row-id row)))
            (puthash key
                     (list :state 'pending
                           :token token
                           :process nil)
                     table)
            (condition-case err
                (let ((process
                       (openstack-resource-list-async
                        child-type
                        (lambda (rows)
                          (when (buffer-live-p buffer)
                            (with-current-buffer buffer
                              (when (and (eq table openstack-list--child-answers)
                                         (eq (plist-get (gethash key table) :token)
                                             token))
                                (let ((state (copy-sequence (gethash key table))))
                                  (plist-put state :state 'done)
                                  (plist-put state :rows (openstack-list--rows rows))
                                  (plist-put state :process nil)
                                  (puthash key state table))
                                (openstack-list--children-settled buffer parent-key)))))
                        (lambda (err)
                          (when (buffer-live-p buffer)
                            (with-current-buffer buffer
                              (when (and (eq table openstack-list--child-answers)
                                         (eq (plist-get (gethash key table) :token)
                                             token))
                                (let ((state (copy-sequence (gethash key table))))
                                  (plist-put state :state 'error)
                                  (plist-put state :error err)
                                  (plist-put state :process nil)
                                  (puthash key state table))
                                (message "OpenStack %s of %s: %s"
                                         child-type parent-id
                                         (openstack--error-string err))
                                (openstack-list--children-settled buffer parent-key)))))
                        (openstack-resource-parent-arguments child-type parent-id))))
                  (when process
                    (let ((state (copy-sequence (gethash key table))))
                      (plist-put state :process process)
                      (puthash key state table))))
              (error
               (let ((state (copy-sequence (gethash key table))))
                 (plist-put state :state 'error)
                 (plist-put state :error err)
                 (plist-put state :process nil)
                 (puthash key state table))))))
        (let ((state (gethash key table)))
          (when (or (null state) (eq (plist-get state :state) 'pending))
            (setq pending t)))))
    (if pending
        :pending
      (let (child-rows)
        (dolist (child-type child-types)
          (let* ((key (cons parent-key child-type))
                 (state (gethash key table))
                 (rows (plist-get state :rows)))
            (when (eq (plist-get state :state) 'done)
              (let ((number 0))
                (dolist (data rows)
                  (setq number (1+ number))
                  (push (openstack-list--make-row
                         child-type data parent-key
                         (openstack-list-row-id row) number)
                        child-rows))))))
        (nreverse child-rows)))))

(defun openstack-list--children-settled (buffer parent-key)
  "Deliver the child rows of BUFFER for PARENT-KEY when all arrived."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when-let* ((row (list-mode-find-row parent-key)))
        (let ((answer (openstack-list--children-for-row row)))
          (unless (eq answer :pending)
            (openstack-list--sync-columns)
            (list-mode-set-children row answer)))))))

(cl-defmethod list-row-children ((row openstack-list-row))
  "Return the child rows of ROW, fetching them on first expansion."
  (when (openstack-list--child-types (openstack-list-row-type row))
    (openstack-list--children-for-row row t)))

;;; Sorting

(defun openstack-list--numeric-string-p (string)
  "Return non-nil when STRING holds a decimal number."
  (declare (pure t) (side-effect-free t))
  (and (string-match-p "\\`[+-]?[0-9]+\\(?:\\.[0-9]+\\)?\\'" string) t))

(defun openstack-list--value-lessp (a b)
  "Return non-nil when value A sorts before value B.
Numbers compare as numbers, numeric strings compare as numbers,
and every other pair compares as strings, ignoring case."
  (declare (side-effect-free t))
  (cond
   ((and (numberp a) (numberp b)) (< a b))
   ((and (stringp a) (stringp b))
    (if (and (openstack-list--numeric-string-p a)
             (openstack-list--numeric-string-p b))
        (< (string-to-number a) (string-to-number b))
      (string-collate-lessp a b nil t)))
   (t (string-collate-lessp (format "%s" a) (format "%s" b) nil t))))

(defun openstack-list--row-sort-value (row field)
  "Return the value of ROW's FIELD, or nil."
  (declare (side-effect-free t))
  (let ((data (openstack-list-row-data row)))
    (and (hash-table-p data) (openstack--hash-field data field))))

(defun openstack-list--row-lessp (field row-a row-b)
  "Return non-nil when FIELD of ROW-A sorts before ROW-B."
  (declare (side-effect-free t))
  (let ((a (openstack-list--row-sort-value row-a field))
        (b (openstack-list--row-sort-value row-b field)))
    (cond ((and a b) (openstack-list--value-lessp a b))
          ((null a) nil)
          (t t))))

(defun openstack-list--sorter (field)
  "Return the row sort predicate for FIELD.
The predicate compares typed values, so a numeric column sorts as
numbers, and a row without a value sorts last."
  (declare (side-effect-free t))
  (lambda (row-a row-b)
    (openstack-list--row-lessp field row-a row-b)))

(defun openstack-list--numeric-column-p (rows column)
  "Return non-nil when every value in ROWS of COLUMN is a number.
An empty column does not count as numeric."
  (declare (side-effect-free t))
  (let ((seen nil)
        (numeric t))
    (dolist (row rows)
      (let ((value (if (hash-table-p row)
                       (openstack--hash-field row column)
                     (openstack-list--row-sort-value row column))))
        (when value
          (setq seen t)
          (unless (or (numberp value)
                      (and (stringp value)
                           (openstack-list--numeric-string-p value)))
            (setq numeric nil)))))
    (and seen numeric)))

;;; Columns

(defun openstack-list--column-label (column)
  "Return the header label of COLUMN, a field name of a list row.
A client that prints its columns in title case, as
`openstack server list' does, needs no change.  A client that
prints snake case, as `openstack loadbalancer list' does, spells
the column with underscores, so `vip_address' reads Vip Address
and `id' reads ID."
  (declare (pure t) (side-effect-free t))
  (if (let ((case-fold-search nil))
        (string-match-p "\\`[A-Z]" column))
      column
    (mapconcat (lambda (word)
                 (if (string-equal-ignore-case word "id")
                     "ID"
                   (capitalize word)))
               (split-string column "[_ ]" t)
               " ")))

(defun openstack-list--expanded-child-types ()
  "Return the child types of the expanded rows of the current table.
Child state that survives a narrow or a collapse keeps its columns
available when the row prints again."
  (let (types)
    (dolist (row list-mode-rows)
      (when (and (openstack-list-row-p row)
                 (list-row-expanded row))
        (dolist (child-type (openstack-list--child-types
                             (openstack-list-row-type row)))
          (cl-pushnew child-type types :test #'equal))))
    (when (hash-table-p openstack-list--child-answers)
      (maphash (lambda (key _state)
                 (when (consp key)
                   (cl-pushnew (cdr key) types :test #'equal)))
               openstack-list--child-answers))
    (nreverse types)))

(defun openstack-list--child-raw-rows ()
  "Return the loaded child raw rows of the current table."
  (let (rows)
    (when (hash-table-p openstack-list--child-answers)
      (maphash (lambda (_key state)
                 (when (eq (plist-get state :state) 'done)
                   (setq rows (append rows (plist-get state :rows)))))
               openstack-list--child-answers))
    rows))

(defun openstack-list--known-raw-rows ()
  "Return the top-level and loaded child raw rows of the current table."
  (append (copy-sequence openstack-list--display-rows)
          (openstack-list--child-raw-rows)))

(defun openstack-list--table-fields (&optional top-rows fields)
  "Return the column field order for the current table.
TOP-ROWS defaults to `openstack-list--display-rows' and FIELDS to
`openstack-list--fields'.  The parent columns come first, then the
declared and extra columns of every expanded child type."
  (let* ((top-rows (or top-rows openstack-list--display-rows))
         (fields (or fields openstack-list--fields))
         (parent-fields (or (openstack-list-columns top-rows fields) fields))
         (declared (mapcan (lambda (child-type)
                             (copy-sequence
                              (openstack-resource-list-fields child-type)))
                           (openstack-list--expanded-child-types)))
         (child-columns (or (openstack-list-columns
                             (openstack-list--child-raw-rows) declared)
                            declared)))
    (openstack-list--dedupe-fields (append parent-fields child-columns))))

(defun openstack-list--column-specs (fields known-rows)
  "Return the `list-mode-columns' specification for FIELDS and KNOWN-ROWS.
The Description column takes the remaining window width when it is
present; otherwise one non-numeric column does, so a numeric last
column keeps its right alignment close to its value."
  (let* ((numeric (mapcar (lambda (field)
                            (openstack-list--numeric-column-p
                             known-rows field))
                          fields))
         (pairs (cl-mapcar #'cons fields numeric))
         (stretch
          (or (cl-position-if
               (lambda (pair)
                 (and (not (cdr pair))
                      (string-equal-ignore-case (car pair) "description")))
               pairs)
              (cl-position-if
               (lambda (pair)
                 (and (not (cdr pair))
                      (not (string-equal-ignore-case (car pair) "id"))))
               pairs))))
    (when (null stretch)
      (setq stretch (if fields 0 nil)))
    (vconcat
     (cl-loop
      for field in fields
      for index from 0
      for right in numeric
      for label = (openstack-list--column-label field)
      for width = (max openstack-list-min-column-width
                       (string-width label))
      collect
      (list label
            (if (= index stretch) 0 width)
            (openstack-list--sorter field)
            :openstack-field field
            :right-align right
            :min-width openstack-list-min-column-width)))))

(defun openstack-list--sync-columns (&optional top-rows fields)
  "Install the columns of the current table and return non-nil if changed.
TOP-ROWS and FIELDS default to the values of the last render."
  (let* ((field-list (openstack-list--table-fields top-rows fields))
         (known-rows (openstack-list--known-raw-rows))
         (layout (mapcar (lambda (field)
                           (list field
                                 (openstack-list--numeric-column-p
                                  known-rows field)))
                         field-list)))
    (unless (and (equal layout openstack-list--column-layout)
                 (> (length list-mode-columns) 0))
      (let* ((first (null openstack-list--column-layout))
             (specs (openstack-list--column-specs field-list known-rows))
             (sort (if first
                       (or (list-mode-sort-key)
                           openstack-list--bookmark-sort
                           list-mode-default-sort-key)
                     (list-mode-sort-key)))
             (deltas (and (bound-and-true-p list-mode--width-deltas)
                          (copy-sequence list-mode--width-deltas))))
        (when (and sort
                   (not (cl-some (lambda (spec)
                                   (equal (car spec) (car sort)))
                                 (append specs nil))))
          (setq sort nil)
          (setq-local openstack-list--bookmark-sort nil))
        (setq-local list-mode-columns specs)
        (setq-local list-mode-default-sort-key sort)
        (setq-local openstack-list--column-layout layout)
        (list-mode-init)
        (setq-local list-mode-default-sort-key nil)
        (when deltas
          (setq-local list-mode--width-deltas deltas))
        t))))

;;; Rendering

(defun openstack-list--natural-widths (rows columns)
  "Return the width that each column needs to show all ROWS.
There is one width for every name in COLUMNS, and a column keeps
the whole of its label."
  (declare (side-effect-free t))
  (mapcar
   (lambda (column)
     (let ((width (string-width (openstack-list--column-label column))))
       (dolist (row rows width)
         (setq width
               (max width
                    (string-width
                     (openstack--format-value
                      (gethash column row) column)))))))
   columns))

(defun openstack-list--table-line (cells widths aligns)
  "Return CELLS as one table line, padded to WIDTHS with ALIGNS.
ALIGNS holds `right' for a right-aligned cell and any other symbol
for a left-aligned one.  Trailing blanks go away, so a line ends at
its last visible character."
  (declare (pure t) (side-effect-free t))
  (string-trim-right
   (mapconcat #'identity
              (cl-mapcar (lambda (cell width align)
                           (if (eq align 'right)
                               (format (format "%%%ds" width) cell)
                             (format (format "%%-%ds" width) cell)))
                         cells widths aligns)
              "  ")
   " "))

(defun openstack-list-render-to-string (rows fields &optional placeholder)
  "Return ROWS as an aligned text table.
ROWS is the parsed `RESOURCE list' JSON, a list of hash tables.
FIELDS names the columns shown first, in that order, exactly as for
`openstack-list-render'; the remaining columns follow, sorted by
name.  A numeric column turns right-aligned.  The text carries no
faces and needs no buffer, so a caller without a window reads the
same columns as the list mode.  PLACEHOLDER replaces the table when
ROWS is empty."
  (let* ((rows (openstack-list--rows rows))
         (columns (or (openstack-list-columns rows fields) fields)))
    (if (null rows)
        (concat (or placeholder "") "\n")
      (let* ((widths (openstack-list--natural-widths rows columns))
             (aligns (mapcar
                      (lambda (column)
                        (if (openstack-list--numeric-column-p rows column)
                            'right
                          'left))
                      columns))
             (header (openstack-list--table-line
                      (mapcar #'openstack-list--column-label columns) widths
                      (make-list (length columns) 'left)))
             (lines (mapcar
                     (lambda (row)
                       (openstack-list--table-line
                        (mapcar (lambda (column)
                                  (openstack--format-value
                                   (gethash column row) column))
                                columns)
                        widths aligns))
                     rows)))
        (substring-no-properties
         (concat header "\n" (mapconcat #'identity lines "\n") "\n"))))))

(defun openstack-resource-render-list (type rows)
  "Return the display text of resource TYPE for ROWS as a string.
ROWS is the parsed JSON of `openstack-resource-list'.  The column
order and the empty placeholder come from the definition, so this
function and the list mode of TYPE show the same columns.  Signal
`openstack-resource-error' for an unknown TYPE."
  (let ((definition (openstack--definition-or-error type)))
    (openstack-list-render-to-string
     rows
     (openstack-resource-list-fields type)
     (format "(no %s)" (plist-get definition :noun)))))

(defun openstack-list--redraw ()
  "Redraw the table from the cached rows, without a new fetch."
  (when (and openstack--rendered openstack--last-data)
    (let* ((openstack--previous-data openstack--last-data)
           (openstack--previous-index
            (and (listp openstack--last-data)
                 (openstack--row-index openstack--last-data))))
      (funcall openstack-render-function nil openstack--last-data))))

(defun openstack-list-render (placeholder rows fields)
  "Render PLACEHOLDER or ROWS as a `list-mode' table.
PLACEHOLDER is a string such as \"(no servers)\", inserted when
ROWS is empty.  ROWS is the parsed `RESOURCE list' JSON, a list
of hash tables.  FIELDS names the columns shown first, in that
order; the remaining fields follow, sorted by name.  A filter of
`openstack-list-narrow' keeps the rows that match it.  Collection
modes call this from their `openstack-render-function' with their
own column order.

An expanded row shows the rows of every resource type that names
the type of the table as its parent, and the child rows load
through `list-mode-set-children'."
  (unless (derived-mode-p 'list-mode)
    (openstack-list-mode))
  (let* ((type (openstack-resource-type-for-mode major-mode))
         (raw-rows (openstack-list--rows rows))
         (filtered (openstack-list--filtered-rows raw-rows))
         (count (length filtered)))
    (setq-local openstack-list--fields fields)
    (setq-local openstack-list--display-rows filtered)
    (let* ((columns-changed (openstack-list--sync-columns filtered fields))
           (row-list
            (if filtered
                (openstack-list--raw-rows-to-list type filtered)
              (let ((filter openstack-list--filter))
                (list (openstack-list-message-row-create
                       :key (list :message placeholder)
                       :text (if (and filter (not (string-empty-p filter)))
                                 (format "(no rows match %s)" filter)
                               placeholder))))))
           (same (equal row-list list-mode-rows)))
      (setq-local openstack-list--count count)
      (list-mode-set-rows row-list)
      (when (and columns-changed same)
        (list-mode-reprint))
      (set-buffer-modified-p nil))))

;;; Row commands

(defun openstack-list--id-at-point ()
  "Return the resource ID of the row at point, or nil."
  (declare (side-effect-free t))
  (when-let* ((row (openstack-list--list-row-at-point)))
    (openstack-list-row-id row)))

(defun openstack-list--region-objects ()
  "Return the objects of the rows in the active region, in row order.
The result holds the TYPE, ID and SOURCE lists of
`openstack--object-at-point'.  A buffer that is not a collection
buffer, and a buffer without an active region, answer nil, so a
command falls back to the row at point.  Signal `user-error' when
the region names no resource."
  (when (and (derived-mode-p 'openstack-list-mode) (use-region-p))
    (let* ((start (save-excursion
                    (goto-char (region-beginning))
                    (line-beginning-position)))
           (end (save-excursion
                  (goto-char (region-end))
                  (when (and (> (point) (point-min))
                             (= (point) (line-beginning-position)))
                    (forward-line -1))
                  (line-beginning-position)))
           (seen (make-hash-table :test #'eq))
           objects)
      (save-excursion
        (goto-char start)
        (while (<= (point) end)
          (when-let* ((row (openstack-list--list-row-at-point)))
            (unless (gethash row seen)
              (puthash row t seen)
              (push (list (openstack-list-row-type row)
                          (openstack-list-row-id row)
                          'property)
                    objects)))
          (forward-line 1)))
      (setq objects (nreverse objects))
      (when (null objects)
        (user-error "The region names no OpenStack resource"))
      objects)))

(defun openstack-list--row-has-child-state-p (row)
  "Return non-nil when ROW has a fetched or pending child answer."
  (let ((table openstack-list--child-answers)
        (parent-key (list-row-key row)))
    (and (hash-table-p table)
         (cl-some (lambda (child-type)
                    (gethash (cons parent-key child-type) table))
                  (openstack-list--child-types
                   (openstack-list-row-type row))))))

(defun openstack-list-toggle-expansion (&optional row)
  "Expand or collapse the row at point, or the row ROW.
An expanded row shows the rows of every resource type whose
definition names the type of this table as its parent, so the
subnets and ports of a network open below the network row.  The
child rows fetch through the asynchronous CLI layer and arrive
alone, so a slow relation never blocks the table.  A child row
collapses the row of its parent."
  (interactive nil openstack-list-mode)
  (let ((row (cond ((openstack-list-row-p row) row)
                   ((openstack-list--list-row-at-point)
                    (openstack-list--list-row-at-point))
                   (t nil))))
    (unless row
      (user-error "No row at point"))
    (cond
     ((openstack-list-row-parent-id row)
      (let ((path (list-mode-key-path row)))
        (unless (and path (> (length path) 1)
                     (list-mode-goto-key-path (butlast path)))
          (user-error "No row at point"))
        (list-mode-collapse-row)))
     ((null (openstack-list--child-types (openstack-list-row-type row)))
      (user-error "The %ss hold no child rows"
                  (openstack-list-row-type row)))
     (t
      (let ((path (list-mode-key-path row)))
        (unless (and path (list-mode-goto-key-path path))
          (user-error "No row at point")))
      (when (and (not (list-row-expanded row))
                 (not (openstack-list--row-has-child-state-p row)))
        (list-mode-forget-children row))
      (list-mode-toggle-row)))
    (when (openstack-list--sync-columns)
      (list-mode-reprint))))

;;;###autoload
(defun openstack-list-mouse-toggle (event)
  "Expand or collapse the row under the mouse EVENT."
  (interactive "e" openstack-list-mode)
  (mouse-set-point event)
  (openstack-list-toggle-expansion))

;;;###autoload
(defun openstack-list-narrow (regexp)
  "Show only the rows whose text matches REGEXP.
The filter reads the displayed text of every field, ignores case and
stays over later refreshes, so `gr' keeps the narrowed table.  An
empty REGEXP, or a prefix argument, shows every row again.  The
filter makes no client call."
  (interactive
   (list (if current-prefix-arg
             ""
           (read-regexp "Narrow to rows matching: ")))
   openstack-list-mode)
  (setq-local openstack-list--filter
              (and (not (string-empty-p regexp)) regexp))
  (openstack-list--redraw))

(defun openstack-list-widen ()
  "Show every row of the table again."
  (interactive nil openstack-list-mode)
  (setq-local openstack-list--filter nil)
  (openstack-list--redraw))

;;; Imenu

(defun openstack-list--imenu-index ()
  "Return an imenu index of the rows of the current table.
Name every row by its name field and its ID, so `imenu' and
`consult-imenu' jump straight to a resource."
  (let (index)
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (when-let* ((row (openstack-list--list-row-at-point)))
          (let* ((id (openstack-list-row-id row))
                 (data (openstack-list-row-data row))
                 (name (and (hash-table-p data)
                            (openstack--hash-field data "Name")))
                 (label (if (and (stringp name)
                                 (not (string-empty-p name))
                                 (not (equal name id)))
                            (format "%s (%s)" name id)
                          id)))
            (push (cons label (point)) index)))
        (forward-line 1)))
    (nreverse index)))

;;; Mode line

(defun openstack-list--mode-line ()
  "Return the status segment of the mode line for a collection buffer.
Show the number of rows, the current sort order and the last fetch
error.  The header line cannot carry them, because `list-mode' uses
it for the column labels."
  (declare (side-effect-free t))
  (let ((sort (list-mode-sort-key)))
    (concat " [" (number-to-string openstack-list--count)
            " " openstack-list--noun "]"
            (when openstack-list--scope
              (format " [%s %s]"
                      (plist-get openstack-list--scope :type)
                      (plist-get openstack-list--scope :id)))
            (when sort
              (format " [sort: %s %s]"
                      (car sort)
                      (if (cdr sort) "desc" "asc")))
            (when (and openstack-list--filter
                       (not (string-empty-p openstack-list--filter)))
              (format " [match: %s]" openstack-list--filter))
            (when openstack--last-error
              (propertize (concat " [" (openstack--error-string
                                        openstack--last-error) "]")
                          'face 'openstack-error)))))

(defun openstack-list--display-error (_err)
  "Force a mode line redraw, which shows the last fetch error.
ERR is accepted for `openstack-error-display-function' and not
needed: `openstack-list--mode-line' reads `openstack--last-error'."
  (force-mode-line-update))

;;; Major mode

(defvar-keymap openstack-list-mode-map
  :doc "Local keymap for `openstack-list-mode' buffers."
  :parent list-mode-map
  "RET" #'openstack-display-at-point
  "o" #'openstack-open-other-window
  "TAB" #'openstack-list-toggle-expansion
  "<double-mouse-1>" #'openstack-list-mouse-toggle
  "<mouse-2>" #'openstack-mouse-display-at-point
  "d" #'openstack-display-at-point
  "c" #'openstack-copy-id
  "%" #'openstack-list-narrow
  "W" #'openstack-list-widen
  "J" #'openstack-json-view
  "w" #'openstack-open-web)

(keymap-set openstack-list-mode-map "<remap> <js-json-mode>"
            #'openstack-json-view)
(keymap-set openstack-list-mode-map "<remap> <json-ts-mode>"
            #'openstack-json-view)

(keymap-set openstack-list-mode-map "<remap> <dired-jump>"
            #'openstack-go-to-parent)
(keymap-set openstack-list-mode-map "<remap> <dired-up-directory>"
            #'openstack-go-to-parent)

;;;###autoload
(define-derived-mode openstack-list-mode list-mode "OpenStack List"
  "Display a collection of OpenStack resources as a table.
This is the base mode for the resource list modes, which derive
from it.  It derives from `list-mode', so the table gets row
objects, clickable column headers, per-column sorting, column
resizing, child expansion and point keeping across refreshes.

A derived mode sets `openstack-fetch-function' and
`openstack-render-function' to its resource's functions, and
`openstack-list--noun' to the plural resource name of the mode
line.  The refresh pipeline of `openstack-mode' drives the buffer,
so a list fetches asynchronously and keeps itself up to date with
`auto-revert-mode'.

RET and `mouse-2' open the resource of the row with the
buffer-local `openstack-show-command', and `o' opens it in another
window.  TAB expands the row at point into the rows of the resource
types that name the type of the table as their parent, so the
subnets and ports of a network open below the network row; the
child rows take the columns of their own type after the columns of
the table.  Errors go to the mode line, because the header line
holds the column labels."
  :group 'openstack-list
  (openstack--init-display-buffer)
  (setq-local openstack-collection t)
  (setq-local openstack-render-manages-buffer t)
  (setq-local openstack-error-display-function
              #'openstack-list--display-error)
  (setq-local openstack-list--noun "rows")
  (setq-local openstack-list--count 0)
  (setq-local openstack-list--fields nil)
  (setq-local openstack-list--display-rows nil)
  (setq-local openstack-list--column-layout nil)
  (setq-local openstack-list--bookmark-sort nil)
  (setq-local openstack-list--child-answers nil)
  (setq-local openstack-list--children-dropped nil)
  (setq-local list-mode-refresh-function #'openstack--refresh)
  (setq-local list-mode-stale-function #'openstack--buffer-stale-p)
  (setq-local list-mode-indent
              (max openstack-list-expand-indent 0))
  (setq-local truncate-lines t)
  (setq-local imenu-create-index-function #'openstack-list--imenu-index)
  (setq-local bookmark-make-record-function
              #'openstack-list--bookmark-make-record)
  (setq-local mode-line-format
              (append (default-value 'mode-line-format)
                      '((:eval (openstack-list--mode-line)))))
  (hl-line-mode 1))

;;; Console log

(defgroup openstack-console nil
  "Console log view of an OpenStack server."
  :prefix "openstack-console-"
  :group 'openstack)

(defcustom openstack-console-log-buffer-name "*OpenStack Console Log*"
  "Name prefix of the console log buffer of a server.
`openstack-console-log' appends the server ID, so each server has
its own log buffer."
  :type 'string
  :group 'openstack-console)

(defun openstack-console--render (_id data)
  "Insert the console log DATA into the current buffer.
The log is one text block: the root section holds it, so the
section commands of `openstack-mode' work as in a show buffer."
  (openstack--insert-root
   (lambda () (insert (or data "")))))

(defvar-keymap openstack-console-log-mode-map
  :doc "Keymap for `openstack-console-log-mode'.
The mode inherits the OpenStack keys, but a left click only sets
point because the log has no detail row."
  :parent openstack-mode-map
  "<mouse-1>" #'mouse-set-point)

;;;###autoload
(define-derived-mode openstack-console-log-mode openstack-mode
  "OpenStack Console Log"
  "Display the console log of an OpenStack server.
Derives from `openstack-mode', so the refresh pipeline, the ID
handling, `openstack-pop' and the bookmark record work as in a show
buffer.  The client prints the log as plain text, and
`goto-address-mode' turns its URLs into links.

\\{openstack-console-log-mode-map}"
  :group 'openstack-console
  :interactive nil
  (setq-local openstack--buffer-kind 'openstack-console-log)
  (setq-local openstack-render-manages-buffer nil)
  (setq-local openstack-fetch-function #'openstack-resource-console-log-async)
  (setq-local openstack-render-function #'openstack-console--render)
  (setq-local openstack-id-prefix "project/instances")
  (setq-local openstack-url-suffix "")
  (goto-address-mode 1))

;;;###autoload
(defun openstack-console-log (id)
  "Display the console log of the OpenStack server with ID."
  (interactive (list (openstack-read-id "server" "Server ID: ")))
  (let ((openstack-buffer-name openstack-console-log-buffer-name))
    (openstack-display id #'openstack-console-log-mode)))

;;; Resource definitions

;; The registry lives in openstack-data.el, which this file requires:
;; the macro below fills it, and the data entry points read it.

(defun openstack-define-resource--value (properties key &optional default)
  "Return the value of a property of PROPERTIES, the macro argument plist.
Read the form stored under KEY, and return DEFAULT when
PROPERTIES holds no KEY.  Evaluate the form, so a quoted list in the
macro call arrives here as a list.  An explicit nil is a value, not an
absent key."
  (if (plist-member properties key)
      (eval (plist-get properties key) t)
    default))

(defun openstack-define-resource--fill (text)
  "Return TEXT with its lines wrapped to fit a docstring.
The type name goes into the text, so a long resource name would
push a line past the byte-compiler's limit without the fill."
  (with-temp-buffer
    (insert text)
    (let ((fill-column 74))
      (fill-region (point-min) (point-max)))
    (buffer-string)))

(defun openstack-define-resource--doc (format-string &rest args)
  "Return the docstring of FORMAT-STRING applied to ARGS, wrapped.
The macro passes FORMAT-STRING and its ARGS, so every generated
docstring reaches the byte-compiler in a form that respects the
line limit."
  (openstack-define-resource--fill (apply #'format format-string args)))

(defmacro openstack-define-resource (type &rest properties)
  "Define the show and list modes of the OpenStack resource TYPE.
TYPE is the client's resource command name as a string, for example
\"server\" or \"container\".  Every symbol the macro defines starts
with `openstack-TYPE': the show and list modes, their display
commands, fetchers, renderers and the defcustoms of their buffer
names, field orders and client arguments.  The two modes are not
commands: their display commands enter them in the buffer they
name.

PROPERTIES is a plist with these keys:

  :noun          plural resource name, default TYPE plus \"s\"
  :title         title of the show buffer, default TYPE capitalized
  :cli           client resource command, default TYPE; a command of
                 two words, such as \"security group\", runs as two
                 arguments
  :id-prefix     leading dashboard URL segments, default :cli;
                 nil means the type has no core Horizon page
  :url-suffix    trailing dashboard URL segments, default \"\"
  :fields        fields rendered first by the show mode
  :list-fields   columns shown first by the list mode
  :list-arguments  extra client arguments of `RESOURCE list'
  :list-prefix-arguments  extra client arguments of `RESOURCE list'
                  when the display command gets a prefix argument
  :show-arguments  template of the arguments that follow the
                 `show' action: `:id' marks the resource ID,
                 `:parent' the parent ID of `:parent', so a
                 client command that takes both, as
                 `loadbalancer member show POOL MEMBER' does,
                 keeps its order (default `(:id)')
  :stable-fields  show fields that are immutable in the API; the
                 cache keeps them after the TTL
  :value-formatters  alist of show field name to formatter function
  :parent        parent spec plist: :type names the resource type
                 that owns TYPE, :field the show field or fields
                 that hold the parent ID, :arguments extra
                 `RESOURCE list' arguments that filter the rows of
                 TYPE by the parent, with `:id' standing for the
                 parent ID
  :reference-resolver  function of FIELD, VALUE and DATA that returns
                 a target resource type for a reference field, or nil
                 to use `openstack-reference-fields'

The macro records the definition in `openstack-resource-definitions'
and adds its entry to `openstack-resource-types', so the ID prompts,
the Org links and the xref backend learn about the new type."
  (declare (indent 1) (debug (stringp &rest sexp)))
  (let* ((type (eval type t))
         (cli (openstack-define-resource--value properties :cli type))
         (noun (openstack-define-resource--value properties :noun
                                                 (concat type "s")))
         (id-prefix (openstack-define-resource--value properties :id-prefix
                                                      cli))
         (url-suffix (openstack-define-resource--value properties
                                                       :url-suffix ""))
         (fields (openstack-define-resource--value properties :fields))
         (list-fields (openstack-define-resource--value properties
                                                        :list-fields))
         (list-arguments (openstack-define-resource--value properties
                                                          :list-arguments))
         (list-prefix-arguments (openstack-define-resource--value
                                 properties :list-prefix-arguments))
         (show-arguments (openstack-define-resource--value
                          properties :show-arguments '(:id)))
         (stable-fields (openstack-define-resource--value
                         properties :stable-fields))
         (value-formatters (openstack-define-resource--value
                            properties :value-formatters))
         (reference-resolver (openstack-define-resource--value
                              properties :reference-resolver))
         (parent (openstack-define-resource--value properties :parent))
         (title (openstack-define-resource--value properties :title
                                                   (capitalize type)))
         (url-sentence (if id-prefix
                           (format "The dashboard URL uses the `%s' prefix."
                                   id-prefix)
                         "The resource has no core Horizon page."))
         (plural (capitalize noun))
         (base (format "openstack-%s" type))
         (buffer-name (intern (format "%s-buffer-name" base)))
         (fields-var (intern (format "%s-fields" base)))
         (fetch (intern (format "%s--fetch" base)))
         (render (intern (format "%s--render" base)))
         (display (intern (format "%s-display" base)))
         (mode (intern (format "%s-mode" base)))
         (list-buffer-name (intern (format "%s-list-buffer-name" base)))
         (list-fields-var (intern (format "%s-list-fields" base)))
         (list-arguments-var (intern (format "%s-list-arguments" base)))
         (list-fetch (intern (format "%s-list--fetch" base)))
         (list-columns (intern (format "%s-list--columns" base)))
         (list-render (intern (format "%s-list--render" base)))
         (list-display (intern (format "%s-list-display" base)))
         (list-mode (intern (format "%s-list-mode" base)))
         (list-group (intern (format "%s-list" base))))
    `(progn
       (defcustom ,buffer-name
         ,(openstack-define-resource--doc "*OpenStack %s*" title)
         ,(openstack-define-resource--doc "Name prefix of the buffer used to display an OpenStack %s.
`%s' appends the %s ID, so each %s gets its own buffer; the same
ID always reuses its buffer." type display type type)
         :type 'string
         :group 'openstack)

       (defcustom ,fields-var
         ',fields
         ,(openstack-define-resource--doc "Fields shown first, in this order, by `%s'.
Fields missing from the %s data are skipped; every other field of
`openstack %s show' is rendered after them, sorted by name."
                  mode type cli)
         :type '(repeat string)
         :group 'openstack)

       (defun ,fetch (id success-fn error-fn)
         ,(openstack-define-resource--doc "Fetch the data of %s ID with `openstack-show-fetch'.
Run `openstack %s show ID' and call SUCCESS-FN with the parsed
JSON, or ERROR-FN with an `openstack-cli-error' condition.  Return
the transport request handle, so the display machinery can cancel
the fetch.  This is the value of `openstack-fetch-function' in `%s'."
                  type cli mode)
         (openstack-show-fetch ,type id success-fn error-fn
                               ,@(and (memq :parent show-arguments)
                                      '(openstack--show-parent))))

       (defun ,render (id data)
         ,(openstack-define-resource--doc "Render the detail map of %s ID with DATA.
DATA is the parsed `openstack %s show' JSON.  The row carries
the field order of `%s' and the value formatters of the
definition, so `list-detail-render' prints the fields in one
column.  This is the value of `openstack-render-function' in `%s'."
                  type cli fields-var mode)
         (openstack--render-detail
          (openstack-detail-row-create
           :key (list ,type id)
           :type ,type
           :id id
           :data data
           :fields ,fields-var
           :formatters ',value-formatters
           :parent-id openstack--show-parent)))

       (defun ,display (&optional id)
         ,(openstack-define-resource--doc "Display the OpenStack %s with ID in a dedicated buffer.
The buffer is named by `%s' and put into `%s', which fetches the
%s with `openstack %s show' and renders its fields.  Opening reads
the cache synchronously and fetches once when it is stale or
missing; later refreshes run asynchronously and keep the buffer
up to date.  Interactively, ID is read from the cached list with
completion; a typed ID wins over the candidates."
                  type buffer-name mode type cli)
         (interactive)
         (if id
             (let ((openstack-buffer-name ,buffer-name))
               (openstack-display id #',mode))
           (list-collection-display
            (openstack--collection ,type)
            ,(openstack-define-resource--doc "OpenStack %s ID: " type))))

       (define-derived-mode ,mode openstack-mode
         ,title
         ,(openstack-define-resource--doc "Major mode for displaying an OpenStack %s resource.
Derives from `openstack-mode', inheriting the ID handling, the
refresh pipeline and bookmark support.  Fetching and rendering are
set buffer-locally to the %s-specific fetcher and renderer; they
can be overridden globally like any other `openstack-mode' buffer.
%s  The mode is not a command: `%s' enters it in the buffer it
names, because entering it anywhere else would only make that buffer
read-only."
                  type type url-sentence display)
         :interactive nil
         (setq-local openstack-fetch-function #',fetch)
         (setq-local openstack-render-function #',render)
         (setq-local openstack-id-prefix ,id-prefix)
         (setq-local openstack-url-suffix ,url-suffix))

       (defgroup ,list-group nil
         ,(openstack-define-resource--doc "Display OpenStack %s lists in Emacs." type)
         :prefix ,(openstack-define-resource--doc "%s-list-" base)
         :group 'openstack)

       (defcustom ,list-buffer-name
         ,(openstack-define-resource--doc "*OpenStack %s*" plural)
         ,(openstack-define-resource--doc "Name of the buffer listing OpenStack %s.
The list shows all %s, so unlike single-resource buffers the name
carries no ID suffix." noun noun)
         :type 'string
         :group ',list-group)

       (defcustom ,list-fields-var
         ',list-fields
         ,(openstack-define-resource--doc "Columns shown first, in this order, by `%s'.
Columns missing from the data are skipped; every remaining field is
appended, sorted by name." list-mode)
         :type '(repeat string)
         :group ',list-group)

       (defcustom ,list-arguments-var
         ',list-arguments
         ,(openstack-define-resource--doc "Extra client arguments of `openstack %s list'.
The list fetcher appends them to the command; the default asks for
nothing beyond the client's own default output." cli)
         :type '(repeat string)
         :group ',list-group)

       (defun ,list-fetch (id success-fn error-fn)
         ,(openstack-define-resource--doc "Fetch all %s with `openstack %s list' asynchronously.
The ID argument is ignored: a collection buffer has no single
resource ID.  The list runs with the extra arguments of `%s'.
Call SUCCESS-FN with the parsed JSON (a list of %s hash tables), or
ERROR-FN with an `openstack-cli-error' condition.  Return the
transport request handle, so the display machinery can cancel the
fetch.  This is the value of `openstack-fetch-function' in `%s'."
                  noun cli list-arguments-var type list-mode)
         (openstack-list-fetch ,type id success-fn error-fn))

       (defun ,list-columns (rows)
         ,(openstack-define-resource--doc "Return the table columns of ROWS in display order.
The fields of `%s' present in the data come first, in that order;
every remaining field of ROWS follows, sorted by name."
                  list-fields-var)
         (openstack-list-columns rows ,list-fields-var))

       (defun ,list-render (_id data)
         ,(openstack-define-resource--doc "Insert the table of %s DATA into the current buffer.
DATA is the parsed `openstack %s list' JSON, a list of hash tables.
The columns come from `%s' and are rendered by `list-mode' in the
current collection buffer.  This is the value of
`openstack-render-function' in `%s'."
                  noun cli list-fields-var list-mode)
         (openstack-list-render ,(openstack-define-resource--doc "(no %s)" noun) data
                                ,list-fields-var))

       (defun ,list-display (&optional arg scope)
         ,(openstack-define-resource--doc "Display all OpenStack %s in a dedicated table buffer.
The buffer is named by `%s' and put into `%s', which fetches the
%s with `openstack %s list' and renders them as a table.  The fetch
is asynchronous: the buffer fills in when the client delivers
data, and keeps itself up to date afterwards.

SCOPE, when non-nil, is the parent scope plist that
`openstack-go-to-parent' builds: it names the parent in the
buffer name, filters the rows by the parent and lets the next
climb open the parent resource.

With a prefix argument, append the `:list-prefix-arguments' of
the definition to the client arguments.  A resource without them
ignores the prefix argument."
                  noun list-buffer-name list-mode noun cli)
         (interactive "P")
         (list-collection-display-list
          (openstack--collection ,type)
          (list :arg arg :scope scope)))

       (define-derived-mode ,list-mode openstack-list-mode
         ,(openstack-define-resource--doc "OpenStack %s" plural)
         ,(openstack-define-resource--doc "Major mode for listing OpenStack %s.
Derives from `openstack-list-mode', a `list-mode' for OpenStack
collections, so the table has a clickable column header, per-column
sorting, column resizing and child expansion.  The buffer has no resource
ID and the ID commands do not apply.  The %s are fetched with
`openstack %s list' through the asynchronous CLI layer; RET or
`mouse-2' on a row opens the %s's show buffer (`%s').  The mode is
not a command: `%s' enters it in the buffer it names, because
entering it anywhere else would fetch into a buffer that has no
name, no scope and no arguments of its own."
                  noun noun cli type display list-display)
         :interactive nil
         (setq-local openstack-fetch-function #',list-fetch)
         (setq-local openstack-render-function #',list-render)
         (setq-local openstack-id-prefix ,id-prefix)
         (setq-local openstack-url-suffix ,url-suffix)
         (setq-local openstack-list--noun ,noun)
         (setq-local openstack-show-command #',display))

       (openstack--register-resource
        ,type
        (list :type ,type
              :cli ,cli
              :noun ,noun
              :title ,title
              :id-prefix ,id-prefix
              :url-suffix ,url-suffix
              :fields ',fields
              :fields-variable ',fields-var
              :list-buffer-name ',list-buffer-name
              :list-fields ',list-fields
              :list-fields-variable ',list-fields-var
              :list-arguments ',list-arguments
              :list-arguments-variable ',list-arguments-var
              :list-prefix-arguments ',list-prefix-arguments
              :show-arguments ',show-arguments
              :stable-fields ',stable-fields
              :value-formatters ',value-formatters
              :reference-resolver ',reference-resolver
              :parent ',parent
              :mode ',mode
              :display ',display
              :list-mode ',list-mode
              :list-display ',list-display)))))

;; The definitions in openstack-resources.el fill the type
;; registries, so an installed package loads them at startup.
;;;###autoload (require 'openstack-resources)

(provide 'openstack-mode)
;;; openstack-mode.el ends here
