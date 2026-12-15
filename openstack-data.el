;;; openstack-data.el --- OpenStack resource data -*- lexical-binding: t; -*-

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

;; The data layer of the package.  It answers questions about
;; OpenStack resources for any caller: a display buffer, an ID
;; prompt, an Org link or another package.  Nothing here writes a
;; buffer or opens one, so a consumer loads this file alone and pays
;; nothing for the modes, the faces or the refresh pipeline.
;;
;; The registry binds every resource type to the facts about it.  A
;; resource form in openstack-resources.el fills it through
;; `openstack--register-resource', and the data entry points read it,
;; so the type string, the client command and the list arguments
;; cannot disagree.
;;
;; Entry points:
;;
;;   openstack-resource-show        - parsed `RESOURCE show' data
;;   openstack-resource-show-async  - the same, with callbacks
;;   openstack-resource-list        - parsed `RESOURCE list' data
;;   openstack-resource-list-async  - the same, with callbacks
;;   openstack-resource-console-log - plain-text console log of a server
;;   openstack-resource-console-log-async - the same, with callbacks
;;   openstack-resource-cancel      - cancel an asynchronous call
;;   openstack-resource-list-cached - list data, cached with a TTL
;;   openstack-resource-show-cached - show data, cached with a TTL
;;   openstack-resource-cached-rows - the cached rows only, no call
;;   openstack-resource-invalidate  - drop one or every cached answer
;;   openstack-resource-arguments   - the list arguments of a type
;;   openstack-resource-fields      - the show field order of a type
;;   openstack-resource-list-fields - the list column order of a type
;;   openstack-resource-field       - one field, key case ignored
;;   openstack-resource-id          - the id field of a resource
;;   openstack-resource-name        - the name field of a resource
;;   openstack-resource-row-id      - the identifier of a list row
;;   openstack-resource-cached-ids  - identifiers of cached rows
;;   openstack-resource-cached-name - cached name of an ID
;;   openstack-resource-cached-type - cached type of an ID
;;   openstack-resource-cached-references - cached rows mentioning an ID
;;   openstack-resource-definition  - the definition plist of a type
;;   openstack-resource-types       - type, mode and display command
;;
;; The data keeps the wire shape that the client prints: a hash table
;; per resource, with lower case field names from `RESOURCE show' and
;; title case column names from `RESOURCE list'.  Read it through
;; `openstack-resource-field', which compares names without case, and
;; keep the raw hash table when a caller needs the exact keys.
;;
;; Errors: a failed transport call signals `openstack-cli-error', a
;; child of `openstack-error'.  A call with an unknown type signals
;; `openstack-resource-error', another child, so a caller catches
;; either one with `openstack-error'.

;;; Code:

(require 'cl-lib)
(require 'openstack-error)
(require 'openstack-cli)
(require 'openstack-transport)

;;; Conditions

(define-error 'openstack-resource-error "OpenStack resource error"
              'openstack-error)

;;; Customization

(defgroup openstack-data nil
  "Access to OpenStack resource data."
  :prefix "openstack-"
  :group 'tools)

(defcustom openstack-resource-types nil
  "Resource types with a derived mode.
Each entry is a list of the type name, the mode that displays the
resource and the command that opens its display buffer.  Prompts,
Org links and xref navigation read this table.

The resource modes fill the table when they load: each one calls
`openstack-define-resource', which appends its entry.  The default
is therefore empty.  Add an entry here only for a mode that does
not use the macro."
  :type '(repeat (list (string :tag "Type")
                       (symbol :tag "Mode")
                       (symbol :tag "Display command")))
  :group 'openstack-data)

(defcustom openstack-resource-cache-ttl 300
  "Seconds a cached client answer stays valid.
The cached entry points, `openstack-resource-list-cached' and
`openstack-resource-show-cached', return an answer older than this
many seconds only by fetching it again.  Set this to nil to keep
entries forever, or run `openstack-resource-invalidate' to drop
them by hand.  A resource display reads the show cache when its
buffer opens; a refresh or `revert-buffer' always asks the client.
Fields named by `:stable-fields' of a resource definition stay in
the show cache after the TTL and are merged into a later answer."
  :type '(choice (number :tag "Seconds") (const :tag "Never expire" nil))
  :group 'openstack-data)

;;; Registry

(defvar openstack-resource-definitions nil
  "Alist of resource type to the definition plist of that type.
`openstack-define-resource' fills it when a resource file loads.
Each plist holds :type, :cli, :noun, :title, :id-prefix,
:url-suffix, :fields, :fields-variable, :list-fields,
:list-fields-variable, :list-arguments, :list-arguments-variable,
:list-prefix-arguments, :show-arguments, :stable-fields,
:value-formatters, :reference-resolver, :parent, :mode, :display,
:list-mode and :list-display.  A new
keyword that the data layer must honor belongs in this plist too,
or a mode and a library consumer read different facts.  The
registry is the single source of truth for the resource names:
`openstack-resource-types'
is its view for the ID prompts, the Org links and the xref backend.")

(defun openstack-resource-definition (type)
  "Return the definition plist of resource TYPE, or nil."
  (declare (side-effect-free t))
  (alist-get type openstack-resource-definitions nil nil #'equal))

(defun openstack-resource-cli-name (type)
  "Return the client resource command name of resource TYPE.
The type string is the command name, unless the definition sets a
different :cli value."
  (declare (side-effect-free t))
  (or (plist-get (openstack-resource-definition type) :cli) type))

(defun openstack--cli-arguments (type &optional action)
  "Return the client command words of resource TYPE, then ACTION.
A `:cli' value may name several words, as the `security group'
command does, and the client takes one word per argument."
  (declare (side-effect-free t))
  (append (split-string (openstack-resource-cli-name type))
          (and action (list action))))

(defun openstack-resource-type (type)
  "Return the `openstack-resource-types' entry of resource TYPE."
  (declare (side-effect-free t))
  (assoc type openstack-resource-types))

(defun openstack-resource-type-for-mode (mode)
  "Return the resource type that MODE displays, or nil.
MODE is the show mode or the list mode of a resource type, so a
table and its detail buffer answer with the same type."
  (declare (side-effect-free t))
  (or (car (cl-find mode openstack-resource-types
                    :key (lambda (entry) (nth 1 entry))))
      (let (type)
        (dolist (cell openstack-resource-definitions type)
          (when (eq mode (plist-get (cdr cell) :list-mode))
            (setq type (car cell)))))))

(defun openstack--register-resource (type definition)
  "Record resource TYPE with the definition plist DEFINITION.
Store the plist in `openstack-resource-definitions', and append
TYPE to `openstack-resource-types' unless an entry exists there
already.  An existing entry stays, so a user customization does not
lose the display command it names."
  (let ((cell (assoc type openstack-resource-definitions)))
    (if cell
        (setcdr cell definition)
      (setq openstack-resource-definitions
            (append openstack-resource-definitions
                    (list (cons type definition))))))
  (unless (assoc type openstack-resource-types)
    (setq openstack-resource-types
          (append openstack-resource-types
                  (list (list type
                              (plist-get definition :mode)
                              (plist-get definition :display))))))
  definition)

(defun openstack--definition-or-error (type)
  "Return the definition plist of resource TYPE.
Signal `openstack-resource-error' when no definition exists."
  (or (openstack-resource-definition type)
      (signal 'openstack-resource-error
              (list (format "Unknown OpenStack resource type: %s" type)))))

;;; Resource data

(defun openstack-resource-show-arguments (type id &optional parent-id)
  "Return the client arguments of the `RESOURCE show' command of TYPE.
The words follow the `show' action.  The `:show-arguments' of the
definition holds the template: `:id' marks the resource ID and
`:parent' the parent ID, so a resource that the client shows
through its parent, as `loadbalancer member show POOL MEMBER'
does, keeps the order of the arguments.  A definition without the
keyword shows the bare ID.  PARENT-ID fills `:parent'; signal
`user-error' when the template needs it and PARENT-ID is nil.
Signal `openstack-resource-error' for an unknown TYPE."
  (declare (side-effect-free t))
  (let ((template (plist-get (openstack--definition-or-error type)
                             :show-arguments)))
    (mapcar (lambda (token)
              (pcase token
                (:id id)
                (:parent (or parent-id
                             (user-error
                              "The parent of this OpenStack %s is not known"
                              type)))
                (_ token)))
            (or template '(:id)))))

(defun openstack-resource-show (type id &optional parent-id)
  "Return the parsed `RESOURCE show' data of resource TYPE with ID.
TYPE names a key of `openstack-resource-definitions'; ID goes to
the client unchanged.  PARENT-ID fills the `:parent' slot of the
`:show-arguments' template of the definition, for a resource that
the client shows through its parent.  The result is the parsed
JSON of the client, a hash table with its field names.  Signal
`openstack-resource-error' for an unknown TYPE, `user-error' when
the command needs a PARENT-ID that is missing, and
`openstack-cli-error' when the client fails or a timeout expires."
  (openstack--definition-or-error type)
  (openstack-cli-request
   (append (openstack--cli-arguments type "show")
           (openstack-resource-show-arguments type id parent-id))))

(defun openstack-resource-show-async (type id success-fn error-fn
                                           &optional parent-id)
  "Fetch the data of resource TYPE with ID asynchronously.
Call SUCCESS-FN with the parsed JSON, or ERROR-FN with an
`openstack-cli-error' condition.  A successful answer updates the
show cache, including the `:stable-fields' of the definition.
PARENT-ID fills the `:parent' slot of the `:show-arguments'
template of the definition.  Signal `openstack-resource-error' for
an unknown TYPE, and `user-error' when a callback is missing or
the command needs a PARENT-ID that is missing.  Return the
transport request handle; pass it to `openstack-resource-cancel' to
cancel the fetch, which then calls neither callback."
  (openstack--definition-or-error type)
  (let* ((key (openstack-resource--show-key type id parent-id))
         (old-entry (assoc key openstack-resource--show-cache))
         (old (and old-entry (nth 2 old-entry)))
         (token (openstack-resource--show-claim key)))
    (openstack-resource--show-prune key)
    (openstack-cli-async-request
     (append (openstack--cli-arguments type "show")
             (openstack-resource-show-arguments type id parent-id))
     :success-fn
     (lambda (data)
       (if (openstack-resource--show-release key token)
           (funcall success-fn
                    (openstack-resource--show-store
                     key type id data old))
         (funcall success-fn data)))
     :error-fn
     (lambda (err)
       (when (openstack-resource--show-release key token)
         (openstack-resource--show-prune key))
       (funcall error-fn err)))))

(defun openstack-resource-arguments (type)
  "Return the extra `RESOURCE list' arguments of resource TYPE.
Read the generated `openstack-TYPE-list-arguments' defcustom while
the variable exists, so a user customization wins over the default
of the definition.  A nil value of that defcustom means no extra
argument, so never merge the definition value back in.  Signal
`openstack-resource-error' for an unknown TYPE."
  (declare (side-effect-free t))
  (let* ((definition (openstack--definition-or-error type))
         (variable (plist-get definition :list-arguments-variable)))
    (if (and variable (boundp variable))
        (symbol-value variable)
      (plist-get definition :list-arguments))))

(defun openstack-resource-fields (type)
  "Return the show field order of resource TYPE.
Read the generated `openstack-TYPE-fields' defcustom while the
variable exists, so a user customization wins over the default of
the definition.  Signal `openstack-resource-error' for an unknown
TYPE."
  (declare (side-effect-free t))
  (let* ((definition (openstack--definition-or-error type))
         (variable (plist-get definition :fields-variable)))
    (if (and variable (boundp variable))
        (symbol-value variable)
      (plist-get definition :fields))))

(defun openstack-resource-list-fields (type)
  "Return the list column order of resource TYPE.
Read the generated `openstack-TYPE-list-fields' defcustom while the
variable exists, so a user customization wins over the default of
the definition.  Signal `openstack-resource-error' for an unknown
TYPE."
  (declare (side-effect-free t))
  (let* ((definition (openstack--definition-or-error type))
         (variable (plist-get definition :list-fields-variable)))
    (if (and variable (boundp variable))
        (symbol-value variable)
      (plist-get definition :list-fields))))

;;; Parent relations

(defun openstack-resource-parent (type)
  "Return the parent spec of resource TYPE, or nil.
The spec comes from the `:parent' property of the definition, a
plist with these keys:

  :type       the resource type that owns TYPE
  :field      the show field, or the list of show fields, that
              hold the ID of the parent
  :arguments  extra `RESOURCE list' arguments that filter the rows
              of TYPE by the parent, with `:id' standing for the
              parent ID

A resource without a single parent, such as a Swift container,
leaves the property out.  Signal `openstack-resource-error' for an
unknown TYPE."
  (declare (side-effect-free t))
  (plist-get (openstack--definition-or-error type) :parent))

(defun openstack-resource-parent-type (type)
  "Return the resource type that owns resource TYPE, or nil.
Signal `openstack-resource-error' for an unknown TYPE."
  (declare (side-effect-free t))
  (plist-get (openstack-resource-parent type) :type))

(defun openstack-resource-parent-field (type)
  "Return the show fields that hold the parent ID of resource TYPE.
Always return a list, so a definition names one field or several.
Signal `openstack-resource-error' for an unknown TYPE."
  (declare (side-effect-free t))
  (let ((field (plist-get (openstack-resource-parent type) :field)))
    (cond ((null field) nil)
          ((listp field) field)
          (t (list field)))))

(defun openstack-resource-parent-id (type data)
  "Return the ID of the parent of resource TYPE from its show DATA.
DATA is the hash table that `openstack-resource-show' returns.
Read the fields of `openstack-resource-parent-field' in order, so a
client that reports the owner of a resource under more than one
name still resolves.  A field that holds a list of IDs, as a
listener reports its `loadbalancers', answers its first element.
Return nil when DATA holds none of them.
Signal `openstack-resource-error' for an unknown TYPE."
  (declare (side-effect-free t))
  (cl-loop for field in (openstack-resource-parent-field type)
           for value = (openstack-resource-field data field)
           when value
           return (if (consp value) (car value) value)))

(defun openstack-resource-parent-arguments (type id)
  "Return the client arguments that filter the list of TYPE by ID.
Read the `:arguments' of the parent spec and replace its `:id'
placeholders with ID.  A bare `:id' entry becomes a positional
argument, as `object list CONTAINER' needs.  Return nil when the
spec names no arguments.  Signal `openstack-resource-error' for an
unknown TYPE."
  (declare (side-effect-free t))
  (mapcar (lambda (argument) (if (eq argument :id) id argument))
          (plist-get (openstack-resource-parent type) :arguments)))

(defun openstack--rows (rows)
  "Return client list ROWS as a list.
The client answers nil or an empty string for an empty list and a
bare hash table when the list holds one resource, so normalize the
single-object case here: every caller reads one shape."
  (declare (side-effect-free t))
  (cond ((null rows) nil)
        ((listp rows) rows)
        ((hash-table-p rows) (list rows))))

(defun openstack-resource-list (type &optional extra)
  "Return the parsed `RESOURCE list' data of resource TYPE.
The command takes the list arguments of the definition, plus
EXTRA, a list of client arguments.  The result is the parsed JSON
of the client, a list of hash tables with the column names of the
client.  Signal `openstack-resource-error' for an unknown TYPE,
and `openstack-cli-error' when the client fails."
  (openstack--definition-or-error type)
  (openstack--rows
   (openstack-cli-request
    (append (openstack--cli-arguments type "list")
            (openstack-resource-arguments type)
            extra))))

(defun openstack-resource-list-async (type success-fn error-fn &optional extra)
  "Fetch all resources of TYPE asynchronously.
Call SUCCESS-FN with the parsed JSON, a list of hash tables, or
ERROR-FN with an `openstack-cli-error' condition.  The command
takes the list arguments of the definition, plus EXTRA, a list of
client arguments.  Signal `openstack-resource-error' for an unknown
TYPE, and `user-error' when a callback is missing.  Return the
transport request handle; pass it to `openstack-resource-cancel'
to cancel the fetch, which then calls neither callback."
  (openstack--definition-or-error type)
  (openstack-cli-async-request
   (append (openstack--cli-arguments type "list")
           (openstack-resource-arguments type)
           extra)
   :success-fn success-fn
   :error-fn error-fn))

(defun openstack-resource-console-log (id)
  "Return the console log of server ID as plain text.
Run `console log show ID' through the text path of the client and
return its output unchanged.  Signal `openstack-cli-error' when
the client fails."
  (openstack-cli-request-text (list "console" "log" "show" id)))

(defun openstack-resource-console-log-async (id success-fn error-fn)
  "Fetch the console log of server ID asynchronously.
Call SUCCESS-FN with the plain log text, or ERROR-FN with an
`openstack-cli-error' condition.  Signal `user-error' when a
callback is missing.  Return the transport request handle; pass it
to `openstack-resource-cancel' to cancel the fetch, which then
calls neither callback."
  (openstack-cli-async-request
   (list "console" "log" "show" id)
   :success-fn success-fn
   :error-fn error-fn
   :text t))

(defun openstack-resource-cancel (request)
  "Cancel REQUEST, the handle of an asynchronous call.
Accept a transport request handle or a CLI process and cancel it
before it finishes, so neither callback runs.  Return nil when
REQUEST is nil or already finished."
  (openstack-transport-cancel request))

;;; Cache

;; The cache lives here, in the data layer, so every caller shares
;; one answer: a prompt, a display buffer and another package read
;; the same rows.  Two alists keep the list rows and the show data
;; apart.  Every key starts with the cloud context, then the type,
;; and the show key adds the ID and the parent ID.  A successful show
;; fetch also keeps the immutable `:stable-fields' of its definition
;; after the snapshot expires.  A refresh bypasses the cache and asks
;; the client for fresh data.

(defvar openstack-resource-change-functions nil
  "Abnormal hook run when a cached client answer changes.
Each function receives one plist with these keys:

  :type   the resource type string
  :id     the resource ID, nil for a list answer
  :kind   `list' or `show'
  :event  `fetched' or `invalidated'
  :old    the previous value, or nil
  :new    the new value, or nil after an invalidation

A fetch that returns the same content as the cached value signals
nothing, so a consumer sees real changes only.")

(defvar openstack-resource--list-cache nil
  "Alist of (CONTEXT TYPE) to a cons of key, fetch time and list rows.")

(defvar openstack-resource--show-cache nil
  "Alist of (CONTEXT TYPE ID PARENT) to a cons of key, time, data and stable.
The data slot is nil once the entry is older than the TTL; the
fourth slot keeps the immutable fields of the definition.")

(defvar openstack-resource--show-requests nil
  "Alist of show cache key to the token of its latest fetch.")

(defvar openstack-resource--show-sequence 0
  "Counter that gives each show fetch a fresh token.")

(defun openstack-resource--cache-context ()
  "Return the cloud context digest of the current environment.
Hash `openstack-program' and every OS_* environment variable,
credentials included, so a token-only session cannot collide with
another session; keep no clear credential in the key."
  (let (entries)
    (dolist (entry process-environment)
      (when (and (stringp entry)
                 (string-match "\\`OS_[A-Za-z0-9_]+=" entry))
        (push entry entries)))
    (secure-hash 'sha256
                 (concat (or openstack-program "")
                         "\0"
                         (mapconcat #'identity (sort entries #'string<)
                                    "\0")))))

(defun openstack-resource--list-key (type)
  "Return the list cache key of resource TYPE."
  (declare (side-effect-free t))
  (list (openstack-resource--cache-context) type))

(defun openstack-resource--show-key (type id parent-id)
  "Return the show cache key of TYPE, ID and PARENT-ID."
  (declare (side-effect-free t))
  (list (openstack-resource--cache-context) type id parent-id))

(defun openstack-resource--cache-put (cache key value)
  "Return CACHE, an alist, with KEY bound to VALUE and the current time."
  (declare (side-effect-free t))
  (cons (cons key (cons (float-time) value))
        (assoc-delete-all key cache)))

(defun openstack-resource--cache-fresh-p (cell)
  "Return non-nil when cache CELL is still within the TTL."
  (declare (side-effect-free t))
  (or (null openstack-resource-cache-ttl)
      (< (- (float-time) (cadr cell))
         openstack-resource-cache-ttl)))

(defun openstack-resource--show-prune (key)
  "Drop expired show data of KEY while keeping its stable fields.
Return the cache entry of KEY, or nil."
  (let ((entry (assoc key openstack-resource--show-cache)))
    (when (and entry (nth 2 entry)
               (not (openstack-resource--cache-fresh-p entry)))
      (setq openstack-resource--show-cache
            (cons (list key (nth 1 entry) nil (nth 3 entry))
                  (assoc-delete-all key openstack-resource--show-cache))))
    (assoc key openstack-resource--show-cache)))

(defun openstack-resource--show-claim (key)
  "Mark KEY as the latest show fetch and return its token."
  (let ((token (cl-incf openstack-resource--show-sequence)))
    (setq openstack-resource--show-requests
          (cons (cons key token)
                (assoc-delete-all key openstack-resource--show-requests)))
    token))

(defun openstack-resource--show-release (key token)
  "Forget KEY and TOKEN when TOKEN is still the latest fetch of KEY.
Return non-nil when KEY still belongs to TOKEN."
  (when (equal (cdr (assoc key openstack-resource--show-requests)) token)
    (setq openstack-resource--show-requests
          (assoc-delete-all key openstack-resource--show-requests))
    t))

(defun openstack-resource--stable-subset (type data)
  "Return the `:stable-fields' of TYPE from show DATA.
The result is a hash table, or nil when DATA has none of them."
  (when (hash-table-p data)
    (let ((fields (plist-get (openstack-resource-definition type)
                             :stable-fields))
          (table (make-hash-table :test #'equal))
          found)
      (when fields
        (maphash
         (lambda (key value)
           (when (and (stringp key)
                      (cl-some (lambda (field)
                                 (string-equal-ignore-case key field))
                               fields))
             (puthash key value table)
             (setq found t)))
         data))
      (and found table))))

(defun openstack-resource--stable-merge (previous current)
  "Merge stable field tables PREVIOUS and CURRENT."
  (when (or (hash-table-p previous) (hash-table-p current))
    (let ((table (make-hash-table :test #'equal)))
      (when (hash-table-p previous)
        (maphash (lambda (key value) (puthash key value table)) previous))
      (when (hash-table-p current)
        (maphash
         (lambda (key value)
           (dolist (old-key (hash-table-keys table))
             (when (string-equal-ignore-case old-key key)
               (remhash old-key table)))
           (puthash key value table))
         current))
      (and (> (hash-table-count table) 0) table))))

(defun openstack-resource--stable-fill (stable data)
  "Add cached STABLE fields missing from show DATA."
  (when (and (hash-table-p stable) (hash-table-p data))
    (maphash
     (lambda (key value)
       (unless (cl-some (lambda (data-key)
                          (string-equal-ignore-case data-key key))
                        (hash-table-keys data))
         (puthash key value data)))
     stable))
  data)

(defun openstack-resource--show-store (key type id data old)
  "Store KEY, TYPE, ID and show DATA, and return DATA.
Keep the immutable fields of the definition in the cache, fill
any missing stable field of DATA from the cache, and report OLD
as the previous snapshot to the change hook."
  (let* ((entry (assoc key openstack-resource--show-cache))
         (stable (openstack-resource--stable-merge
                  (nth 3 entry)
                  (openstack-resource--stable-subset type data)))
         (data (openstack-resource--stable-fill stable data)))
    (setq openstack-resource--show-cache
          (cons (list key (float-time) data stable)
                (assoc-delete-all key openstack-resource--show-cache)))
    (openstack-resource--notify type id 'show old data 'fetched)
    data))

(defun openstack--data-equal-p (a b)
  "Return non-nil when client answers A and B have the same content.
Answers are parsed JSON: hash tables, lists, strings and numbers.
`equal' compares hash tables by identity, so recurse into their
contents here; this is what lets the change hook and the refresh
pipeline treat unchanged data as no change."
  (declare (side-effect-free t))
  (cond
   ((and (hash-table-p a) (hash-table-p b))
    (and (= (hash-table-count a) (hash-table-count b))
         (catch 'unequal
           (maphash
            (lambda (key value)
              (unless (openstack--data-equal-p
                       value (gethash key b 'openstack--missing))
                (throw 'unequal nil)))
            a)
           t)))
   ((and (consp a) (consp b))
    ;; Walk the list with a loop, not with cdr recursion: a JSON list
    ;; holds one element per row, and a recursion of ~1600 levels
    ;; exhausts `max-lisp-eval-depth' on a table of that size.
    (let ((same t))
      (while (and same (consp a) (consp b))
        (unless (openstack--data-equal-p (car a) (car b))
          (setq same nil))
        (setq a (cdr a)
              b (cdr b)))
      (and same (null a) (null b))))
   (t (equal a b))))

(defun openstack-resource--notify (type id kind old new event)
  "Run `openstack-resource-change-functions' for one cache change.
TYPE, ID, KIND, OLD, NEW and EVENT describe the change.  A fetch
that returns content equal to OLD signals nothing."
  (unless (and (eq event 'fetched) (openstack--data-equal-p old new))
    (run-hook-with-args 'openstack-resource-change-functions
                        (list :type type :id id :kind kind
                              :event event :old old :new new))))

(defun openstack-resource-cached-rows (type)
  "Return the cached list rows of resource TYPE.
Never run the client and never check the TTL: a stale entry comes
back as it is, and a type without an entry returns nil.  The ID
prompts, the link adapters and `openstack-resource-cached-name'
read the cache this way."
  (declare (side-effect-free t))
  (cddr (assoc (openstack-resource--list-key type)
               openstack-resource--list-cache)))

(defun openstack-resource-list-cached (type &optional force)
  "Return the list rows of resource TYPE, from the cache when fresh.
Fetch with `openstack-resource-list' when the entry is missing or
older than `openstack-resource-cache-ttl', or when FORCE is
non-nil.  Signal `openstack-resource-error' for an unknown TYPE,
and `openstack-cli-error' when the fetch fails."
  (openstack--definition-or-error type)
  (let* ((key (openstack-resource--list-key type))
         (entry (assoc key openstack-resource--list-cache))
         (old (and entry (cddr entry))))
    (if (and (not force) entry (openstack-resource--cache-fresh-p entry))
        old
      (let ((rows (openstack-resource-list type)))
        (setq openstack-resource--list-cache
              (openstack-resource--cache-put openstack-resource--list-cache
                                             key rows))
        (openstack-resource--notify type nil 'list old rows 'fetched)
        rows))))

(defun openstack-resource-show-cached (type id &optional force parent-id)
  "Return the show data of resource TYPE with ID, from the cache.
Fetch with `openstack-resource-show' when the entry is missing or
older than `openstack-resource-cache-ttl', or when FORCE is
non-nil.  PARENT-ID fills the parent slot of the show command and
is part of the cache key.  Keep the `:stable-fields' of the
definition across expiry and merge missing stable fields into a
fresh answer.  Signal `openstack-resource-error' for an unknown
TYPE, and `openstack-cli-error' when the fetch fails."
  (openstack--definition-or-error type)
  (let* ((key (openstack-resource--show-key type id parent-id))
         (before (assoc key openstack-resource--show-cache))
         (old (and before (nth 2 before)))
         (entry (openstack-resource--show-prune key)))
    (if (and (not force) old (openstack-resource--cache-fresh-p entry))
        old
      (let ((token (openstack-resource--show-claim key)))
        (condition-case err
            (let ((data (openstack-resource-show type id parent-id)))
              (if (openstack-resource--show-release key token)
                  (openstack-resource--show-store key type id data old)
                data))
          (error
           (when (openstack-resource--show-release key token)
             (openstack-resource--show-prune key))
           (signal (car err) (cdr err))))))))

(defun openstack-resource-invalidate (&optional type id)
  "Drop cached client answers.
With TYPE and ID, drop the show data of that resource in every
cloud context.  With TYPE alone, drop the list rows of that type
in every context.  Without arguments, drop every answer.  Run
`openstack-resource-change-functions' for every entry that goes.
Return nil."
  (cond
   ((and type id)
    (let (kept removed)
      (dolist (cell openstack-resource--show-cache)
        (if (and (equal (nth 1 (car cell)) type)
                 (equal (nth 2 (car cell)) id))
            (push cell removed)
          (push cell kept)))
      (setq openstack-resource--show-cache (nreverse kept))
      (dolist (cell (nreverse removed))
        (openstack-resource--notify type id 'show (nth 2 cell) nil
                                    'invalidated))))
   (type
    (let (kept removed)
      (dolist (cell openstack-resource--list-cache)
        (if (equal (nth 1 (car cell)) type)
            (push cell removed)
          (push cell kept)))
      (setq openstack-resource--list-cache (nreverse kept))
      (dolist (cell (nreverse removed))
        (openstack-resource--notify type nil 'list (cddr cell) nil
                                    'invalidated))))
   (t
    (let ((lists openstack-resource--list-cache)
          (shows openstack-resource--show-cache))
      (setq openstack-resource--list-cache nil
            openstack-resource--show-cache nil)
      (dolist (cell lists)
        (openstack-resource--notify (nth 1 (car cell)) nil 'list
                                    (cddr cell) nil 'invalidated))
      (dolist (cell shows)
        (openstack-resource--notify (nth 1 (car cell)) (nth 2 (car cell))
                                    'show (nth 2 cell) nil 'invalidated)))))
  nil)

;;; Field access

;; The client prints field names in lower case for `RESOURCE show'
;; and in title case for `RESOURCE list', so every reader compares
;; the names without case.

(defun openstack--hash-field (table name)
  "Return the value of TABLE field NAME, ignoring key case.
Return nil when TABLE holds no key that matches NAME."
  (declare (side-effect-free t))
  (cl-loop for key being the hash-keys of table
           using (hash-value value)
           when (and (stringp key) (string-equal-ignore-case key name))
           return value))

(defun openstack-resource-field (data name)
  "Return resource DATA field NAME, ignoring case.
DATA is the hash table that `openstack-resource-show' or
`openstack-resource-list' returns, NAME a field name such as
\"name\" or \"ID\".  Return nil when DATA holds no such field."
  (declare (side-effect-free t))
  (if (hash-table-p data)
      (openstack--hash-field data name)
    nil))

(defun openstack-resource-id (data)
  "Return the id field of resource DATA, or nil.
DATA is the hash table that `openstack-resource-show' or
`openstack-resource-list' returns; a list row spells the field
\"ID\" and a show result spells it \"id\"."
  (declare (side-effect-free t))
  (openstack-resource-field data "id"))

(defun openstack-resource-name (data)
  "Return the name field of resource DATA, or nil.
A resource without a name field, such as a Swift container, reports
its identifier under another key; see `openstack-resource-field'."
  (declare (side-effect-free t))
  (openstack-resource-field data "name"))

(defun openstack-resource-row-id (row)
  "Return the identifier of the list ROW, or nil.
Read the ID field of ROW; a resource without one, such as a Swift
container, uses its Name field."
  (declare (side-effect-free t))
  (when (hash-table-p row)
    (let ((id (openstack-resource-field row "ID"))
          (name (openstack-resource-field row "Name")))
      (or (and (stringp id) (not (equal id "")) id)
          (and (stringp name) (not (equal name "")) name)))))

(defun openstack--row-values (row)
  "Return the string field values of list ROW."
  (declare (side-effect-free t))
  (when (hash-table-p row)
    (let (values)
      (maphash (lambda (key value)
                 (when (and (stringp key) (stringp value))
                   (push value values)))
               row)
      values)))

(defun openstack-resource-cached-ids (&optional type)
  "Return the cached resource IDs, of TYPE or of every cached type.
Order the result by `openstack-resource-types', so the IDs of a
type stay together.  Read the cache only, so the call never runs
the client."
  (declare (side-effect-free t))
  (let (ids)
    (dolist (one (if type (list type) (mapcar #'car openstack-resource-types))
                 (nreverse ids))
      (dolist (row (openstack-resource-cached-rows one))
        (let ((id (openstack-resource-row-id row)))
          (when id
            (push id ids)))))))

(defun openstack-resource-cached-name (id)
  "Return the cached name of the resource with ID, or nil.
Read the cache only, so the call never runs the client."
  (declare (side-effect-free t))
  (cl-some
   (lambda (type)
     (cl-some
      (lambda (row)
        (when (equal id (openstack-resource-row-id row))
          (let ((name (openstack-resource-name row)))
            (and (stringp name) (not (equal name "")) name))))
      (openstack-resource-cached-rows type)))
   (mapcar #'car openstack-resource-types)))

(defun openstack-resource-cached-type (id)
  "Return the cached type of the resource with ID, or nil.
Read the cache only: no client call, so a lookup from a link or
an xref jump never blocks the editor.  Fill the cache with
`openstack-read-refresh' when the ID is unknown."
  (declare (side-effect-free t))
  (cl-some
   (lambda (type)
     (when (cl-some (lambda (row)
                      (equal id (openstack-resource-row-id row)))
                    (openstack-resource-cached-rows type))
       type))
   (mapcar #'car openstack-resource-types)))

(defun openstack-resource-cached-references (id)
  "Return cached resources that mention ID in one of their fields.
Return a list of plists with :type, :id and :name, one per row.
Read the cache only, so the call never runs the client.  A
`RESOURCE list' row holds an ID only for a related resource, such
as the image of a server or the network of a port."
  (declare (side-effect-free t))
  (let (found)
    (dolist (type (mapcar #'car openstack-resource-types) (nreverse found))
      (dolist (row (openstack-resource-cached-rows type))
        (let ((row-id (openstack-resource-row-id row)))
          (when (and row-id
                     (not (equal row-id id))
                     (cl-some (lambda (value) (equal value id))
                              (openstack--row-values row)))
            (push (list :type type
                        :id row-id
                        :name (openstack-resource-name row))
                  found)))))))

(provide 'openstack-data)
;;; openstack-data.el ends here
