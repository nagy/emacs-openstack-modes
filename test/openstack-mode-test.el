;;; openstack-mode-test.el --- Tests for openstack-mode -*- lexical-binding: t -*-

;; Copyright (C) 2026  Daniel Nagy

;; SPDX-License-Identifier: AGPL-3.0-or-later

;; This file is free software: you can redistribute it and/or modify
;; it under the terms of the GNU Affero General Public License as
;; published by the Free Software Foundation, either version 3 of the
;; License, or (at your option) any later version.

;; This file is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU Affero General Public License for more details.

;; You should have received a copy of the GNU Affero General Public
;; License along with this file.  If not, see
;; <https://www.gnu.org/licenses/>.

;;; Code:

(require 'ert)
(require 'openstack-test-helper)
(require 'openstack-mode)
(require 'openstack-resources)

;;; Helpers

(defun openstack-test--make-resource-buffer ()
  "Create a temporary buffer displaying resource \"res-123\".
The buffer is put into `openstack-mode' with ID
\"res-123\", and is returned."
  (let ((buf (generate-new-buffer " *openstack-test*")))
    (with-current-buffer buf
      (openstack-mode)
      (setq-local openstack--id "res-123")
      (setq-local openstack--origin-buffer (current-buffer))
      (openstack--refresh))
    buf))

(defmacro openstack-test--with-resource-buffer (&rest body)
  "Run BODY in a fresh resource buffer, then kill the buffer."
  (declare (indent 0) (debug (body)))
  `(let ((buffer (openstack-test--make-resource-buffer)))
     (unwind-protect
         (with-current-buffer buffer
           ,@body)
       (kill-buffer buffer))))

(defmacro openstack-test--with-manual-fetch (renderer &rest body)
  "Install RENDERER and a fetch that answers on demand, then run BODY.
RENDERER becomes `openstack-render-function'.  BODY calls
`openstack--refresh' to capture `success-fn' and answers the fetch
with `(funcall success-fn DATA)'."
  (declare (indent 1) (debug (form body)))
  `(let ((success-fn nil))
     (setq-local openstack-fetch-function
                 (lambda (_id success _error)
                   (setq success-fn success)))
     (setq-local openstack-render-function ,renderer)
     ,@body))

(defun openstack-test--line ()
  "Return the text of the current line without its properties."
  (buffer-substring-no-properties (line-beginning-position)
                                  (line-end-position)))

(define-derived-mode openstack-test-child-mode openstack-mode
  "OpenStack Test Child"
  "Minimal derived mode, used to test mode switches.")

(defun openstack-test--autoload-definition (form)
  "Return the symbol that FORM of an autoload file defines, or nil.
An autoload stub defines its function, so it counts as a definition
of the symbol that it names.  The stub quotes its name."
  (pcase (car-safe form)
    ((or 'autoload 'defun 'cl-defun 'defmacro 'defconst 'defvar 'defcustom
         'define-minor-mode 'define-derived-mode
         'define-globalized-minor-mode)
     (let ((name (cadr form)))
       (if (eq (car-safe name) 'quote) (cadr name) name)))))

(defun openstack-test--autoload-symbols (form)
  "Return the package symbols that form FORM names.
Read every subform, so a function quote or a quoted list yields the
symbol inside it."
  (cond ((symbolp form)
         (and (string-prefix-p "openstack-" (symbol-name form))
              (list form)))
        ((consp form)
         (apply #'append (mapcar #'openstack-test--autoload-symbols form)))))

;;; Tests

(ert-deftest openstack-mode-autoloads ()
  "Every user-facing entry point carries an autoload cookie.
A fresh install must reach `openstack-display' and friends without
an explicit `require'.  The macro writes the resource commands, so
no cookie can precede them in the source; one autoloaded require
loads the definitions instead."
  (let ((source (with-temp-buffer
                  (insert-file-contents
                   (openstack-test--source "openstack-mode.el"))
                  (buffer-string))))
    (dolist (entry '("openstack-buffer" "openstack-display" "openstack-copy-id"
                     "openstack-open-web" "openstack-pop"
                     "openstack-set-id" "openstack-mode"
                     "openstack-console-log"
                     "openstack-json-view"
                     "openstack-export-json"
                     "openstack-display-at-point"
                     "openstack-mouse-display-at-point"
                     "openstack-next-sibling" "openstack-previous-sibling"
                     "openstack-go-to-parent"))
      (should (string-match-p
               (format "^;;;###autoload\n(\\(?:defun\\|define-derived-mode\\) %s\\b"
                       (regexp-quote entry))
               source)))
    (should (string-match-p
             "^;;;###autoload (require 'openstack-resources)$"
             source))))

(ert-deftest openstack-mode-display-parent-of-a-row ()
  "A row names its parent through the text property or the table scope.
A table scoped by another type names no parent for a listener."
  (with-temp-buffer
    (openstack-list-mode)
    (let ((inhibit-read-only t))
      (insert "member-1 10.0.0.11\n")
      (add-text-properties 1 (line-end-position)
                           (list 'openstack-id "member-1"
                                 'openstack-ref-type "member"
                                 'openstack-ref-parent "pool-1")))
    (goto-char (point-min))
    (should (equal (openstack--object-parent "member") "pool-1")))
  (with-temp-buffer
    (openstack-list-mode)
    (setq-local openstack-list--scope '(:type "pool" :id "pool-1"))
    (let ((inhibit-read-only t))
      (insert "member-1 10.0.0.11\n")
      (add-text-properties 1 (line-end-position)
                           (list 'openstack-id "member-1"
                                 'openstack-ref-type "member")))
    (goto-char (point-min))
    (should (equal (openstack--object-parent "member") "pool-1"))
    (should (null (openstack--object-parent "listener")))))

(ert-deftest openstack-mode-buffer-keeps-the-display-parent ()
  "A display buffer records the parent that point named."
  (let ((buf nil))
    (unwind-protect
        (let ((openstack--display-parent "pool-1"))
          (cl-letf (((symbol-function 'openstack-member--fetch)
                     (lambda (_id success-fn _error-fn)
                       (funcall success-fn nil)
                       nil))
                    ((symbol-function 'openstack-member--render)
                     (lambda (_id _data) nil)))
            (setq buf (openstack-buffer "member-1" #'openstack-member-mode))
            (with-current-buffer buf
              (should (equal openstack--show-parent "pool-1")))))
      (when (buffer-live-p buf) (kill-buffer buf)))))

(ert-deftest openstack-mode-command-modes ()
  "The show and list commands name the modes they serve.
`execute-extended-command-for-buffer' (`M-S-x') then offers the
commands of an OpenStack buffer and `M-x' can hide them elsewhere."
  (dolist (entry '((openstack-pop openstack-mode)
                   (openstack-set-id openstack-mode)
                   (openstack-next-sibling openstack-mode)
                   (openstack-previous-sibling openstack-mode)
                   (openstack-json-view openstack-mode openstack-list-mode)
                   (openstack-display-at-point
                    openstack-mode openstack-list-mode)
                   (openstack-open-other-window
                    openstack-mode openstack-list-mode)
                   (openstack-mouse-display-at-point
                    openstack-mode openstack-list-mode)
                   (openstack-go-to-parent
                    openstack-mode openstack-list-mode)
                   (openstack-list-toggle-expansion openstack-list-mode)
                   (openstack-list-mouse-toggle openstack-list-mode)
                   (openstack-list-narrow openstack-list-mode)
                   (openstack-list-widen openstack-list-mode)))
    (should (equal (command-modes (car entry)) (cdr entry))))
  (dolist (command '(openstack-display openstack-read-refresh
                     openstack-open-id openstack-copy-id
                     openstack-open-web))
    (should-not (command-modes command))))

(ert-deftest openstack-mode-resource-modes-are-not-commands ()
  "The generated show and list modes are not commands.
A mode only fills the buffer that its display command names, so
`M-x' must not offer it: entering it in a file buffer would make
that buffer read-only and move its `default-directory'.  The base
mode stays a command, because `M-x openstack-mode' is how a reader
starts it in a buffer of their own."
  (should openstack-resource-definitions)
  (dolist (cell openstack-resource-definitions)
    (dolist (key '(:mode :list-mode))
      (let ((mode (plist-get (cdr cell) key)))
        (should mode)
        (should-not (commandp mode)))))
  (should (commandp 'openstack-mode))
  (should (commandp 'openstack-list-mode)))

(ert-deftest openstack-autoload-cookie-names-a-definition ()
  "Every package symbol of a copied autoload form has a definition.
A cookie on a plain form such as `add-hook' or `add-to-list' copies
the form into the autoload file and writes no stub, so the copied
form names a void function until the library loads.  The cookie on
the function that the form names writes the stub.  Read the
generated autoload file of every source file and check that each
symbol of a copied plain form has a definition there."
  (dolist (file (directory-files openstack-test--source-directory t
                                 "\\.el\\'"))
    (let* ((autoloads (openstack-test--autoloads
                       (file-name-nondirectory file)))
           (forms (with-temp-buffer
                    (insert autoloads)
                    (goto-char (point-min))
                    (let (result)
                      (condition-case nil
                          (while t
                            (let ((form (read (current-buffer))))
                              (when (consp form)
                                (push form result))))
                        (end-of-file nil))
                      (nreverse result))))
           (definitions (delq nil (mapcar #'openstack-test--autoload-definition
                                          forms))))
      (dolist (form forms)
        (unless (memq (car form) '(autoload require
                                   register-definition-prefixes))
          (dolist (symbol (openstack-test--autoload-symbols form))
            (should (memq symbol definitions))))))))

(ert-deftest openstack-entry-library ()
  "The entry library provides the feature `openstack'.
`use-package openstack' and its `:ensure' form need that feature,
and the package name matches it, so the archive lookup succeeds.
The header also declares list-mode and magit-section, the real
dependencies, so an archive install pulls them in."
  (let ((source (with-temp-buffer
                  (insert-file-contents
                   (openstack-test--source "openstack.el"))
                  (buffer-string))))
    (should (string-match-p "^;;; openstack\\.el --- " source))
    (should (string-match-p
             (concat "^;; Package-Requires: ((emacs \"31\\.1\") "
                     "(list-mode \"0\\.1\\.0\") "
                     "(magit-section \"3\\.0\\.0\"))$")
             source))
    (dolist (library '("openstack-data" "openstack-mode"
                       "openstack-resources"))
      (should (string-match-p
               (format "^(require '%s)$" (regexp-quote library))
               source)))
    (should (string-match-p "^(provide 'openstack)$" source)))
  (require 'openstack)
  (should (featurep 'openstack))
  (should (assoc "server" openstack-resource-definitions)))

(ert-deftest openstack-mode-basic ()
  "Buffer gets the mode with a read-only, dedicated buffer."
  (openstack-test--with-resource-buffer
    (should (eq major-mode 'openstack-mode))
    (should (derived-mode-p 'list-detail-mode))
    (should (equal mode-name "OpenStack Resource"))
    (should buffer-read-only)
    (should (string-match-p "^ID: +res-123$" (buffer-string)))))

(ert-deftest openstack-buffers-drop-the-project-directory ()
  "The variable `temporary-file-directory' holds the directory of every OpenStack buffer.
The data comes from a cloud, not a file, so the buffer joins no
project and no version-controlled tree."
  (let ((temporary-file-directory "/tmp/"))
    (dolist (mode '(openstack-mode openstack-list-mode
                    openstack-network-mode openstack-json-mode))
      (with-temp-buffer
        (setq default-directory "/some/project/")
        (funcall mode)
        (should (equal default-directory "/tmp/"))))))

(ert-deftest openstack-mode-display-per-resource-buffer ()
  "Each resource ID gets its own buffer; the same ID reuses it."
  (let ((openstack-buffer-name "*OpenStack test*")
        (buf-a nil) (buf-b nil))
    (unwind-protect
        (progn
          (openstack-display "id-a")
          (setq buf-a (current-buffer))
          (should (equal (buffer-name buf-a) "*OpenStack test* <id-a>"))
          (openstack-display "id-b")
          (setq buf-b (current-buffer))
          (should (equal (buffer-name buf-b) "*OpenStack test* <id-b>"))
          (should-not (eq buf-a buf-b))
          ;; Re-displaying id-a must return to the same buffer, not
          ;; create a second one.
          (openstack-display "id-a")
          (should (eq (current-buffer) buf-a))
          (should-not (get-buffer "*OpenStack test* <id-b>3")))
      (dolist (b (list buf-a buf-b))
        (when (buffer-live-p b) (kill-buffer b))))))
(ert-deftest openstack-mode-copy-id ()
  "`openstack-copy-id' puts the ID on the kill ring."
  (openstack-test--with-resource-buffer
    (openstack-copy-id)
    (should (equal (car kill-ring) "res-123"))))

(ert-deftest openstack-mode-copy-id-no-id ()
  "Copying without an ID signals a user-error."
  (with-temp-buffer
    (openstack-mode)
    (should-error (openstack-copy-id) :type 'user-error)))

(ert-deftest openstack-mode-copy-id-with-a-prefix-copies-a-link ()
  "A prefix argument copies the `openstack:TYPE/ID' form."
  (let ((kill-ring nil)
        (kill-ring-yank-pointer nil))
    (with-temp-buffer
      (openstack-server-mode)
      (setq-local openstack--id "srv-1")
      (openstack-copy-id '(4))
      (should (equal (car kill-ring) "openstack:server/srv-1"))
      (openstack-copy-id)
      (should (equal (car kill-ring) "srv-1")))))

(ert-deftest openstack-mode-copy-id-of-a-base-buffer-stays-plain ()
  "A base mode buffer has no type, so a prefix still copies the ID."
  (let ((kill-ring nil)
        (kill-ring-yank-pointer nil))
    (with-temp-buffer
      (openstack-mode)
      (setq-local openstack--id "res-1")
      (openstack-copy-id '(4))
      (should (equal (car kill-ring) "res-1")))))

;;; Resource at point

(ert-deftest openstack-mode-object-at-point ()
  "The object at point comes from the property, the buffer or a URL."
  (let ((openstack-web-base-url "https://horizon.example.org"))
    (with-temp-buffer
      (insert "openstack:server/srv-9")
      (goto-char (point-min))
      (should (equal '("server" "srv-9" url)
                     (openstack--object-at-point))))
    (with-temp-buffer
      (insert "https://horizon.example.org/project/networks/net-1/detail")
      (goto-char (point-min))
      (should (equal '("network" "net-1" url)
                     (openstack--object-at-point))))
    (with-temp-buffer
      (insert "no OpenStack resource here")
      (should-not (openstack--object-at-point)))
    (with-temp-buffer
      (insert (propertize "sub-1" 'openstack-id "sub-1"
                                    'openstack-ref-type "subnet"))
      (goto-char (point-min))
      (should (equal '("subnet" "sub-1" property)
                     (openstack--object-at-point)))
      (should-error (openstack--object-at-point "server") :type 'user-error))
    (with-temp-buffer
      (openstack-server-mode)
      (setq-local openstack--id "srv-7")
      (should (equal '("server" "srv-7" buffer)
                     (openstack--object-at-point))))
    (with-temp-buffer
      (insert (propertize "sub-1" 'openstack-id "sub-1"
                                    'openstack-ref-type "subnet"))
      (openstack-server-mode)
      (setq-local openstack--id "srv-7")
      (goto-char (point-min))
      (should (equal '("subnet" "sub-1" property)
                     (openstack--object-at-point))))))

(ert-deftest openstack-mode-object-at-point-org-link ()
  "An Org link yields the URL alone, not the rest of the link syntax.
The brackets around the link and its description delimit the URL,
so `openstack-copy-id' copies an ID and not `ID][name]]'."
  (with-temp-buffer
    (insert "see [[openstack:server/srv-9][web-9]] and more")
    (goto-char (point-min))
    (search-forward "srv-9")
    (should (equal "openstack:server/srv-9" (openstack--url-at-point)))
    (should (equal '("server" "srv-9" url)
                   (openstack--object-at-point)))))

(ert-deftest openstack-mode-object-reference-keeps-its-type ()
  "A reference picks the dashboard path of its own resource type."
  (let ((openstack-web-base-url "https://horizon.example.org"))
    (with-temp-buffer
      (insert (propertize "sub-1" 'openstack-id "sub-1"
                                    'openstack-ref-type "subnet"))
      (openstack-network-mode)
      (setq-local openstack--id "net-1")
      (goto-char (point-min))
      (should (equal '("subnet" "sub-1" property)
                     (openstack--object-at-point)))
      (let ((object (openstack--object-at-point)))
        (should (equal
                 "https://horizon.example.org/project/networks/subnets/sub-1/detail"
                 (openstack--dashboard-url-of (nth 0 object)
                                              (nth 1 object))))))))

(ert-deftest openstack-mode-copy-id-at-point ()
  "Copy-id reads the resource at point in any buffer."
  (let ((kill-ring nil)
        (kill-ring-yank-pointer nil))
    (with-temp-buffer
      (insert "See openstack:volume/vol-3 now")
      (goto-char (point-min))
      (search-forward "volume")
      (openstack-copy-id)
      (should (equal "vol-3" (car kill-ring)))
      (openstack-copy-id '(4))
      (should (equal "openstack:volume/vol-3" (car kill-ring))))
    (with-temp-buffer
      (insert "no resource")
      (should-error (openstack-copy-id) :type 'user-error)
      (should-error (openstack-open-web) :type 'user-error))))

(ert-deftest openstack-mode-dashboard-url-keeps-a-local-prefix ()
  "A buffer that shows the type keeps its buffer-local path."
  (let ((openstack-web-base-url "https://horizon.example.org"))
    (with-temp-buffer
      (openstack-server-mode)
      (setq-local openstack-id-prefix "custom")
      (should (equal "https://horizon.example.org/custom/srv-1"
                     (openstack--dashboard-url-of "server" "srv-1")))
      (should (equal "https://horizon.example.org/project/networks/net-1/detail"
                     (openstack--dashboard-url-of "network" "net-1"))))))

(ert-deftest openstack-mode-dashboard-object-parsing ()
  "A dashboard URL names its resource, and the longest prefix wins."
  (let ((openstack-web-base-url "https://horizon.example.org"))
    (should (equal '("network" . "net-1")
                   (openstack--dashboard-object
                    "https://horizon.example.org/project/networks/net-1/detail")))
    (should (equal '("subnet" . "sub-1")
                   (openstack--dashboard-object
                    "https://horizon.example.org/project/networks/subnets/sub-1/detail")))
    (should (equal '("server" . "srv-1")
                   (openstack--dashboard-object
                    "https://horizon.example.org/compute/srv-1")))
    (should-not (openstack--dashboard-object
                 "https://horizon.example.org/compute/srv-1/extra"))
    (should-not (openstack--dashboard-object
                 "https://other.example.org/compute/srv-1"))))

(ert-deftest openstack-mode-pop ()
  "`openstack-pop' returns to the origin buffer."
  (let* ((origin (generate-new-buffer " *openstack-origin*"))
         (buf (openstack-test--make-resource-buffer)))
    (unwind-protect
        (with-current-buffer buf
          (setq-local openstack--origin-buffer origin)
          (openstack-pop)
          (should (eq (current-buffer) origin)))
      (kill-buffer buf)
      (kill-buffer origin))))

(ert-deftest openstack-mode-pop-missing-origin ()
  "Popping without an origin buffer signals a user-error."
  (openstack-test--with-resource-buffer
    (setq-local openstack--origin-buffer nil)
    (should-error (openstack-pop) :type 'user-error)))

(ert-deftest openstack-mode-set-id ()
  "`openstack-set-id' updates the buffer-local ID."
  (openstack-test--with-resource-buffer
    (openstack-set-id "new-id")
    (should (equal openstack--id "new-id"))))

(ert-deftest openstack-mode-format-url ()
  "The dashboard URL joins the base URL, the prefix, the ID and the suffix.
A trailing slash of the base URL is trimmed, and the default suffix
adds nothing."
  (dolist (case '(("servers" "" "https://horizon.example.org"
                   "https://horizon.example.org/servers/abc-123")
                  ("servers" "" "https://horizon.example.org/"
                   "https://horizon.example.org/servers/abc-123")
                  ("/project/networks/" "/detail" "https://horizon.example.org"
                   "https://horizon.example.org/project/networks/abc-123/detail")))
    (let ((openstack-web-base-url (nth 2 case))
          (openstack-id-prefix (nth 0 case))
          (openstack-url-suffix (nth 1 case)))
      (should (equal (openstack-dashboard-url "abc-123") (nth 3 case))))))

(ert-deftest openstack-mode-bookmark-record ()
  "`openstack--bookmark-make-record' stores the ID and the mode."
  (openstack-test--with-resource-buffer
    (let ((record (openstack--bookmark-make-record)))
      (should (equal (bookmark-prop-get record 'openstack-id)
                     "res-123"))
      (should (eq (bookmark-prop-get record 'openstack-mode)
                  'openstack-mode))
      (should (equal (car record) "res-123 ::OpenStack"))
      ;; A live buffer object in the record dies with the session.
      (should-not (assq 'buffer (cdr record)))
      (should (equal (bookmark-prop-get record 'handler)
                     'openstack-bookmark-jump)))))

(ert-deftest openstack-mode-bookmark-jump ()
  "Jumping to a bookmark displays the ID in the recorded mode."
  (let ((buf (openstack-test--make-resource-buffer))
        displayed)
    (unwind-protect
        (let ((record (with-current-buffer buf
                        (openstack--bookmark-make-record))))
          (cl-letf (((symbol-function 'openstack-display)
                     (lambda (id &optional mode)
                       (setq displayed (cons id mode)))))
            (openstack-bookmark-jump record))
          (should (equal displayed '("res-123" . openstack-mode))))
      (kill-buffer buf))))

(ert-deftest openstack-mode-revert ()
  "`revert-buffer' keeps the buffer content intact."
  (openstack-test--with-resource-buffer
    (revert-buffer)
    (should (string-match-p "ID: res-123" (buffer-string)))))

(ert-deftest openstack-mode-show-cache-reopens-and-revert-refreshes ()
  "A closed show buffer reopens from cache; revert forces a fresh fetch."
  (let ((openstack-resource--show-cache nil)
        (openstack-auto-revert nil)
        (openstack-buffer-name "*OpenStack cache test*")
        (data (make-hash-table :test #'equal))
        (sync-calls 0)
        (async-calls 0)
        (async-success nil)
        buf)
    (puthash "id" "srv-cache-test" data)
    (puthash "name" "web-cache" data)
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (_args)
                 (cl-incf sync-calls)
                 data))
              ((symbol-function 'openstack-cli-async-request)
               (cl-function
                (lambda (_args &key success-fn error-fn)
                  (ignore error-fn)
                  (cl-incf async-calls)
                  (setq async-success success-fn)
                  :handle))))
      (unwind-protect
          (progn
            (setq buf (openstack-buffer "srv-cache-test"
                                       #'openstack-server-mode))
            (should (= sync-calls 1))
            (with-current-buffer buf
              (should openstack--rendered)
              (should (string-match-p "ID: +srv-cache-test"
                                      (buffer-string))))
            ;; Closing and reopening the buffer hits the show cache.
            (kill-buffer buf)
            (setq buf (openstack-buffer "srv-cache-test"
                                       #'openstack-server-mode))
            (should (= sync-calls 1))
            (with-current-buffer buf
              (should openstack--rendered)
              ;; A revert bypasses the cache and fetches asynchronously.
              (revert-buffer)
              (should (= async-calls 1))
              (should openstack--pending)
              (funcall async-success data)
              (should-not openstack--pending)))
        (when (buffer-live-p buf) (kill-buffer buf))))))

(ert-deftest openstack-mode-cache-hit-refresh-keeps-nested-async-pending ()
  "A synchronous cache hit does not clobber a nested async refresh."
  (let ((openstack-resource--show-cache nil)
        (openstack-resource--show-requests nil)
        (openstack-auto-revert nil)
        (openstack-buffer-name "*OpenStack nested refresh test*")
        (data (make-hash-table :test #'equal))
        (async-calls 0)
        (async-success nil)
        buf)
    (puthash "id" "srv-nested-test" data)
    (puthash "name" "web-nested" data)
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (_args) data))
              ((symbol-function 'openstack-cli-async-request)
               (cl-function
                (lambda (_args &key success-fn error-fn)
                  (ignore error-fn)
                  (cl-incf async-calls)
                  (setq async-success success-fn)
                  :handle))))
      (unwind-protect
          (progn
            (setq buf (openstack-buffer "srv-nested-test"
                                       #'openstack-server-mode))
            (with-current-buffer buf
              (setq openstack--refresh-requested :force)
              (openstack--refresh)
              (should (= async-calls 1))
              (should (eq openstack--pending :handle))
              (funcall async-success data)
              (should-not openstack--pending)))
        (when (buffer-live-p buf) (kill-buffer buf))))))

(ert-deftest openstack-mode-kill-pending-clears-refresh-requested ()
  "Cancelling a fetch forgets a refresh that was waiting for it."
  (openstack-test--with-resource-buffer
    (setq-local openstack--pending nil
                openstack--refresh-requested :force)
    (openstack--kill-pending)
    (should-not openstack--refresh-requested)))

(ert-deftest openstack-mode-refresh-async-render ()
  "Delivered data renders asynchronously through the fetch pipeline.
The fetch callback renders into the buffer after the fetch
returned; until then the old content stays."
  (openstack-test--with-resource-buffer
    (openstack-test--with-manual-fetch
        (lambda (id data) (insert (format "%s|%s" id data)))
      (setq-local openstack-render-manages-buffer nil)
      (openstack--refresh)
      (should success-fn)
      (should (string-match-p "ID: res-123" (buffer-string)))
      (funcall success-fn "data-1")
      (should (equal (buffer-string) "res-123|data-1"))
      (should-not openstack--pending))))

(ert-deftest openstack-mode-render-keeps-buffer-unmodified ()
  "A read-only display buffer stays unmodified after a render."
  (openstack-test--with-resource-buffer
    (should buffer-read-only)
    (should-not (buffer-modified-p))
    (openstack-test--with-manual-fetch
        (lambda (_id data) (insert data))
      (setq-local openstack-render-manages-buffer nil)
      (openstack--refresh)
      (funcall success-fn "new-data")
      (should (string-match-p "new-data" (buffer-string)))
      (should-not (buffer-modified-p)))))

(ert-deftest openstack-mode-refresh-skips-in-flight-fetch ()
  "A second refresh while one runs starts no new fetch."
  (openstack-test--with-resource-buffer
    (let ((calls 0))
      (setq-local openstack-fetch-function
                  (lambda (_id _success _error)
                    (setq calls (1+ calls))))
      (openstack--refresh)
      (openstack--refresh)
      (should (= calls 1)))))

(ert-deftest openstack-mode-refresh-unchanged-data-keeps-point ()
  "Unchanged data leaves the buffer, point and marks alone."
  (openstack-test--with-resource-buffer
    (let ((success-fn nil)
          (renders 0))
      (setq-local openstack-fetch-function
                  (lambda (_id success _error)
                    (setq success-fn success)))
      (setq-local openstack-render-function
                  (lambda (_id data)
                    (setq renders (1+ renders))
                    (insert data)))
      (setq-local openstack-render-manages-buffer nil)
      (openstack--refresh)
      (funcall success-fn "same")
      (should (= renders 1))
      (goto-char (point-min))
      (forward-char 2)
      (let ((point (point)))
        (openstack--refresh)
        (funcall success-fn "same")
        (should (= renders 1))
        (should (= (point) point)))
      ;; Fresh data re-renders.
      (openstack--refresh)
      (funcall success-fn "other")
      (should (= renders 2))
      (should (equal (buffer-string) "other")))))

(ert-deftest openstack-mode-refresh-keeps-point-on-the-same-field ()
  "A field that appears above point does not carry the reader away.
The record names the line by its field, so a wider field name that
changes the value column leaves point on the same field."
  (openstack-test--with-resource-buffer
    (openstack-test--with-manual-fetch
        (lambda (id data)
          (openstack-test--render-detail "Server" id data nil))
      (openstack--refresh)
      (funcall success-fn
               (openstack-test--parse
                "{\"name\": \"web-1\", \"status\": \"ACTIVE\"}"))
      (goto-char (point-min))
      (search-forward "ACTIVE")
      (let ((column (current-column)))
        (openstack--refresh)
        (funcall success-fn
                 (openstack-test--parse
                  (concat "{\"availability_zone\": \"nova\", "
                          "\"name\": \"web-1\", "
                          "\"status\": \"ACTIVE\"}")))
        (should (string-match-p "\\`status:" (openstack-test--line)))
        (should (string-match-p "ACTIVE" (openstack-test--line)))
        ;; The column follows the line, clipped at its end.
        (should (<= column (current-column)))
        ;; The new field sorts above the one that holds point.
        (should (member "availability_zone"
                        (mapcar #'car (openstack--imenu-index))))))))

(ert-deftest openstack-mode-refresh-keeps-the-column-of-point ()
  "A render keeps the column of point on a line that keeps its width."
  (openstack-test--with-resource-buffer
    (openstack-test--with-manual-fetch
        (lambda (id data)
          (openstack-test--render-detail "Server" id data nil))
      (openstack--refresh)
      (funcall success-fn
               (openstack-test--parse
                "{\"name\": \"web-1\", \"status\": \"ACTIVE\"}"))
      (goto-char (point-min))
      (search-forward "ACTIVE")
      (let ((column (current-column)))
        (openstack--refresh)
        ;; A short field name keeps the column of the values.
        (funcall success-fn
                 (openstack-test--parse
                  (concat "{\"az\": \"nova\", \"name\": \"web-1\", "
                          "\"status\": \"ACTIVE\"}")))
        (should (equal (openstack-test--line) "status: ACTIVE"))
        (should (= (current-column) column))))))

(ert-deftest openstack-mode-refresh-keeps-point-on-a-reference ()
  "A line of a reference list keeps its place by the ID it shows.
The continuation lines of a field carry no field name, so the
record names the resource ID of the line."
  (let ((buf (openstack-test--make-resource-buffer))
        (openstack-reference-fields '(("subnets" . "subnet"))))
    (unwind-protect
        (with-current-buffer buf
          (openstack-test--with-manual-fetch
              (lambda (id data)
                (openstack-test--render-detail "Network" id data nil))
            (openstack--refresh)
            (funcall success-fn
                     (openstack-test--parse
                      (concat "{\"name\": \"net-1\", \"subnets\": ["
                              "\"subnet-1\", \"subnet-2\"]}")))
            (goto-char (point-min))
            (search-forward "subnet-2")
            (openstack--refresh)
            (funcall success-fn
                     (openstack-test--parse
                      (concat "{\"description\": \"a network\", "
                              "\"name\": \"net-1\", \"subnets\": ["
                              "\"subnet-1\", \"subnet-2\"]}")))
            (should (equal (string-trim (openstack-test--line)) "subnet-2"))
            (should (equal (get-text-property (1- (point)) 'openstack-id)
                           "subnet-2"))))
      (kill-buffer buf))))

(ert-deftest openstack-mode-refresh-keeps-the-point-of-another-window ()
  "A window that shows the buffer keeps the line of its own point.
The render erases the text that the point marker of a window
points into, so the pipeline restores every other window too."
  (let ((buf (openstack-test--make-resource-buffer))
        (main (selected-window))
        (other nil))
    (unwind-protect
        (with-current-buffer buf
          (openstack-test--with-manual-fetch
              (lambda (id data)
                (openstack-test--render-detail "Server" id data nil))
            (openstack--refresh)
            (funcall success-fn
                     (openstack-test--parse
                      "{\"name\": \"web-1\", \"status\": \"ACTIVE\"}"))
            (setq other (split-window))
            (set-window-buffer other buf)
            (with-selected-window other
              (goto-char (point-min))
              (search-forward "ACTIVE"))
            ;; The point of the buffer stays at the top, so only the
            ;; record of the window can keep the line of the window.
            (select-window main)
            (goto-char (point-min))
            (openstack--refresh)
            (funcall success-fn
                     (openstack-test--parse
                      (concat "{\"availability_zone\": \"nova\", "
                              "\"name\": \"web-1\", "
                              "\"status\": \"ACTIVE\"}")))
            (should (equal (point) (point-min)))
            (with-selected-window other
              (should (string-match-p "\\`status:"
                                      (openstack-test--line)))))
      (when (window-live-p other)
        (delete-window other)))
      (kill-buffer buf))))

(ert-deftest openstack-mode-refresh-keeps-window-start ()
  "A refresh keeps the window start of a scrolled show buffer."
  (let ((buf (openstack-test--make-resource-buffer))
        (main (selected-window))
        (other nil))
    (unwind-protect
        (with-current-buffer buf
          (openstack-test--with-manual-fetch
              (lambda (id data)
                (openstack-test--render-detail "Server" id data nil))
            (openstack--refresh)
            (let ((old (make-hash-table :test #'equal))
                  (new (make-hash-table :test #'equal)))
              (dotimes (index 30)
                (let ((field (format "field_%02d" index)))
                  (puthash field "value" old)
                  (puthash field "value" new)))
              (puthash "field_00" "other" new)
              (funcall success-fn old)
              (setq other (split-window))
              (set-window-buffer other buf)
              (goto-char (point-min))
              (forward-line 12)
              (set-window-start other (point))
              (let ((line (line-number-at-pos (window-start other))))
                (openstack--refresh)
                (funcall success-fn new)
                (should (equal (line-number-at-pos (window-start other))
                               line))))))
      (when (window-live-p other)
        (delete-window other))
      (select-window main)
      (kill-buffer buf))))

(ert-deftest openstack-mode-refresh-error-keeps-content ()
  "A failed fetch keeps the old content and reports in the header line."
  (openstack-test--with-resource-buffer
    (let ((success-fn nil)
          (error-fn nil)
          (content (buffer-string)))
      (setq-local openstack-fetch-function
                  (lambda (_id success error)
                    (setq success-fn success error-fn error)))
      (openstack--refresh)
      (funcall error-fn '(openstack-cli-error :stderr "auth failed"))
      (should (equal (buffer-string) content))
      (should (string-match-p "auth failed" header-line-format))
      (should openstack--last-error)
      ;; The next successful fetch clears the error.
      (openstack--refresh)
      (funcall success-fn "fine")
      (should-not header-line-format)
      (should-not openstack--last-error))))

(ert-deftest openstack-mode-kill-buffer-cancels-fetch ()
  "Killing the buffer deletes an in-flight fetch process."
  (let ((buf (openstack-test--make-resource-buffer))
        (proc nil))
    (unwind-protect
        (with-current-buffer buf
          (setq-local openstack-fetch-function
                      (lambda (_id _success _error)
                        (setq proc (start-process
                                    "openstack-test-fetch" nil
                                    "sleep" "60"))))
          (openstack--refresh)
          (should (processp openstack--pending))
          (kill-buffer buf)
          (should-not (process-live-p proc)))
      (when (buffer-live-p buf)
        (kill-buffer buf))
      (when (process-live-p proc)
        (delete-process proc)))))

(ert-deftest openstack-mode-stale-p-throttles-refreshes ()
  "`openstack--buffer-stale-p' throttles to `openstack-refresh-interval'."
  (openstack-test--with-resource-buffer
    (let ((openstack-refresh-interval 30)
          (openstack-refresh-visible-only nil))
      (setq-local openstack--last-fetch-time (float-time))
      (should-not (openstack--buffer-stale-p))
      (setq-local openstack--last-fetch-time (- (float-time) 31))
      (should (openstack--buffer-stale-p))
      ;; An in-flight fetch is never interrupted.
      (setq-local openstack--pending t)
      (should-not (openstack--buffer-stale-p)))))

(ert-deftest openstack-mode-stale-p-skips-hidden-buffers ()
  "Hidden buffers are never stale with `openstack-refresh-visible-only'.
Buried resource buffers must not cost API calls for the rest of
the session."
  (openstack-test--with-resource-buffer
    (setq-local openstack--last-fetch-time (- (float-time) 300))
    (let ((openstack-refresh-visible-only t))
      (should-not (openstack--buffer-stale-p)))
    (let ((openstack-refresh-visible-only nil))
      (should (openstack--buffer-stale-p)))))

(ert-deftest openstack-mode-refresh-unchanged-hash-data-keeps-point ()
  "Unchanged parsed JSON (hash tables) counts as unchanged data.
`equal' compares hash tables by identity, so the pipeline uses
`openstack--data-equal-p' for the comparison."
  (openstack-test--with-resource-buffer
    (let ((success-fn nil)
          (renders 0))
      (setq-local openstack-fetch-function
                  (lambda (_id success _error)
                    (setq success-fn success)))
      (setq-local openstack-render-function
                  (lambda (_id data)
                    (setq renders (1+ renders))
                    (insert (gethash "name" data))))
      (setq-local openstack-render-manages-buffer nil)
      (openstack--refresh)
      (funcall success-fn
               (json-parse-string
                "{\"name\": \"web-1\", \"status\": \"ACTIVE\"}"))
      (should (= renders 1))
      ;; Same content in a fresh hash table: no re-render.
      (openstack--refresh)
      (funcall success-fn
               (json-parse-string
                "{\"name\": \"web-1\", \"status\": \"ACTIVE\"}"))
      (should (= renders 1))
      ;; Changed content re-renders.
      (openstack--refresh)
      (funcall success-fn
               (json-parse-string
                "{\"name\": \"web-1\", \"status\": \"SHUTOFF\"}"))
      (should (= renders 2)))))

(ert-deftest openstack-mode-refresh-fetcher-error-does-not-freeze ()
  "A fetcher that signals reports the error and stays refreshable."
  (openstack-test--with-resource-buffer
    (setq-local openstack-fetch-function
                (lambda (_id _success _error)
                  (user-error "Bad fetch args")))
    (openstack--refresh)
    (should-not openstack--pending)
    (should openstack--last-error)
    (should (string-match-p "Bad fetch args" header-line-format))
    ;; The buffer keeps accepting refreshes.
    (setq-local openstack-fetch-function
                (lambda (_id success _error)
                  (funcall success "fine")))
    (openstack--refresh)
    (should-not openstack--last-error)
    (should-not openstack--pending)))

(ert-deftest openstack-mode-refresh-requested-while-busy ()
  "A manual refresh during a running fetch is not swallowed.
It runs as soon as the running fetch completes."
  (openstack-test--with-resource-buffer
    (let ((calls 0)
          (success-fn nil))
      (setq-local openstack-fetch-function
                  (lambda (_id success _error)
                    (setq calls (1+ calls))
                    (setq success-fn success)))
      (openstack--refresh)
      ;; Like a user pressing g while the fetch runs.
      (openstack--refresh)
      (should (= calls 1))
      (should openstack--refresh-requested)
      (funcall success-fn "data")
      ;; The pending request triggered a follow-up fetch.
      (should (= calls 2))
      (should openstack--pending)
      (should-not openstack--refresh-requested)
      (funcall success-fn "data")
      (should-not openstack--pending))))

(ert-deftest openstack-mode-auto-revert-wiring ()
  "`openstack-mode' hands refreshing to `auto-revert-mode'."
  (dolist (setting '(t nil))
    (let ((buf (generate-new-buffer " *openstack-test*")))
      (unwind-protect
          (with-current-buffer buf
            (let ((openstack-auto-revert setting))
              (openstack-mode)
              (should (eq buffer-stale-function
                          #'openstack--buffer-stale-p))
              (if setting
                  (should auto-revert-mode)
                (should-not auto-revert-mode))))
        (kill-buffer buf)))))

(ert-deftest openstack-mode-switch-cancels-in-flight-fetch ()
  "A derived mode superseding this one starts from a clean slate.
`openstack--pending' is permanent-local, so the new mode body
sees the old mode's fetch and can kill its process; the cached view resets, so the new renderer draws its own."
  (let ((buf (openstack-test--make-resource-buffer))
        (proc nil))
    (unwind-protect
        (with-current-buffer buf
          (setq-local openstack-fetch-function
                      (lambda (_id _success _error)
                        (setq proc (start-process
                                    "openstack-test-fetch" nil
                                    "sleep" "60"))))
          (openstack--refresh)
          (should (processp openstack--pending))
          (openstack-test-child-mode)
          (should-not (process-live-p proc))
          (should-not openstack--pending)
          ;; The resource identity survives the switch, while the
          ;; cached view resets: the new renderer draws its own.
          (should (equal openstack--id "res-123"))
          (should-not openstack--rendered)
          (openstack--refresh)
          (should openstack--rendered)
          (should (string-match-p "ID: res-123" (buffer-string))))
      (when (buffer-live-p buf)
        (kill-buffer buf))
      (when (process-live-p proc)
        (delete-process proc)))))

;;; Generic resource helpers

(ert-deftest openstack-format-value-cases ()
  "Value formatting: nil, empty, booleans, scalars and nested data."
  (should (equal (openstack--format-value nil) "-"))
  (should (equal (openstack--format-value "") "-"))
  (should (equal (openstack--format-value "ACTIVE") "ACTIVE"))
  (should (equal (openstack--format-value 2) "2"))
  (should (equal (openstack--format-value t) "true"))
  ;; A list of plain values prints as text, a nested one as JSON.
  (should (equal (openstack--format-value '(1 2)) "1, 2"))
  (should (equal (openstack--format-value '("subnet-1" "subnet-2"))
                 "subnet-1, subnet-2"))
  (should (equal (openstack--format-value '("latest")) "latest"))
  (should (equal (openstack--format-value '((1 2) 3)) "[[1,2],3]"))
  (let ((table (make-hash-table :test #'equal)))
    (puthash "a" 1 table)
    (should (equal (openstack--format-value (list table))
                   "[{\"a\":1}]")))
  ;; A formatter from `openstack-value-formatters' wins for its field,
  ;; and field names compare without case.
  (let ((openstack-value-formatters '(("size" . openstack--format-size))))
    (should (equal (openstack--format-value 234881024 "size") "224M"))
    (should (equal (openstack--format-value 0 "Size") "0"))
    (should (equal (openstack--format-value 5 "other") "5"))
    (should (equal (openstack--format-value nil "size") "-"))))

(ert-deftest openstack-render-fields-orders-and-sorts ()
  "The detail map lists Name and ID first, then FIELDS, then the rest.
Missing fields are skipped and nested values render as JSON."
  (let ((data (with-temp-buffer
                (insert "{\"name\": \"data-1\", \"status\": \"in-use\", "
                        "\"zzz\": \"late\", \"aaa\": {\"k\": 1}, "
                        "\"size\": 20, \"host\": null}")
                (goto-char (point-min))
                (json-parse-buffer :object-type 'hash-table
                                   :array-type 'list
                                   :null-object nil
                                   :false-object nil)))
        (inhibit-read-only t))
    (with-temp-buffer
      (openstack-test--render-detail "Volume" "vol-1" data
                                     '("name" "size" "missing"))
      (let ((text (buffer-string)))
        (should (string-match-p "^Name: +data-1$" text))
        (should (string-match-p "^ID: +vol-1$" text))
        (should (< (string-match "^Name: +data-1$" text)
                   (string-match "^ID: +vol-1$" text)
                   (string-match "^size: +20$" text)
                   (string-match "^aaa: +{\"k\":1}$" text)
                   (string-match "^status: +in-use$" text)
                   (string-match "^zzz: +late$" text)))
        (should-not (string-match-p "^missing:" text))
        (should-not (string-match-p "^host:" text))))))

(ert-deftest openstack-render-fields-aligns-values ()
  "Every value starts past the longest field name, one column for all.
A volume detail buffer lines up like a table, however much the
field names differ in length."
  (let ((data (json-parse-string
               (concat "{\"name\": \"data-1\", \"status\": \"active\", "
                       "\"size\": 1, \"container_format\": \"bare\"}")
               :object-type 'hash-table :array-type 'list)))
    (with-temp-buffer
      (openstack-test--render-detail "Volume" nil data
                                     '("name" "status" "size"
                                       "container_format"))
      (let ((columns nil)
            (longest "container_format")
            (case-fold-search nil))
        (goto-char (point-min))
        (while (not (eobp))
          (when (looking-at "\\([A-Za-z_]+\\): +\\(\\S-\\)")
            (goto-char (match-beginning 2))
            (push (current-column) columns)
            (beginning-of-line))
          (forward-line 1))
        (should (= (length columns) 4))
        ;; One column: every entry matches the first.
        (should (equal columns (make-list (length columns) (car columns))))
        (should (= (car columns) (+ 2 (length longest))))))))

(ert-deftest openstack-resource-render-returns-the-same-text-as-the-buffer ()
  "The pure renderer and the buffer renderer write the same text.
A caller without a buffer gets the field order and the faces of
the resource definition."
  (let* ((data (openstack-test--parse
                (concat "{\"id\": \"srv-1\", \"name\": \"web-1\", "
                        "\"status\": \"ACTIVE\"}")))
         (text (openstack-resource-render "server" data))
         (buffer-text (with-temp-buffer
                        (openstack-test--render-detail
                         "Server" "srv-1" data
                         (openstack-resource-fields "server"))
                        (buffer-string))))
    (should (equal text buffer-text))
    (should (string-match-p "^Name: +web-1\n" text))
    (should (string-match-p "^ID: +srv-1\n" text))
    (let ((position (string-match "srv-1" text)))
      (should (equal (get-text-property position 'openstack-id text)
                     "srv-1")))))

(ert-deftest openstack-resource-render-takes-an-id ()
  "An explicit ID wins over the fields of the data."
  (let ((data (openstack-test--parse "{\"id\": \"srv-1\"}")))
    (let ((text (openstack-resource-render "server" data "srv-9")))
      (should (string-match-p "^ID: +srv-9\n" text))
      (should-not (string-match-p "srv-1" text)))
    (should (string-match-p
             "^ID: +srv-9\n"
             (openstack-resource-render "server" nil "srv-9")))
    (should-error (openstack-resource-render "nope" data)
                  :type 'openstack-resource-error)))

(ert-deftest openstack-resource-render-allows-empty-data ()
  "Documented nil or empty DATA renders without error."
  (should (equal (openstack-resource-render "server" nil) ""))
  (should (equal (openstack-resource-render
                  "server" (make-hash-table :test #'equal))
                 "")))

(ert-deftest openstack-resource-render-strips-section-properties ()
  "The exported string has no section keymap and uses the field-name face."
  (let* ((data (openstack-test--parse
                "{\"name\": \"ubuntu\", \"properties\": {\"arch\": \"x86_64\"}}"))
         (text (openstack-resource-render "image" data))
         (heading (string-match "^properties" text))
         (label (string-match "^Name" text)))
    (should heading)
    (should label)
    (should-not (get-text-property heading 'keymap text))
    (should-not (get-text-property heading 'magit-section text))
    (should (eq (get-text-property label 'face text) 'openstack-field-name))
    (should (eq (get-text-property label 'font-lock-face text)
                'openstack-field-name))))

(ert-deftest openstack-resource-render-uses-value-formatters ()
  "The pure renderer applies the formatters of the definition."
  (let ((data (openstack-test--parse
               "{\"id\": \"img-1\", \"name\": \"ubuntu\", \"size\": 234881024}")))
    (should (string-match-p "^size: +224M$"
                            (openstack-resource-render "image" data)))
    (should (equal (plist-get (openstack-resource-definition "image")
                              :value-formatters)
                   '(("size" . openstack--format-size)
                     ("virtual_size" . openstack--format-size))))))

(ert-deftest openstack-render-fields-expands-properties ()
  "A hash-table `properties' value prints as a sorted section.
Keys sort by name and their values line up past the longest key,
instead of one JSON dump."
  (let ((data (json-parse-string
               (concat "{\"name\": \"ubuntu-24.04\", "
                       "\"status\": \"active\", \"zzz_last\": \"late\", "
                       "\"properties\": {\"os_hash_value\": \"8cb9b\", "
                       "\"os_hidden\": \"false\", "
                       "\"os_hash_algo\": \"sha512\"}}")
               :object-type 'hash-table :array-type 'list)))
    (with-temp-buffer
      (openstack-test--render-detail "Image" nil data '("name" "status"))
      (let ((text (buffer-string))
            (plain (buffer-substring-no-properties
                    (point-min) (point-max))))
        (should (string-match-p "^properties (3)$" text))
        (should (string-match-p "^os_hash_algo +sha512$" text))
        (should (string-match-p "^os_hash_value +8cb9b$" text))
        (should (string-match-p "^os_hidden +false$" text))
        ;; The property section sorts with the remaining fields.
        (should (< (string-match "^properties (3)$" text)
                   (string-match "^zzz_last:" text)))
        ;; Keys keep name order, and no JSON braces survive.
        (should (< (string-match "^os_hash_algo" text)
                   (string-match "^os_hash_value" text)
                   (string-match "^os_hidden" text)))
        (should-not (string-match-p "\"os_hash_algo\"" plain))))))

(ert-deftest openstack-render-fields-expands-locations ()
  "A `locations' list of hash tables expands to numbered sections.
Keys sort by name and the values align past the longest key."
  (let ((data (json-parse-string
               (concat "{\"name\": \"ubuntu-24.04\", "
                       "\"status\": \"active\", "
                       "\"locations\": ["
                       "{\"url\": \"rbd://80ec/image\", "
                       "\"metadata\": {\"store\": \"rbd\"}}, "
                       "{\"url\": \"swift://images/ubuntu\"}]}")
               :object-type 'hash-table :array-type 'list)))
    (with-temp-buffer
      (openstack-test--render-detail "Image" nil data '("name" "status"))
      (let ((text (buffer-string))
            (plain (buffer-substring-no-properties
                    (point-min) (point-max))))
        (should (string-match-p "^locations (2)$" text))
        (should (string-match-p "^  metadata +{\"store\":\"rbd\"}$" text))
        (should (string-match-p "^  url +rbd://80ec/image$" text))
        (should (string-match-p "^  url +swift://images/ubuntu$" text))
        (should-not (string-match-p "\"url\"" plain))))))

(ert-deftest openstack-render-fields-expands-nested-locations ()
  "The Glance `locations' attribute inside `properties' expands too.
The client flattens that attribute into the properties hash, so
the renderer must not leave it as one JSON line."
  (let ((data (json-parse-string
               (concat "{\"name\": \"ubuntu-24.04\", "
                       "\"properties\": {\"os_hash_algo\": \"sha512\", "
                       "\"locations\": [{\"url\": \"rbd://80ec/image\", "
                       "\"metadata\": {\"store\": \"rbd\"}}]}}")
               :object-type 'hash-table :array-type 'list)))
    (with-temp-buffer
      (openstack-test--render-detail "Image" nil data '("name"))
      (let ((text (buffer-string)))
        (should (string-match-p "^properties (2)$" text))
        (should (string-match-p "^ *locations (1)$" text))
        (should (string-match-p
                 "^ *metadata +{\"store\":\"rbd\"}$" text))
        (should (string-match-p
                 "^ *url +rbd://80ec/image$" text))
        (should (string-match-p "^os_hash_algo +sha512$" text))
        (should-not (string-match-p "\\[{\"url\"" text))))))

(ert-deftest openstack-render-fields-prints-references-per-line ()
  "A field of `openstack-reference-fields' prints one ID per section item.
Every ID takes the `openstack-id' face, the `openstack-id'
property and its resource type, and the lines stay one per ID."
  (let ((data (json-parse-string
               (concat "{\"name\": \"provider\", "
                       "\"subnets\": [\"subnet-1\", \"subnet-2\"]}")
               :object-type 'hash-table :array-type 'list))
        (openstack-reference-fields '(("subnets" . "subnet"))))
    (with-temp-buffer
      (openstack-test--render-detail "Network" "net-1" data
                                     '("name" "subnets"))
      (let ((text (buffer-string)))
        (should (string-match-p "^subnets (2)$" text))
        (should (string-match-p "^subnet-1$" text))
        (should (string-match-p "^subnet-2$" text))
        (should-not (string-match-p "," text))
        (dolist (id '("subnet-1" "subnet-2"))
          (goto-char (point-min))
          (search-forward id)
          (should (= (current-column) (length id)))
          (should (eq (get-text-property (match-beginning 0) 'face)
                      'openstack-id))
          (should (equal (get-text-property (match-beginning 0)
                                            'openstack-id)
                         id))
          (should (equal (get-text-property (match-beginning 0)
                                            'openstack-ref-type)
                         "subnet"))
          (should (eq (get-text-property (match-beginning 0) 'mouse-face)
                      'highlight)))))))

(ert-deftest openstack-render-fields-single-reference-is-a-link ()
  "A registered field that holds one ID prints one link.
Every resource names its `project_id', and a project has a mode."
  (let ((data (openstack-test--parse
               "{\"name\": \"web-1\", \"project_id\": \"proj-1\"}"))
        (opened nil))
    (with-temp-buffer
      (openstack-test--render-detail "Server" "srv-1" data '("name"))
      (should (string-match-p "^project_id: +proj-1$" (buffer-string)))
      (goto-char (point-min))
      (search-forward "proj-1")
      (goto-char (match-beginning 0))
      (should (equal (get-text-property (point) 'openstack-ref-type) "project"))
      (should (get-text-property (point) 'button))
      (should (equal (get-text-property (point) 'help-echo)
                     "Open project proj-1"))
      (cl-letf (((symbol-function 'openstack-project-display)
                 (lambda (id) (setq opened id))))
        (openstack-display-at-point)))
    (should (equal opened "proj-1"))))

(ert-deftest openstack-render-fields-single-id-stays-plain ()
  "A single ID of an unregistered field stays plain text."
  (let ((data (openstack-test--parse
               "{\"name\": \"web-1\", \"user_id\": \"user-1\"}")))
    (with-temp-buffer
      (openstack-test--render-detail "Server" "srv-1" data '("name"))
      (should (string-match-p "^user_id: +user-1$" (buffer-string)))
      (goto-char (point-min))
      (search-forward "user-1")
      (should-not (get-text-property (match-beginning 0) 'button))
      (should-not (get-text-property (match-beginning 0) 'openstack-id)))))

(ert-deftest openstack-project-domain-links ()
  "Project domain_id and top-level parent_id open the domain."
  (let ((data (openstack-test--parse
               (concat "{\"id\": \"proj-1\", \"name\": \"demo\", "
                       "\"domain_id\": \"default\", "
                       "\"parent_id\": \"default\"}"))))
    (with-temp-buffer
      (openstack-test--render-detail "Project" "proj-1" data '("name"))
      (dolist (field '("domain_id" "parent_id"))
        (goto-char (point-min))
        (should (re-search-forward
                 (concat "^" (regexp-quote field) ": +\\(default\\)$")
                 nil t))
        (goto-char (match-beginning 1))
        (should (eq (get-text-property (point) 'face) 'openstack-id))
        (should (equal (get-text-property (point) 'openstack-ref-type)
                       "domain"))
        (should (get-text-property (point) 'button))
        (should (equal (get-text-property (point) 'openstack-id)
                       "default"))))))

(ert-deftest openstack-project-list-detail-domain-id-links-domain ()
  "A project list row detail links its Domain ID column to the domain."
  (let ((data (openstack-test--parse
               (concat "{\"ID\": \"proj-1\", \"Name\": \"demo\", "
                       "\"Domain ID\": \"default\"}"))))
    (with-temp-buffer
      (openstack-test--render-detail "Project" "proj-1" data nil)
      (goto-char (point-min))
      (should (re-search-forward "^Domain ID: +\\(default\\)$" nil t))
      (goto-char (match-beginning 1))
      (should (equal (get-text-property (point) 'openstack-ref-type)
                     "domain"))
      (should (eq (get-text-property (point) 'face) 'openstack-id)))))

(ert-deftest openstack-project-nested-parent-links-project ()
  "Project parent_id different from domain_id opens the parent project."
  (let ((data (openstack-test--parse
               (concat "{\"id\": \"proj-1\", \"name\": \"demo\", "
                       "\"domain_id\": \"default\", "
                       "\"parent_id\": \"proj-parent\"}")))
        (opened nil))
    (with-temp-buffer
      (openstack-test--render-detail "Project" "proj-1" data '("name"))
      (goto-char (point-min))
      (should (re-search-forward "^parent_id: +\\(proj-parent\\)$" nil t))
      (let ((start (match-beginning 1)))
        (goto-char start)
        (should (eq (get-text-property start 'face) 'openstack-id))
        (should (equal (get-text-property start 'openstack-ref-type) "project"))
        (cl-letf (((symbol-function 'openstack-project-display)
                   (lambda (id) (setq opened id))))
          (push-button start)))
      (should (equal opened "proj-parent")))))

(ert-deftest openstack-render-fields-addresses-block ()
  "A server addresses hash prints one network per line.
Every network names itself, and its addresses follow, sorted and
separated by a comma."
  (let ((data (openstack-test--parse
               (concat "{\"name\": \"web-1\", \"addresses\": {"
                       "\"private\": [{\"addr\": \"10.0.0.6\"}, "
                       "{\"addr\": \"10.0.0.5\"}], "
                       "\"public\": [{\"addr\": \"192.0.2.7\"}]}}"))))
    (with-temp-buffer
      (openstack-test--render-detail "Server" "srv-1" data '("name"))
      (let ((text (buffer-string)))
        (should (string-match-p "^addresses (2)$" text))
        (should (string-match-p "^private +10\\.0\\.0\\.5, 10\\.0\\.0\\.6$"
                                text))
        (should (string-match-p "^public +192\\.0\\.2\\.7$" text))
        (should-not (string-match-p "\\[" text)))
      (let ((section (openstack-test--section '("addresses"))))
        (should section)
        (should (oref section content))))))

(ert-deftest openstack-render-fields-record-list-is-a-block ()
  "A field that holds a list of records prints an indented block.
The volume attachments and the server security groups stop being
one JSON line."
  (let ((data (openstack-test--parse
               (concat "{\"name\": \"vol-1\", \"attachments\": ["
                       "{\"server_id\": \"srv-1\", "
                       "\"device\": \"/dev/vdb\"}]}"))))
    (with-temp-buffer
      (openstack-test--render-detail "Volume" "vol-1" data '("name"))
      (let ((text (buffer-string)))
        (should (string-match-p "^attachments (1)$" text))
        (should (string-match-p "^  device +/dev/vdb$" text))
        (should (string-match-p "^  server_id +srv-1$" text))
        (should-not (string-match-p "\\[{" text))))))

(ert-deftest openstack-render-fields-references-mark-changed ()  "A reference list that differs from the last render takes the change face."
  (let ((data (json-parse-string
               "{\"subnets\": [\"subnet-1\", \"subnet-2\"]}"
               :object-type 'hash-table :array-type 'list))
        (previous (json-parse-string "{\"subnets\": [\"subnet-1\"]}"
                                     :object-type 'hash-table
                                     :array-type 'list))
        (openstack-reference-fields '(("subnets" . "subnet")))
        (inhibit-read-only t))
    (with-temp-buffer
      (let ((openstack--previous-data previous))
        (openstack-test--render-detail "Network" nil data '("subnets")))
      (should (equal (openstack-test--face-at "subnet-1")
                     '(openstack-field-changed openstack-id))))))

(ert-deftest openstack-render-fields-references-need-a-known-field ()
  "A list of IDs stays comma-separated unless a field claims the type."
  (let ((data (json-parse-string
               "{\"subnets\": [\"subnet-1\", \"subnet-2\"]}"
               :object-type 'hash-table :array-type 'list))
        (openstack-reference-fields nil))
    (with-temp-buffer
      (openstack-test--render-detail "Network" nil data '("subnets"))
      (should (string-match-p "^subnets: +subnet-1, subnet-2$"
                              (buffer-string))))))

(ert-deftest openstack-refresh-collection-without-id ()
  "A collection buffer refreshes without a resource ID.
The fetcher receives nil as the ID; without the
`openstack-collection' flag the same buffer would not refresh."
  (let ((buf (generate-new-buffer " *openstack-test*"))
        (ids-seen nil))
    (unwind-protect
        (with-current-buffer buf
          (openstack-mode)
          (let ((openstack-fetch-function
                 (lambda (id success-fn _error-fn)
                   (push id ids-seen)
                   (funcall success-fn nil))))
            (should (null openstack--id))
            (openstack--refresh)
            (should (null openstack--pending))
            (should (null ids-seen))
            (setq-local openstack-collection t)
            (openstack--refresh)
            (should (equal ids-seen '(nil)))
            (should openstack--rendered)))
      (kill-buffer buf))))

;;; Navigation

(ert-deftest openstack-list-render-propertizes-rows-with-id ()
  "Data rows carry their resource row object and visible ID."
  (let ((data (with-temp-buffer
                (insert "[{\"ID\": \"id-1\", \"Name\": \"web-1\"}, "
                        "{\"ID\": \"id-2\", \"Name\": \"web-2\"}]")
                (goto-char (point-min))
                (json-parse-buffer :object-type 'hash-table
                                   :array-type 'list
                                   :null-object nil
                                   :false-object nil))))
    (with-temp-buffer
      (openstack-list-render "(none)" data '("ID" "Name"))
      (goto-char (point-min))
      (let ((row (list-mode-row-at-point)))
        (should (openstack-list-row-p row))
        (should (equal (openstack-list-row-id row) "id-1")))
      (should (equal (get-text-property (point) 'openstack-id) "id-1"))
      (should (eq (get-text-property (point) 'mouse-face) 'highlight))
      (search-forward "web-1")
      (should (equal (get-text-property (match-beginning 0) 'openstack-id)
                     "id-1"))
      (search-forward "id-2")
      (should (equal (get-text-property (match-beginning 0) 'openstack-id)
                     "id-2"))
      (should (equal (thing-at-point 'openstack-id t) "id-2")))))

(ert-deftest openstack-list-render-keeps-buffer-unmodified ()
  "A rendered table stays unmodified, with rows and without them."
  (dolist (data (list nil
                       (openstack-test--parse
                        "[{\"ID\": \"id-1\", \"Name\": \"web-1\"}]")))
    (with-temp-buffer
      (openstack-list-render "(none)" data '("ID" "Name"))
      (should-not (buffer-modified-p)))))

(ert-deftest openstack-render-fields-propertizes-id ()
  "The ID field carries `openstack-id' and other fields do not."
  (let ((data (with-temp-buffer
                (insert "{\"id\": \"vol-1\", \"name\": \"data-1\", "
                        "\"size\": 20}")
                (goto-char (point-min))
                (json-parse-buffer :object-type 'hash-table
                                   :array-type 'list
                                   :null-object nil
                                   :false-object nil)))
        (inhibit-read-only t))
    (with-temp-buffer
      (openstack-test--render-detail "Volume" "vol-1" data '("name"))
      (goto-char (point-min))
      (search-forward "vol-1")
      (should (equal (get-text-property (match-beginning 0) 'openstack-id)
                     "vol-1"))
      (should-not (search-forward "vol-1" nil t))
      ;; Other fields do not carry it.
      (goto-char (point-min))
      (search-forward "data-1")
      (should (null (get-text-property (match-beginning 0) 'openstack-id))))))

(ert-deftest openstack-render-fields-id-is-a-button ()
  "The ID field is a text button that opens the resource of its type.
The type carries the mouse face and the tooltip, so a renderer
names neither and `push-button' reaches the display command."
  (let* ((data (with-temp-buffer
                (insert "{\"id\": \"vol-1\", \"name\": \"data-1\", "
                        "\"size\": 20}")
                (goto-char (point-min))
                (json-parse-buffer :object-type 'hash-table
                                   :array-type 'list
                                   :null-object nil
                                   :false-object nil)))
         (opened nil))
    (with-temp-buffer
      (openstack-test--render-detail "Volume" "vol-1" data '("name"))
      (goto-char (point-min))
      (search-forward "vol-1")
      (let ((start (match-beginning 0)))
        (should (get-text-property start 'button))
        (should (eq (button-type start) 'openstack-object))
        (should (eq (get-text-property start 'face) 'openstack-id))
        (should (eq (get-text-property start 'mouse-face) 'highlight))
        (should (equal (get-text-property start 'help-echo)
                       "Open vol-1"))
        (cl-letf (((symbol-function 'openstack-volume-display)
                   (lambda (id) (setq opened id))))
          (push-button start)))
      (should (equal opened "vol-1")))))

(ert-deftest openstack-render-fields-reference-is-a-button ()
  "A reference names its resource type in the tooltip.
The button keeps the `openstack-ref-type' property, so the action
opens the resource of that type."
  (let ((data (with-temp-buffer
                (insert "{\"name\": \"provider\", "
                        "\"subnets\": [\"subnet-1\"]}")
                (goto-char (point-min))
                (json-parse-buffer :object-type 'hash-table
                                   :array-type 'list
                                   :null-object nil
                                   :false-object nil)))
        (openstack-reference-fields '(("subnets" . "subnet"))))
    (with-temp-buffer
      (openstack-test--render-detail "Network" "net-1" data
                                     '("name" "subnets"))
      (goto-char (point-min))
      (search-forward "subnet-1")
      (let ((start (match-beginning 0)))
        (should (get-text-property start 'button))
        (should (equal (get-text-property start 'openstack-ref-type) "subnet"))
        (should (equal (get-text-property start 'help-echo)
                       "Open subnet subnet-1"))
        (should (eq (get-text-property start 'face) 'openstack-id))))))

(ert-deftest openstack-button-follows-one-click-in-a-show-buffer ()
  "A show buffer follows one click; a list buffer keeps it for the row."
  (with-temp-buffer
    (openstack-mode)
    (should (openstack--button-follow-mouse-1-p nil)))
  (with-temp-buffer
    (openstack-list-mode)
    (should-not (openstack--button-follow-mouse-1-p nil))))

(ert-deftest openstack-buffer-returns-without-selecting ()
  "`openstack-buffer' builds and refreshes the buffer, and stops.
The caller keeps the current buffer, so a library consumer reads or
shows the buffer itself."
  (let ((origin (current-buffer))
        (name (format "%s <res-1>" openstack-buffer-name)))
    (unwind-protect
        (let ((buf (openstack-buffer "res-1")))
          (should (buffer-live-p buf))
          (should (equal (buffer-name buf) name))
          (should (eq (current-buffer) origin))
          (with-current-buffer buf
            (should (derived-mode-p 'openstack-mode))
            (should (equal openstack--id "res-1"))))
      (when-let* ((buf (get-buffer name)))
        (kill-buffer buf)))))

(ert-deftest openstack-list-render-to-string-builds-the-table ()
  "The table string carries the columns of the list mode.
A numeric column turns right-aligned and a missing name shows a
dash, exactly as in the buffer."
  (let* ((rows (openstack-test--parse
                (concat "[{\"ID\": \"srv-1\", \"Name\": \"web-1\", "
                        "\"Size\": 20}, "
                        "{\"ID\": \"srv-2\", \"Name\": \"\", "
                        "\"Size\": 5}]")))
         (text (openstack-resource-render-list "server" rows)))
    (should (string-match-p "^ID +Name +Size$" text))
    (should (string-match-p "^srv-1 +web-1 +20$" text))
    (should (string-match-p "^srv-2 +- +5$" text))
    ;; The numbers line up on their right edge.
    (let* ((lines (cdr (split-string text "\n" t)))
           (ends (mapcar #'length lines)))
      (should (equal ends (make-list (length ends) (car ends)))))))

(ert-deftest openstack-list-render-to-string-empty ()
  "An empty list renders the placeholder of the definition."
  (should (equal (openstack-resource-render-list "server" nil)
                 "(no servers)\n"))
  (should-error (openstack-resource-render-list "nope" nil)
                :type 'openstack-resource-error))

(ert-deftest openstack-display-at-point-needs-id ()
  "Point without an `openstack-id' property signals a user-error."
  (with-temp-buffer
    (openstack-mode)
    (let ((inhibit-read-only t))
      (insert "no id here"))
    (goto-char (point-min))
    (should-error (openstack-display-at-point) :type 'user-error)))

(ert-deftest openstack-display-at-point-opens-resource ()
  "The resource at point is opened via `openstack-show-command'."
  (let ((shown nil))
    (with-temp-buffer
      (openstack-mode)
      (let ((inhibit-read-only t))
        (insert "ID: " (propertize "res-9" 'openstack-id "res-9") "\n"))
      (goto-char (point-min))
      (search-forward "res-9")
      (goto-char (match-beginning 0))
      (let ((openstack-show-command
             (lambda (id) (setq shown id))))
        (openstack-display-at-point)))
    (should (equal shown "res-9"))))

(ert-deftest openstack-display-at-point-opens-reference-type ()
  "A reference ID opens with the display command of its type.
The `openstack-ref-type' property wins over the buffer-local
`openstack-show-command', so a subnet opens in its own buffer
once a subnet mode exists."
  (let ((shown nil)
        (openstack-resource-types
         '(("subnet" openstack-subnet-mode openstack-subnet-display))))
    (with-temp-buffer
      (openstack-mode)
      (let ((inhibit-read-only t))
        (insert "subnets: "
                (propertize "subnet-9" 'openstack-id "subnet-9"
                            'openstack-ref-type "subnet")
                "\n"))
      (goto-char (point-min))
      (search-forward "subnet-9")
      (goto-char (match-beginning 0))
      (cl-letf (((symbol-function 'openstack-subnet-display)
                 (lambda (id) (setq shown id)))
                (openstack-show-command
                 (lambda (_id) (ert-fail "wrong display command"))))
        (openstack-display-at-point)))
    (should (equal shown "subnet-9"))))

(ert-deftest openstack-display-at-point-reference-without-mode ()
  "A reference type without a display command signals a user-error."
  (with-temp-buffer
    (openstack-mode)
    (let ((inhibit-read-only t)
          (openstack-resource-types nil))
      (insert (propertize "subnet-9" 'openstack-id "subnet-9"
                                        'openstack-ref-type "subnet"))
      (goto-char (point-min))
      (should-error (openstack-display-at-point) :type 'user-error))))

(ert-deftest openstack-mode-keymap-navigation ()
  "RET and `mouse-2' open the resource at point."
  (should (eq (lookup-key openstack-mode-map (kbd "RET"))
              #'openstack-display-at-point))
  (should (eq (lookup-key openstack-mode-map [mouse-1])
              #'openstack--mouse-visit))
  (should (eq (lookup-key openstack-mode-map [mouse-2])
              #'openstack-mouse-display-at-point))
  (should (eq (lookup-key openstack-mode-map (kbd "o"))
              #'openstack-open-other-window))
  (should (eq (lookup-key openstack-mode-map (kbd "J"))
              #'openstack-json-view)))

(ert-deftest openstack-open-other-window-keeps-the-selected-window ()
  "`openstack-open-other-window' opens the resource in another window.
It runs `openstack-display-at-point' under a display action that
avoids the selected window, so every display path behaves alike."
  (with-temp-buffer
    (openstack-mode)
    (let ((action nil)
          (shown nil))
      (cl-letf (((symbol-function 'openstack-display-at-point)
                 (lambda ()
                   (setq action display-buffer-overriding-action
                         shown openstack--id))))
        (setq-local openstack--id "srv-1")
        (openstack-open-other-window))
      (should (equal shown "srv-1"))
      (should (equal (car action)
                     '(display-buffer-reuse-window
                       display-buffer-pop-up-window)))
      (should (eq (cdr (assq 'inhibit-same-window (cdr action))) t)))))

;;; JSON view

(defmacro openstack-test--with-json-source (data &rest body)
  "Show DATA in an OpenStack buffer and open its JSON view.
Binds `source' to the display buffer and `json' to the buffer
that `openstack-json-view' opened, then runs BODY there.  Kill
both buffers afterwards."
  (declare (indent 1) (debug (form body)))
  `(let ((source (generate-new-buffer " *openstack-json-source*"))
         (json nil))
     (unwind-protect
         (progn
           (with-current-buffer source
             (openstack-mode)
             (setq-local openstack--id "srv-1")
             (setq-local openstack--rendered t)
             (setq-local openstack--last-data ,data)
             (openstack-json-view))
           (setq json (buffer-local-value 'openstack--json-buffer source))
           (with-current-buffer json
             ,@body))
       (when (buffer-live-p source) (kill-buffer source))
       (when (buffer-live-p json) (kill-buffer json)))))

(ert-deftest openstack-json-view-renders-last-data ()
  "The JSON buffer holds the pretty printed last fetch result."
  (openstack-test--with-json-source
      (openstack-test--parse "{\"id\": \"srv-1\", \"name\": \"web-1\"}")
    (should (derived-mode-p 'openstack-json-mode))
    (should (equal (buffer-name json) " *openstack-json-source* JSON"))
    (should buffer-read-only)
    (should-not (buffer-modified-p))
    (should (string-match-p "\"name\": \"web-1\"" (buffer-string)))
    (should (string-match-p "^{\n" (buffer-string)))))

(ert-deftest openstack-json-view-reuses-its-buffer ()
  "A second call switches to the same JSON buffer."
  (openstack-test--with-json-source
      (openstack-test--parse "{\"id\": \"srv-1\"}")
    (let ((first json))
      (with-current-buffer source
        (openstack-json-view))
      (should (eq (buffer-local-value 'openstack--json-buffer source) first))
      (should (eq (get-buffer (buffer-name first)) first)))))

(ert-deftest openstack-json-view-follows-a-refresh ()
  "A refresh of the display buffer redraws the JSON buffer."
  (openstack-test--with-json-source
      (openstack-test--parse "{\"id\": \"srv-1\", \"status\": \"BUILD\"}")
    (should (string-match-p "BUILD" (with-current-buffer json
                                      (buffer-string))))
    (with-current-buffer source
      (setq-local openstack--fetch-marker (list nil))
      (setq-local openstack-render-function
                  (lambda (id data)
                    (openstack-test--render-detail "Server" id data
                                                   '("status"))))
      (let ((inhibit-read-only t))
        (openstack--refresh-done
         source openstack--fetch-marker "srv-1"
         (openstack-test--parse
          "{\"id\": \"srv-1\", \"status\": \"ACTIVE\"}")
         nil)))
    (with-current-buffer json
      (should (string-match-p "ACTIVE" (buffer-string)))
      (should-not (string-match-p "BUILD" (buffer-string))))))

(ert-deftest openstack-json-view-rejects-other-buffers ()
  "The command needs an OpenStack display buffer."
  (with-temp-buffer
    (should-error (openstack-json-view) :type 'user-error)))

(ert-deftest openstack-json-major-modes-remap-to-the-view ()
  "Both JSON major modes remap to the JSON view of the buffer."
  (dolist (mode '(openstack-server-mode openstack-server-list-mode))
    (with-temp-buffer
      (funcall mode)
      (dolist (json '(js-json-mode json-ts-mode))
        (should (eq (command-remapping json) #'openstack-json-view))))))

(ert-deftest openstack-export-json-writes-the-last-fetch ()
  "The export writes the parsed data as pretty printed JSON."
  (let ((file (make-temp-file "openstack-export" nil ".json"))
        (data (openstack-test--parse "{\"name\": \"web-1\"}")))
    (unwind-protect
        (with-temp-buffer
          (openstack-server-mode)
          ;; Without a render there is nothing to write.
          (should-error (openstack-export-json file) :type 'user-error)
          (setq-local openstack--last-data data
                      openstack--rendered t)
          (openstack-export-json file)
          (with-temp-buffer
            (insert-file-contents file)
            (let ((text (buffer-string)))
              (should (string-match-p "\"name\": \"web-1\"" text))
              (should (hash-table-p (json-parse-buffer
                                     :object-type 'hash-table))))))
      (delete-file file))))

(ert-deftest openstack-export-json-writes-an-empty-collection ()
  "An empty collection writes the empty JSON array of the view."
  (let ((file (make-temp-file "openstack-export" nil ".json")))
    (unwind-protect
        (with-temp-buffer
          (openstack-server-list-mode)
          (setq-local openstack--rendered t)
          (openstack-export-json file)
          (with-temp-buffer
            (insert-file-contents file)
            (should (equal (buffer-string) "[]"))))
      (delete-file file))))


;;; Things at point

(defconst openstack-test--uuid "6f1e2d3c-0000-4000-8000-0000000000cc"
  "A UUID that no fixture carries, for the thing tests.")

(ert-deftest openstack-id-thing-prefers-property ()
  "The `openstack-id' thing returns the property over the UUID text."
  (with-temp-buffer
    (insert "web-1 " openstack-test--uuid)
    (put-text-property (point-min) (point-max) 'openstack-id "srv-1")
    (goto-char (point-min))
    (should (equal (thing-at-point 'openstack-id t) "srv-1"))
    (should (equal (bounds-of-thing-at-point 'openstack-id)
                   (cons (point-min) (point-max))))
    (search-forward "6f1e2d3c")
    (should (equal (thing-at-point 'uuid t) openstack-test--uuid))))

(ert-deftest openstack-id-thing-without-property-returns-uuid ()
  "Without the property the thing falls back to the UUID under point."
  (with-temp-buffer
    (insert "log line " openstack-test--uuid " end")
    (goto-char (point-min))
    (search-forward "6f1e2d3c")
    (should (equal (thing-at-point 'openstack-id t) openstack-test--uuid))
    (should (equal (bounds-of-thing-at-point 'openstack-id)
                   (bounds-of-thing-at-point 'uuid)))))

(ert-deftest openstack-id-thing-bounds-cover-the-property-run ()
  "The bounds stop where the `openstack-id' property stops."
  (with-temp-buffer
    (insert "name")
    (put-text-property (point-min) (point-max) 'openstack-id "srv-1")
    (insert " tail")
    (goto-char (+ (point-min) 2))
    (should (equal (bounds-of-thing-at-point 'openstack-id)
                   (cons (point-min) (+ (point-min) 4))))
    ;; No property, no ID.
    (goto-char (point-max))
    (should (null (thing-at-point 'openstack-id t)))))

(ert-deftest openstack-mode-uuid-thing-reads-truncated-cell ()
  "A display buffer answers the `uuid' thing from the property.
A narrow table truncates the ID text, so the provider must return
the full ID from the property."
  (let ((buffer (generate-new-buffer " *openstack-thing-test*")))
    (unwind-protect
        (with-current-buffer buffer
          (openstack-mode)
          (let ((inhibit-read-only t))
            (insert "6f1b4\u2026  web-1\n")
            (add-text-properties (point-min) (point-max)
                                 (list 'openstack-id
                                       openstack-test--uuid)))
          (goto-char (+ (point-min) 2))
          (should (equal (thing-at-point 'uuid t) openstack-test--uuid))
          (should (equal (bounds-of-thing-at-point 'openstack-id)
                         (cons (point-min) (point-max)))))
      (kill-buffer buffer))))


;;; Imenu

(ert-deftest openstack-imenu-index-lists-fields ()
  "Field and section lines become imenu entries at their positions."
  (with-temp-buffer
    (openstack-mode)
    (let ((inhibit-read-only t)
          (data (json-parse-string
                 "{\"id\": \"srv-1\", \"name\": \"web-1\", \"status\": \"ACTIVE\"}"
                 :object-type 'hash-table :array-type 'list)))
      (openstack-test--render-detail "Server" "srv-1" data '("name"))
      (let ((index (openstack--imenu-index)))
        (should (equal (mapcar #'car index)
                       '("Name" "ID" "status")))
        (dolist (entry index)
          (goto-char (cdr entry))
          (should (equal (oref (magit-section-at (point)) value)
                         (list (car entry))))
          (should (string-prefix-p (concat (car entry) ":")
                                   (buffer-substring-no-properties
                                    (point) (line-end-position)))))))))

(ert-deftest openstack-list-imenu-index-lists-rows ()
  "Rows become imenu entries, named by name and ID."
  (let ((data (json-parse-string
               "[{\"ID\": \"id-1\", \"Name\": \"web-1\"}, \
                    {\"ID\": \"id-2\", \"Name\": \"\"}]"
               :object-type 'hash-table :array-type 'list)))
    (with-temp-buffer
      (openstack-list-mode)
      (let ((inhibit-read-only t))
        (openstack-list-render "(none)" data '("ID" "Name")))
      (let ((index (openstack-list--imenu-index)))
        (should (equal (mapcar #'car index)
                       '("web-1 (id-1)" "id-2")))
        (dolist (entry index)
          (goto-char (cdr entry))
          (should (get-text-property (point) 'openstack-id)))))))

;;; Sections

(defun openstack-test--properties-data ()
  "Return image data with a `properties' hash table."
  (openstack-test--parse
   (concat "{\"name\": \"ubuntu\", \"status\": \"active\", "
           "\"properties\": {\"os_hash_algo\": \"sha512\", "
           "\"architecture\": \"x86_64\"}}")))

(defun openstack-test--render-properties ()
  "Render the properties fixture into the current show buffer."
  (let ((inhibit-read-only t))
    (openstack-test--render-detail "Image" "img-1"
                                   (openstack-test--properties-data)
                                   '("name"))))

(defun openstack-test--section-values (section)
  "Return the value of every child of SECTION, in order."
  (mapcar (lambda (child) (oref child value))
          (oref section children)))

(ert-deftest openstack-mode-sections ()
  "A show buffer is a detail map rendered as `magit-section' entries.
Every field is a leaf entry and a container value such as
`properties' is a foldable section with counted children."
  (with-temp-buffer
    (openstack-mode)
    (openstack-test--render-properties)
    (should (derived-mode-p 'list-detail-mode))
    (should (derived-mode-p 'magit-section-mode))
    (should (equal (openstack-test--section-values magit-root-section)
                   '(("Name") ("ID") ("properties") ("status"))))
    (let ((properties (openstack-test--section '("properties"))))
      (should properties)
      (should (equal (mapcar (lambda (child)
                               (car (last (oref child value))))
                             (oref properties children))
                     '("architecture" "os_hash_algo"))))
    (should (equal (mapcar #'car (openstack--imenu-index))
                   '("Name" "ID" "properties" "status")))
    (should-not truncate-lines)
    (should (assq 'list-detail-label face-remapping-alist))))

(ert-deftest openstack-mode-record-rows-are-sections ()
  "A list of records is a section with one section per record."
  (with-temp-buffer
    (openstack-mode)
    (let ((inhibit-read-only t)
          (data (openstack-test--parse
                 (concat "{\"name\": \"vol-1\", \"attachments\": ["
                         "{\"server_id\": \"srv-1\", \"device\": \"/dev/vdb\"},"
                         "{\"server_id\": \"srv-2\", \"device\": \"/dev/vdc\"}]}"))))
      (openstack-test--render-detail "Volume" "vol-1" data '("name")))
    (let ((group (openstack-test--section '("attachments"))))
      (should group)
      (should (equal (mapcar (lambda (section)
                               (car (last (oref section value))))
                             (oref group children))
                     '("1" "2")))
      (let ((record (openstack-test--section '("attachments" "1")))
            (device (openstack-test--section
                     '("attachments" "1" "device"))))
        (should record)
        (should device)
        (goto-char (oref device start))
        (should (string-match-p "device +/dev/vdb" (openstack-test--line)))
        ;; The record covers its whole block of keys.
        (should (magit-section-at (oref record start)))))))

(ert-deftest openstack-mode-section-toggle ()
  "TAB folds the section at point and TAB folds it open again."
  (with-temp-buffer
    (openstack-mode)
    (openstack-test--render-properties)
    (let ((properties (openstack-test--section '("properties"))))
      (should properties)
      (goto-char (oref properties start))
      (call-interactively #'magit-section-toggle)
      (should (oref properties hidden))
      (should (invisible-p (1+ (oref properties content))))
      (call-interactively #'magit-section-toggle)
      (should-not (oref properties hidden))
      (should-not (invisible-p (1+ (oref properties content)))))))

(ert-deftest openstack-mode-empty-blocks-stay-sections ()
  "Empty properties and addresses blocks stay foldable sections."
  (with-temp-buffer
    (openstack-mode)
    (let ((inhibit-read-only t)
          (data (openstack-test--parse
                 "{\"name\": \"web-1\", \"addresses\": {}, \"properties\": {}}")))
      (openstack-test--render-detail "Server" "srv-1" data '("name")))
    (should (openstack-test--section '("addresses")))
    (should (openstack-test--section '("properties")))
    (should (string-match-p "^addresses$" (buffer-string)))
    (should (string-match-p "^properties$" (buffer-string)))))

(ert-deftest openstack-mode-section-without-block ()
  "The root section cannot fold, so TAB on plain text signals.
A buffer whose renderer writes no section keeps the root alone."
  (with-temp-buffer
    (openstack-mode)
    (let ((inhibit-read-only t))
      (insert "plain text\n"))
    (goto-char (point-min))
    (should-error (call-interactively #'magit-section-toggle)
                  :type 'user-error)))

(ert-deftest openstack-mode-section-key ()
  "TAB folds a section in a show buffer and stays a table key in a list."
  (with-temp-buffer
    (openstack-server-mode)
    (should (eq (key-binding (kbd "TAB")) #'magit-section-toggle))
    ;; The section keys come from the parent map.
    (should (eq (key-binding (kbd "n")) #'magit-section-forward))
    (should (eq (key-binding (kbd "^")) #'magit-section-up)))
  (with-temp-buffer
    (openstack-list-mode)
    (should-not (eq (key-binding (kbd "TAB")) #'magit-section-toggle))))

(ert-deftest openstack-mode-refresh-keeps-a-fold ()
  "A refresh keeps a folded section closed.
The fold lives in the visibility cache under the ident of the
section, so a new tree of the same data starts in the same state."
  (openstack-test--with-resource-buffer
    (let ((success-fn nil)
          (old nil))
      (setq-local openstack-fetch-function
                  (lambda (_id success _error)
                    (setq success-fn success)))
      (setq-local openstack-render-function
                  (lambda (id data)
                    (openstack-test--render-detail "Image" id data '("name"))))
      (openstack--refresh)
      (funcall success-fn (openstack-test--properties-data))
      (setq old (openstack-test--section '("properties")))
      (goto-char (oref old start))
      (call-interactively #'magit-section-toggle)
      (should (oref old hidden))
      (openstack--refresh)
      (funcall success-fn
               (openstack-test--parse
                (concat "{\"name\": \"ubuntu\", "
                        "\"status\": \"active\", "
                        "\"properties\": {\"os_hash_algo\": \"sha512\"}}")))
      (let ((new (openstack-test--section '("properties"))))
        (should-not (eq old new))
        (should (oref new hidden))))))

(ert-deftest openstack-mode-refresh-drops-point-with-a-dropped-section ()
  "A section that the new render dropped moves point to the start.
A marker fallback could land outside the new text, so the record
gives up instead."
  (openstack-test--with-resource-buffer
    (openstack-test--with-manual-fetch
        (lambda (id data)
          (openstack-test--render-detail "Image" id data '("name")))
      (openstack--refresh)
      (funcall success-fn (openstack-test--properties-data))
      (goto-char (oref (openstack-test--section '("properties"))
                       start))
      (openstack--refresh)
      (funcall success-fn
               (openstack-test--parse "{\"name\": \"ubuntu\"}"))
      (should (= (point) (point-min))))))

;;; Status faces, changes and notifications

(defun openstack-test--parse (json)
  "Parse the JSON string into the shapes the CLI layer returns."
  (with-temp-buffer
    (insert json)
    (goto-char (point-min))
    (json-parse-buffer :object-type 'hash-table
                       :array-type 'list
                       :null-object nil
                       :false-object nil)))

(defun openstack-test--face-at (text)
  "Return the face property of the first occurrence of TEXT."
  (goto-char (point-min))
  (search-forward text)
  (get-text-property (match-beginning 0) 'face))

(ert-deftest openstack-status-face-map ()
  "Status values map to faces, other fields keep none."
  (should (eq (openstack--status-face "status" "ACTIVE")
              'openstack-status-ok))
  ;; Show output and list output spell the state differently.
  (should (eq (openstack--status-face "Status" "active")
              'openstack-status-ok))
  (should (eq (openstack--status-face "status" "ERROR")
              'openstack-status-error))
  (should (eq (openstack--status-face "status" "BUILD")
              'openstack-status-pending))
  ;; The three status fields of the default map take a face.
  (should (eq (openstack--status-face "host_status" "UP")
              'openstack-status-ok))
  (should (eq (openstack--status-face "health_status" "unhealthy")
              'openstack-status-error))
  (should (eq (openstack--status-face "vm_state" "paused")
              'openstack-status-off))
  (should (eq (openstack--status-face "status" "attaching")
              'openstack-status-pending))
  (should (null (openstack--status-face "name" "ACTIVE")))
  (should (null (openstack--status-face "status" "made-up"))))

(ert-deftest openstack-status-faces-are-faces ()
  "Every face of `openstack-status-faces' exists."
  (dolist (entry openstack-status-faces)
    (should (facep (cdr entry)))))

(ert-deftest openstack-render-fields-date-face ()
  "A date field renders with `openstack-date'."
  (let ((data (openstack-test--parse
               "{\"id\": \"srv-1\", \"created_at\": \"2026-01-01T10:00:00Z\", \
\"name\": \"web-1\"}"))
        (inhibit-read-only t))
    (with-temp-buffer
      (openstack-test--render-detail "Server" "srv-1" data
                                     '("name" "created_at"))
      (should (eq (openstack-test--face-at "2026-01-01T10:00:00Z")
                  'openstack-date))
      (should (null (openstack-test--face-at "web-1"))))))

(ert-deftest openstack-render-fields-date-face-in-list ()
  "A date column of a collection takes `openstack-date'."
  (let ((rows (openstack-test--parse
               "[{\"ID\": \"srv-1\", \"Name\": \"web-1\", \
\"Updated At\": \"2026-01-01T10:00:00Z\"}]")))
    (with-temp-buffer
      (openstack-list-render "(no servers)" rows
                             '("ID" "Name" "Updated At"))
      (goto-char (point-min))
      (search-forward "2026-01-01T10:00:00Z")
      (should (eq (get-text-property (match-beginning 0) 'face)
                  'openstack-date)))))

(ert-deftest openstack-date-face-combines-with-change-face ()
  "A changed date takes both the change face and the date face."
  (let* ((old (openstack-test--parse
               "{\"id\": \"srv-1\", \"updated_at\": \"2026-01-01\"}"))
         (new (openstack-test--parse
               "{\"id\": \"srv-1\", \"updated_at\": \"2026-01-02\"}"))
         (inhibit-read-only t))
    (with-temp-buffer
      (let ((openstack--previous-data old))
        (openstack-test--render-detail "Server" "srv-1" new '("updated_at")))
      (should (equal (openstack-test--face-at "2026-01-02")
                     '(openstack-field-changed openstack-date))))))

(ert-deftest openstack-date-fields-can-be-disabled ()
  "A nil `openstack-date-fields' leaves dates without a face."
  (let ((data (openstack-test--parse
               "{\"id\": \"srv-1\", \"created_at\": \"2026-01-01\"}"))
        (openstack-date-fields nil)
        (inhibit-read-only t))
    (with-temp-buffer
      (openstack-test--render-detail "Server" "srv-1" data '("created_at"))
      (should (null (openstack-test--face-at "2026-01-01"))))))

(ert-deftest openstack-render-fields-id-face ()
  "The ID field takes `openstack-id' and other fields do not."
  (let ((data (openstack-test--parse
               "{\"id\": \"srv-1\", \"name\": \"web-1\",
\"image_id\": \"img-9\"}"))
        (inhibit-read-only t))
    (with-temp-buffer
      (openstack-test--render-detail "Server" "srv-1" data '("name"))
      (should (eq (openstack-test--face-at "srv-1") 'openstack-id))
      (goto-char (point-min))
      (search-forward "srv-1")
      (should (equal (get-text-property (match-beginning 0) 'openstack-id)
                     "srv-1"))
      ;; A reference to another resource keeps the default face.
      (should (null (openstack-test--face-at "img-9"))))))

(ert-deftest openstack-id-face-combines-with-change-face ()
  "A changed ID takes both the change face and the ID face."
  (let* ((old (openstack-test--parse
               "{\"id\": \"srv-1\", \"name\": \"web-1\"}"))
         (new (openstack-test--parse
               "{\"id\": \"srv-2\", \"name\": \"web-1\"}"))
         (inhibit-read-only t))
    (with-temp-buffer
      (let ((openstack--previous-data old))
        (openstack-test--render-detail "Server" "srv-2" new '("name")))
      ;; The ID field differs from the previous refresh.
      (should (equal (openstack-test--face-at "srv-2")
                     '(openstack-field-changed openstack-id))))))

(ert-deftest openstack-render-nested-values-mark-changes ()
  "Nested property and record values mark only real changes."
  (let* ((old (openstack-test--parse
               (concat "{\"id\": \"srv-1\", "
                       "\"properties\": {\"arch\": \"x86_64\", "
                       "\"same\": \"one\"}, "
                       "\"attachments\": [{\"device\": \"/dev/vdb\", "
                       "\"server_id\": \"srv-2\"}]}")))
         (new (openstack-test--parse
               (concat "{\"id\": \"srv-1\", "
                       "\"properties\": {\"arch\": \"arm64\", "
                       "\"same\": \"one\"}, "
                       "\"attachments\": [{\"device\": \"/dev/vdc\", "
                       "\"server_id\": \"srv-2\"}]}")))
         (inhibit-read-only t))
    (with-temp-buffer
      (let ((openstack--previous-data old))
        (openstack-test--render-detail "Server" "srv-1" new nil))
      (should (equal (openstack-test--face-at "arm64")
                     'openstack-field-changed))
      (should (null (openstack-test--face-at "one")))
      (should (equal (openstack-test--face-at "/dev/vdc")
                     'openstack-field-changed))
      (should (null (openstack-test--face-at "srv-2"))))))

(ert-deftest openstack-mouse-visit-keeps-point-on-plain-field ()
  "A left click on a plain field moves point without signaling."
  (with-temp-buffer
    (openstack-mode)
    (let ((inhibit-read-only t)
          (data (openstack-test--parse
                 "{\"id\": \"srv-1\", \"name\": \"web-1\"}")))
      (openstack-test--render-detail "Server" "srv-1" data '("name")))
    (goto-char (point-min))
    (cl-letf (((symbol-function 'mouse-set-point)
               (lambda (_event) (goto-char (point-min)))))
      (should-not (openstack--mouse-visit nil)))))

(ert-deftest openstack-container-id-is-not-marked-changed ()
  "An ID without a data ID field is not changed on every refresh."
  (let* ((old (openstack-test--parse
               "{\"container\": \"logs\", \"object_count\": 1}"))
         (new (openstack-test--parse
               "{\"container\": \"logs\", \"object_count\": 2}"))
         (inhibit-read-only t))
    (with-temp-buffer
      (let ((openstack--previous-data old))
        (openstack-test--render-detail "Container" "logs" new nil))
      (should (eq (openstack-test--face-at "logs") 'openstack-id)))))

(ert-deftest openstack-reference-link-keeps-the-current-parent ()
  "A reference to a child resource carries the current parent."
  (let ((data (openstack-test--parse
               (concat "{\"id\": \"pool-1\", \"name\": \"web-pool\", "
                       "\"members\": [\"member-1\"]}")))
        (opened nil)
        (inhibit-read-only t))
    (with-temp-buffer
      (openstack-test--render-detail "Pool" "pool-1" data nil)
      (goto-char (point-min))
      (search-forward "member-1")
      (let ((start (match-beginning 0)))
        (should (equal (get-text-property start 'openstack-ref-parent)
                       "pool-1"))
        (cl-letf (((symbol-function 'openstack-member-display)
                   (lambda (id)
                     (setq opened (list id openstack--display-parent)))))
          (push-button start)))
      (should (equal opened '("member-1" "pool-1"))))))

(ert-deftest openstack-list-id-face ()
  "The `ID' column takes `openstack-id', other columns do not."
  (let ((rows (openstack-test--parse
               "[{\"ID\": \"srv-1\", \"Name\": \"web-1\"}]")))
    (with-temp-buffer
      (openstack-list-render "(no servers)" rows '("ID" "Name"))
      (should (eq (openstack-test--face-at "srv-1") 'openstack-id))
      (should (null (openstack-test--face-at "web-1"))))))

(ert-deftest openstack-render-fields-status-face ()
  "A status value renders with its status face."
  (let ((data (openstack-test--parse
               "{\"id\": \"srv-1\", \"name\": \"web-1\", \"status\": \"ACTIVE\"}"))
        (inhibit-read-only t))
    (with-temp-buffer
      (openstack-test--render-detail "Server" "srv-1" data
                                     '("name" "status"))
      (should (eq (openstack-test--face-at "ACTIVE")
                  'openstack-status-ok))
      (should (null (openstack-test--face-at "web-1"))))))

(ert-deftest openstack-render-fields-field-name-face ()
  "Field labels use `list-detail-label' remapped to `openstack-field-name'."
  (let ((data (openstack-test--parse
               "{\"id\": \"srv-1\", \"status\": \"ACTIVE\"}"))
        (inhibit-read-only t))
    (with-temp-buffer
      (openstack-mode)
      (openstack-test--render-detail "Server" "srv-1" data nil)
      (should (eq (openstack-test--face-at "ID") 'list-detail-label))
      (should (eq (openstack-test--face-at "status")
                  'list-detail-label))
      (should (eq (cdr (assq 'list-detail-label face-remapping-alist))
                  'openstack-field-name)))))

(ert-deftest openstack-display-error-in-header-uses-error-face ()
  "The header line shows a fetch error in `openstack-error'."
  (let ((err '(openstack-cli-error "Failed" :stderr "Auth failed")))
    (let ((header-line-format nil))
      (openstack--display-error-in-header err)
      (should (eq (get-text-property 0 'face header-line-format)
                  'openstack-error))
      (openstack--display-error-in-header nil)
      (should-not header-line-format))))

(ert-deftest openstack-render-fields-marks-changed ()
  "A value that differs from the previous render takes the change face."
  (let* ((old (openstack-test--parse
               "{\"id\": \"srv-1\", \"name\": \"web-1\", \"status\": \"BUILD\"}"))
         (new (openstack-test--parse
               "{\"id\": \"srv-1\", \"name\": \"web-1\", \"status\": \"ACTIVE\"}"))
         (inhibit-read-only t))
    (with-temp-buffer
      (let ((openstack--previous-data old))
        (openstack-test--render-detail "Server" "srv-1" new
                                       '("name" "status")))
      (should (equal (openstack-test--face-at "ACTIVE")
                     '(openstack-field-changed openstack-status-ok)))
      ;; The unchanged name keeps no face.
      (should (null (openstack-test--face-at "web-1"))))))

(ert-deftest openstack-list-render-status-and-changes ()
  "List cells take the status face and the change face."
  (let* ((old (openstack-test--parse
               "[{\"ID\": \"srv-1\", \"Name\": \"web-1\", \"Status\": \"BUILD\"}, \
{\"ID\": \"srv-2\", \"Name\": \"web-2\", \"Status\": \"ACTIVE\"}]"))
         (new (openstack-test--parse
               "[{\"ID\": \"srv-1\", \"Name\": \"web-1\", \"Status\": \"ACTIVE\"}, \
{\"ID\": \"srv-2\", \"Name\": \"web-2\", \"Status\": \"ACTIVE\"}]")))
    (with-temp-buffer
      (let ((openstack--previous-data old))
        (openstack-list-render "(no servers)" new '("ID" "Name" "Status")))
      (goto-char (point-min))
      (let ((faces (text-properties-at (point))))
        (should (plist-get faces 'openstack-id)))
      ;; The changed row shows both faces, the unchanged row only the status.
      (goto-char (point-min))
      (search-forward "ACTIVE")
      (should (equal (get-text-property (match-beginning 0) 'face)
                     '(openstack-field-changed openstack-status-ok)))
      (search-forward "ACTIVE")
      (should (eq (get-text-property (match-beginning 0) 'face)
                  'openstack-status-ok)))))

(ert-deftest openstack-status-changes-resource ()
  "A resource buffer reports the status fields that changed."
  (let ((old (openstack-test--parse
              "{\"id\": \"srv-1\", \"status\": \"BUILD\"}"))
        (new (openstack-test--parse
              "{\"id\": \"srv-1\", \"status\": \"ACTIVE\"}")))
    (should (equal (openstack--status-changes old new)
                   '(("srv-1" "status" "BUILD" "ACTIVE"))))
    ;; The same status twice changes nothing.
    (should (null (openstack--status-changes new new)))))

(ert-deftest openstack-status-changes-collection ()
  "A collection buffer reports changes per row, keyed by row ID."
  (let ((old (openstack-test--parse
              "[{\"ID\": \"srv-1\", \"Status\": \"BUILD\"}, \
{\"ID\": \"srv-2\", \"Status\": \"ACTIVE\"}]"))
        (new (openstack-test--parse
              "[{\"ID\": \"srv-1\", \"Status\": \"ACTIVE\"}, \
{\"ID\": \"srv-2\", \"Status\": \"ACTIVE\"}, \
{\"ID\": \"srv-3\", \"Status\": \"ACTIVE\"}]")))
    (should (equal (openstack--status-changes old new)
                   '(("srv-1" "status" "BUILD" "ACTIVE"))))))

(ert-deftest openstack-state-change-hook ()
  "A state change calls the hook once with buffer, ID and values."
  (let ((old (openstack-test--parse
              "{\"id\": \"srv-1\", \"status\": \"BUILD\"}"))
        (new (openstack-test--parse
              "{\"id\": \"srv-1\", \"status\": \"ERROR\"}"))
        (calls nil))
    (with-temp-buffer
      (let ((openstack-state-change-functions
             (list (lambda (&rest plist) (push plist calls)))))
        (openstack--notify-state-changes new old))
      (should (equal (length calls) 1))
      (should (equal (plist-get (car calls) :id) "srv-1"))
      (should (equal (plist-get (car calls) :field) "status"))
      (should (equal (plist-get (car calls) :old) "BUILD"))
      (should (equal (plist-get (car calls) :new) "ERROR"))
      (should (eq (plist-get (car calls) :buffer) (current-buffer))))
    ;; No change, no call.
    (let (quiet)
      (let ((openstack-state-change-functions
             (list (lambda (&rest _plist) (setq quiet t)))))
        (with-temp-buffer
          (openstack--notify-state-changes new new)))
      (should-not quiet))))

(ert-deftest openstack-refresh-done-runs-hook ()
  "A refresh that changes the status calls the state hook.
The renderer sees the previous data and draws the change face."
  (let ((buf (generate-new-buffer " *openstack-test*"))
        (old (openstack-test--parse
              "{\"id\": \"srv-1\", \"status\": \"BUILD\"}"))
        (new (openstack-test--parse
              "{\"id\": \"srv-1\", \"status\": \"ACTIVE\"}"))
        (calls nil))
    (unwind-protect
        (with-current-buffer buf
          (openstack-mode)
          (setq-local openstack--id "srv-1")
          (setq-local openstack--rendered t)
          (setq-local openstack--last-data old)
          (setq-local openstack--fetch-marker (list nil))
          (setq-local openstack-render-function
                      (lambda (id data)
                        (openstack-test--render-detail "Server" id data
                                                       '("status"))))
          (let ((openstack-state-change-functions
                 (list (lambda (&rest plist) (push plist calls))))
                (inhibit-read-only t))
            (openstack--refresh-done buf openstack--fetch-marker
                                     "srv-1" new nil))
          (should (equal (plist-get (car calls) :old) "BUILD"))
          (should (equal (plist-get (car calls) :new) "ACTIVE"))
          (should (string-match-p "^status: ACTIVE$" (buffer-string)))
          (should (equal (openstack-test--face-at "ACTIVE")
                         '(openstack-field-changed openstack-status-ok)))
          ;; The same data again is not re-rendered nor re-reported.
          (setq openstack--fetch-marker (list nil))
          (let ((inhibit-read-only t))
            (openstack--refresh-done buf openstack--fetch-marker
                                     "srv-1" new nil))
          (should (equal (length calls) 1)))
      (kill-buffer buf))))

(ert-deftest openstack-notify-state-change-messages ()
  "The default listener reports the transition in the echo area."
  (let ((seen nil))
    (cl-letf (((symbol-function 'message)
               (lambda (format-string &rest args)
                 (setq seen (apply #'format format-string args)))))
      (openstack-notify-state-change
       :buffer (current-buffer) :id "srv-1" :field "status"
       :old "BUILD" :new "ACTIVE"))
    (should (equal seen "OpenStack srv-1: status BUILD to ACTIVE"))))

(ert-deftest openstack-refresh-delay-adaptive ()
  "A transitional status polls faster, up to the normal interval."
  (let ((openstack-refresh-interval 30)
        (openstack-refresh-fast-interval 5))
    (with-temp-buffer
      (setq-local openstack--last-data
                  (openstack-test--parse "{\"status\": \"ACTIVE\"}"))
      (should (equal (openstack--refresh-delay) 30))
      (setq-local openstack--last-data
                  (openstack-test--parse "{\"status\": \"BUILD\"}"))
      (should (equal (openstack--refresh-delay) 5))
      ;; A collection polls fast while one row still changes.
      (setq-local openstack--last-data
                  (openstack-test--parse
                   "[{\"Status\": \"ACTIVE\"}, {\"Status\": \"BUILD\"}]"))
      (should (equal (openstack--refresh-delay) 5))
      (setq-local openstack--last-data
                  (openstack-test--parse "[{\"Status\": \"ACTIVE\"}]"))
      (should (equal (openstack--refresh-delay) 30))
      ;; The normal interval stays the upper bound.
      (let ((openstack-refresh-fast-interval 60))
        (setq-local openstack--last-data
                    (openstack-test--parse "{\"status\": \"BUILD\"}"))
        (should (equal (openstack--refresh-delay) 30))))))

(ert-deftest openstack-buffer-stale-p-uses-fast-interval ()
  "The stale check of `auto-revert-mode' honors the transitional delay."
  (let ((buf (generate-new-buffer " *openstack-test*"))
        (openstack-refresh-interval 30)
        (openstack-refresh-fast-interval 5)
        (openstack-refresh-visible-only nil))
    (unwind-protect
        (with-current-buffer buf
          (openstack-mode)
          (setq-local openstack--id "srv-1")
          (setq-local openstack--last-fetch-time (- (float-time) 10))
          (setq-local openstack--last-data
                      (openstack-test--parse "{\"status\": \"BUILD\"}"))
          (should (openstack--buffer-stale-p))
          (setq-local openstack--last-data
                      (openstack-test--parse "{\"status\": \"ACTIVE\"}"))
          (should-not (openstack--buffer-stale-p)))
      (kill-buffer buf))))

;;; Tests

(ert-deftest openstack-resource-definitions-registered ()
  "Every definition matches the symbols and the table entry it names.
This test guards the refactor: a mode file states its resource name
once, so a definition and its generated commands cannot drift."
  (should openstack-resource-definitions)
  (dolist (entry openstack-resource-definitions)
    (let* ((type (car entry))
           (definition (cdr entry))
           (mode (intern (format "openstack-%s-mode" type)))
           (display (intern (format "openstack-%s-display" type)))
           (list-mode (intern (format "openstack-%s-list-mode" type)))
           (list-display (intern (format "openstack-%s-list-display" type))))
      (should (equal (plist-get definition :type) type))
      ;; The type string serves as the client command name, unless the
      ;; definition names a command of its own.
      (should (equal (openstack-resource-cli-name type)
                     (or (plist-get definition :cli) type)))
      (should (eq (plist-get definition :mode) mode))
      (should (eq (plist-get definition :display) display))
      (should (eq (plist-get definition :list-mode) list-mode))
      (should (eq (plist-get definition :list-display) list-display))
      (let ((stable (plist-get definition :stable-fields)))
        (should (and stable (cl-every #'stringp stable))))
      (dolist (function (list mode display list-mode list-display))
        (should (fboundp function)))
      (should (equal (openstack-resource-type-for-mode mode) type))
      (should (equal (openstack-resource-type-for-mode list-mode) type))
      (should (equal (nth 1 (openstack-resource-type type)) mode))
      (should (eq (nth 2 (openstack-resource-type type)) display)))))

(ert-deftest openstack-resource-types-match-definitions ()
  "The table and the registry hold the same types in the same order.
The ID prompts, the Org links and the xref backend read the table,
so a definition missing there stays invisible to them."
  (should (equal (mapcar #'car openstack-resource-types)
                 (mapcar #'car openstack-resource-definitions))))

(ert-deftest openstack-resource-mode-settings-come-from-definition ()
  "The generated modes carry the settings of their definition."
  (dolist (entry openstack-resource-definitions)
    (let ((definition (cdr entry))
          (buf (generate-new-buffer " *openstack-resource-test*")))
      (unwind-protect
          (with-current-buffer buf
            (funcall (plist-get definition :list-mode))
            (should (equal openstack-id-prefix
                           (plist-get definition :id-prefix)))
            (should (equal openstack-url-suffix
                           (plist-get definition :url-suffix)))
            (should (equal openstack-list--noun
                           (plist-get definition :noun)))
            (should (eq openstack-show-command
                        (plist-get definition :display)))
            ;; The table answers with its type too, so a collection
            ;; bookmark knows what it lists.
            (should (equal (openstack-resource-type-for-mode
                            (plist-get definition :list-mode))
                           (plist-get definition :type))))
        (kill-buffer buf)))))

(ert-deftest openstack-resource-render-starts-with-name-and-id ()
  "The pure renderer prints Name and ID instead of a title line."
  (let ((openstack-resource-definitions
         (cons '("fake" :type "fake" :noun "fakes" :title "Fake Group"
                       :fields nil :fields-variable nil)
               openstack-resource-definitions)))
    (let ((text (openstack-resource-render
                 "fake" (openstack-test--parse "{\"name\": \"x\"}"))))
      (should (string-prefix-p "Name: x\n" text))
      (should-not (string-match-p "^Fake Group:" text)))))

(ert-deftest openstack-resource-cli-name-override ()
  "A definition may name a different client command."
  (let ((openstack-resource-definitions
         (cons '("custom" :type "custom" :cli "custom-cli")
               openstack-resource-definitions)))
    (should (equal (openstack-resource-cli-name "custom") "custom-cli"))
    (should (equal (openstack-resource-cli-name "server") "server"))
    (should (equal (openstack-resource-cli-name "unknown") "unknown"))))

(ert-deftest openstack-resource-definition-values ()
  "The registry keeps the properties of the macro call."
  (let ((definition (openstack-resource-definition "container")))
    (should (equal (plist-get definition :noun) "containers"))
    (should (equal (plist-get definition :id-prefix)
                   "project/containers"))
    (should (equal (plist-get definition :url-suffix) ""))
    (should (equal (plist-get definition :list-arguments) '("--long")))
    (should (equal (plist-get definition :list-fields)
                   '("Name" "Bytes" "Count"))))
  (should (equal (plist-get (openstack-resource-definition "image")
                            :list-prefix-arguments)
                 '("--all")))
  (should (eq (plist-get (openstack-resource-definition "project")
                         :reference-resolver)
              'openstack--project-parent-reference-type))
  (should (null (openstack-resource-definition "unknown"))))

;;; Parent relations

(defmacro openstack-test--with-parent-stub (variables &rest body)
  "Bind VARIABLES around a stubbed list fetcher, then run BODY.
VARIABLES is a list of let bindings; the stub records the extra
client arguments in `openstack-test--parent-arguments'."
  (declare (indent 1) (debug (sexp body)))
  `(let ((openstack-test--parent-arguments nil)
         ,@variables)
     (cl-letf (((symbol-function 'openstack-resource-list-async)
                (lambda (_type _success _error &optional extra)
                  (setq openstack-test--parent-arguments extra)
                  nil)))
       ,@body)))

(ert-deftest openstack-go-to-parent-opens-scoped-list ()
  "A server buffer climbs to the server list of its own project."
  (let ((buffer (generate-new-buffer " *openstack-parent*"))
        (list-buffer nil)
        (base openstack-server-list-buffer-name))
    (unwind-protect
        (openstack-test--with-parent-stub ()
          (save-window-excursion
            (with-current-buffer buffer
              (openstack-server-mode)
              (setq-local openstack--id "srv-1")
              (setq-local openstack--last-data
                          (openstack-test--parse
                           "{\"id\": \"srv-1\", \"project_id\": \"proj-1\"}"))
              (openstack-go-to-parent)))
          (setq list-buffer (get-buffer (format "%s <%s>" base "proj-1")))
          (should list-buffer)
          (with-current-buffer list-buffer
            (should (derived-mode-p 'openstack-server-list-mode))
            (should (equal (plist-get openstack-list--scope :type) "project"))
            (should (equal (plist-get openstack-list--scope :id) "proj-1"))
            ;; The scope filters the fetch, so `gr' keeps it.
            (should (equal openstack-test--parent-arguments
                           '("--project" "proj-1")))
            (should (equal openstack--origin-buffer buffer))))
      (when (buffer-live-p list-buffer) (kill-buffer list-buffer))
      (kill-buffer buffer))))

(ert-deftest openstack-go-to-parent-opens-the-parent ()
  "A scoped list climbs to the parent resource."
  (let ((buffer (generate-new-buffer " *openstack-parent*"))
        (shown nil))
    (unwind-protect
        (with-current-buffer buffer
          (openstack-server-list-mode)
          (setq-local openstack-list--scope '(:type "project" :id "proj-1"))
          (cl-letf (((symbol-function 'openstack-project-display)
                     (lambda (id) (setq shown id))))
            (openstack-go-to-parent))
          (should (equal shown "proj-1")))
      (kill-buffer buffer))))

(ert-deftest openstack-go-to-parent-without-parent ()
  "A resource without a parent climbs to its own unfiltered list."
  (let ((buffer (generate-new-buffer " *openstack-parent*"))
        (list-buffer nil)
        (base openstack-container-list-buffer-name))
    (unwind-protect
        (openstack-test--with-parent-stub ()
          (save-window-excursion
            (with-current-buffer buffer
              (openstack-container-mode)
              (setq-local openstack--id "logs")
              (openstack-go-to-parent)))
          (setq list-buffer (get-buffer base))
          (should list-buffer)
          (with-current-buffer list-buffer
            (should (derived-mode-p 'openstack-container-list-mode))
            (should (null openstack-list--scope))
            (should (null openstack-test--parent-arguments))
            ;; The top level is the end of the ladder.
            (should-error (openstack-go-to-parent) :type 'user-error)))
      (when (buffer-live-p list-buffer) (kill-buffer list-buffer))
      (kill-buffer buffer))))

(ert-deftest openstack-go-to-parent-needs-the-parent-id ()
  "A resource with a parent climbs only once the data holds its ID."
  (with-temp-buffer
    (openstack-server-mode)
    (setq-local openstack--id "srv-1")
    (should-error (openstack-go-to-parent) :type 'user-error)))

;;; Siblings

(defun openstack-test--rows (&rest ids)
  "Return list rows that hold IDS in their ID field."
  (mapcar (lambda (id)
            (let ((row (make-hash-table :test #'equal)))
              (puthash "ID" id row)
              row))
          ids))

(defun openstack-test--sibling-table (mode ids scope)
  "Return a new table buffer of MODE holding IDS with SCOPE."
  (let ((buffer (generate-new-buffer " *openstack-sibling-table*")))
    (with-current-buffer buffer
      (funcall mode)
      (setq-local openstack-list--scope scope)
      (openstack-list-render "(no rows)"
                             (apply #'openstack-test--rows ids) '("ID")))
    buffer))

(defun openstack-test--sibling-resource (mode id data origin)
  "Return a resource buffer of MODE with ID, show DATA and ORIGIN."
  (let ((buffer (generate-new-buffer " *openstack-sibling-resource*")))
    (with-current-buffer buffer
      (funcall mode)
      (setq-local openstack--id id)
      (setq-local openstack--origin-buffer origin)
      (setq-local openstack--last-data data))
    buffer))

(defun openstack-test--server-data (id project)
  "Return server show data for ID with parent PROJECT."
  (openstack-test--parse
   (format "{\"id\": %S, \"project_id\": %S}" id project)))

(defun openstack-test--sibling-display (id)
  "Display server ID the way `openstack-server-display' does.
The fetch stays stubbed out, so the suite calls no client.  Return
the display buffer."
  (let ((openstack-buffer-name openstack-server-buffer-name))
    (pop-to-buffer (openstack-buffer id #'openstack-server-mode))))

(defvar openstack-test--shown nil
  "ID that the stubbed display command of the sibling tests opened.")

(defvar openstack-test--shown-buffer nil
  "Buffer that the stubbed display command of the sibling tests opened.")

(defmacro openstack-test--with-sibling-stub (&rest body)
  "Run BODY with the server display command and the show fetch stubbed.
The stubs record the opened ID in `openstack-test--shown' and the
opened buffer in `openstack-test--shown-buffer'."
  (declare (indent 0) (debug (body)))
  `(progn
     (setq openstack-test--shown nil
           openstack-test--shown-buffer nil)
     (cl-letf (((symbol-function 'openstack-resource-show-cached)
                (lambda (&rest _) nil))
               ((symbol-function 'openstack-resource-show-async)
                (lambda (&rest _) nil))
               ((symbol-function 'openstack-server-display)
                (lambda (id)
                  (setq openstack-test--shown id
                        openstack-test--shown-buffer
                        (openstack-test--sibling-display id)))))
       ,@body)))

(defmacro openstack-test--with-sibling-buffers (bindings &rest body)
  "Bind BINDINGS, run BODY, then kill the buffers that BODY made."
  (declare (indent 1) (debug (sexp body)))
  `(let* (,@bindings)
     (unwind-protect
         (progn ,@body)
       (dolist (buffer (list openstack-test--shown-buffer
                             ,@(mapcar #'car bindings)))
         (when (buffer-live-p buffer) (kill-buffer buffer))))))

(ert-deftest openstack-next-sibling-opens-the-next-row ()
  "A server buffer walks to the next row of its project table."
  (openstack-test--with-sibling-buffers
      ((table (openstack-test--sibling-table
               #'openstack-server-list-mode '("srv-1" "srv-2" "srv-3")
               '(:type "project" :id "proj-1")))
       (buffer (openstack-test--sibling-resource
                #'openstack-server-mode "srv-1"
                (openstack-test--server-data "srv-1" "proj-1") table)))
    (openstack-test--with-sibling-stub
      (with-current-buffer buffer
        (openstack-next-sibling)))
    (should (equal openstack-test--shown "srv-2"))
    ;; The walk keeps the origin of the buffer it started from, so `p'
    ;; returns to the table instead of the previous sibling.
    (with-current-buffer openstack-test--shown-buffer
      (should (equal openstack--id "srv-2"))
      (should (eq openstack--origin-buffer table)))))

(ert-deftest openstack-previous-sibling-walks-back-with-a-count ()
  "A numeric argument walks several rows in one step."
  (openstack-test--with-sibling-buffers
      ((table (openstack-test--sibling-table
               #'openstack-server-list-mode '("srv-1" "srv-2" "srv-3")
               '(:type "project" :id "proj-1")))
       (buffer (openstack-test--sibling-resource
                #'openstack-server-mode "srv-3"
                (openstack-test--server-data "srv-3" "proj-1") table)))
    (openstack-test--with-sibling-stub
      (with-current-buffer buffer
        (openstack-previous-sibling 2)))
    (should (equal openstack-test--shown "srv-1"))))

(ert-deftest openstack-sibling-commands-stop-at-the-edges ()
  "Nothing wraps around at the first or the last row."
  (openstack-test--with-sibling-buffers
      ((table (openstack-test--sibling-table
               #'openstack-server-list-mode '("srv-1" "srv-2")
               '(:type "project" :id "proj-1")))
       (first (openstack-test--sibling-resource
               #'openstack-server-mode "srv-1"
               (openstack-test--server-data "srv-1" "proj-1") table))
       (last (openstack-test--sibling-resource
              #'openstack-server-mode "srv-2"
              (openstack-test--server-data "srv-2" "proj-1") table)))
    (openstack-test--with-sibling-stub
      (with-current-buffer first
        (should-error (openstack-previous-sibling) :type 'user-error))
      (with-current-buffer last
        (should-error (openstack-next-sibling) :type 'user-error)))))

(ert-deftest openstack-next-sibling-needs-a-view-and-a-parent ()
  "A walk names the missing view, waits for the parent and keeps to the table."
  (openstack-test--with-sibling-buffers
      ((unopened (openstack-test--sibling-resource
                  #'openstack-server-mode "srv-1"
                  (openstack-test--server-data "srv-1" "proj-1") nil))
       (waiting (openstack-test--sibling-resource
                 #'openstack-server-mode "srv-1" nil nil)))
    (openstack-test--with-sibling-stub
      (with-current-buffer unopened
        (let ((error (should-error (openstack-next-sibling)
                                   :type 'user-error)))
          (should (string-match-p
                   "server list of project proj-1"
                   (error-message-string error)))))
      (with-current-buffer waiting
        (should-error (openstack-next-sibling) :type 'user-error))))
  (openstack-test--with-sibling-buffers
      ((table (openstack-test--sibling-table
               #'openstack-server-list-mode '("srv-2" "srv-3")
               '(:type "project" :id "proj-1")))
       (stranger (openstack-test--sibling-resource
                  #'openstack-server-mode "srv-9"
                  (openstack-test--server-data "srv-9" "proj-1") table)))
    (openstack-test--with-sibling-stub
      (with-current-buffer stranger
        (let ((error (should-error (openstack-next-sibling)
                                   :type 'user-error)))
          (should (string-match-p "srv-9 is not in the"
                                  (error-message-string error))))))))

(ert-deftest openstack-next-sibling-reads-the-top-level-table ()
  "A resource without a parent walks the unfiltered table."
  (openstack-test--with-sibling-buffers
      ((table (openstack-test--sibling-table
               #'openstack-container-list-mode '("logs" "backups") nil))
       (buffer (openstack-test--sibling-resource
                #'openstack-container-mode "logs"
                (openstack-test--parse "{\"name\": \"logs\"}") table)))
    (openstack-test--with-sibling-stub
      (with-current-buffer buffer
        (cl-letf (((symbol-function 'openstack-container-display)
                   (lambda (id) (setq openstack-test--shown id))))
          (openstack-next-sibling)))
      (should (equal openstack-test--shown "backups")))))

(ert-deftest openstack-list-children-follow-the-sort-column ()
  "The rows of the table fix the order of the walk."
  (openstack-test--with-sibling-buffers
      ((table (openstack-test--sibling-table
               #'openstack-server-list-mode '("srv-1" "srv-2" "srv-3") nil)))
    (with-current-buffer table
      (should (equal (openstack-list--children) '("srv-1" "srv-2" "srv-3")))
      ;; A descending sort reverses the order.
      (list-mode-set-sort "ID" t)
      (should (equal (openstack-list--children) '("srv-3" "srv-2" "srv-1"))))))

(ert-deftest openstack-next-sibling-without-a-collection ()
  "A table, a plain buffer and a resource without an ID have no siblings."
  (with-temp-buffer
    (openstack-server-list-mode)
    (should-error (openstack-next-sibling) :type 'user-error))
  (with-temp-buffer
    (openstack-mode)
    (should-error (openstack-previous-sibling) :type 'user-error))
  (openstack-test--with-sibling-buffers
      ((table (openstack-test--sibling-table
               #'openstack-container-list-mode '("logs") nil)))
    (with-temp-buffer
      (openstack-container-mode)
      (should-error (openstack-next-sibling) :type 'user-error))))

(ert-deftest openstack-sibling-keys ()
  "Show buffers bind the two walks and the two side buttons."
  (with-temp-buffer
    (openstack-server-mode)
    (should (eq (key-binding (kbd "C-c C-n")) #'openstack-next-sibling))
    (should (eq (key-binding (kbd "C-c C-p")) #'openstack-previous-sibling))
    (should (eq (key-binding [mouse-9]) #'openstack-next-sibling))
    (should (eq (key-binding [mouse-8]) #'openstack-previous-sibling))))

(ert-deftest openstack-go-to-parent-remaps-dired-jump ()
  "Show and list buffers remap the two Dired climb commands."
  (with-temp-buffer
    (openstack-server-mode)
    (dolist (command '(dired-jump dired-up-directory))
      (should (eq (command-remapping command) #'openstack-go-to-parent))))
  (with-temp-buffer
    (openstack-server-list-mode)
    (dolist (command '(dired-jump dired-up-directory))
      (should (eq (command-remapping command) #'openstack-go-to-parent)))))

(ert-deftest openstack-list-mode-line-names-the-scope ()
  "The mode line of a scoped table names the parent."
  (with-temp-buffer
    (openstack-server-list-mode)
    (setq-local openstack-list--count 2)
    (should (equal (openstack-list--mode-line) " [2 servers]"))
    (setq-local openstack-list--scope '(:type "project" :id "proj-1"))
    (should (equal (openstack-list--mode-line)
                   " [2 servers] [project proj-1]"))))

;;; Reading resources

(defun openstack-read-test--row (id name)
  "Return a list row hash table with ID and NAME."
  (let ((row (make-hash-table :test 'equal)))
    (puthash "ID" id row)
    (puthash "Name" name row)
    row))

(defun openstack-read-test--named-row (name)
  "Return a list row hash table with NAME and no ID field."
  (let ((row (make-hash-table :test 'equal)))
    (puthash "Name" name row)
    row))

(defmacro openstack-read-test--with-client (calls &rest body)
  "Record the CLI client calls in CALLS through a stub, then run BODY."
  (declare (indent 1))
  `(let ((,calls nil))
     (cl-letf (((symbol-function 'openstack-cli-request)
                (lambda (args)
                  (push args ,calls)
                  (pcase (car args)
                    ("server"
                     (list (openstack-read-test--row "srv-1" "web-1")
                           (openstack-read-test--row "srv-2" "")))
                    ("volume"
                     (list (openstack-read-test--row "vol-1" "data-1")))
                    ("network"
                     (list (openstack-read-test--row "net-1" "provider")))
                    ("container"
                     (list (openstack-read-test--named-row "logs")
                           (openstack-read-test--named-row "backups")))
                    (_ nil)))))
       ,@body)))

(ert-deftest openstack-read-refresh-drops-and-refills ()
  "A refresh drops the cached rows and asks the client again."
  (let ((openstack-resource--list-cache nil))
    (openstack-read-test--with-client calls
      (openstack-resource-list-cached "server")
      (openstack-read-refresh "server")
      (should (equal calls '(("server" "list") ("server" "list")))))))

(ert-deftest openstack-read-refresh ()
  "A refresh drops the cached entry and fetches it again."
  (let ((openstack-resource--list-cache nil))
    (openstack-read-test--with-client calls
      (openstack-resource-list-cached "server")
      (openstack-resource-list-cached "network")
      (openstack-read-refresh "server")
      (should (equal (car calls) '("server" "list")))
      (should (equal (length calls) 3))
      (openstack-read-refresh)
      (should (equal (length calls)
                     (+ 3 (length openstack-resource-types)))))))

(ert-deftest openstack-read-choices-labels ()
  "Named rows label as \"name (id)\", unnamed rows as the ID.
A name-only row, as a Swift container has, labels without a
duplicate."
  (let ((openstack-resource--list-cache nil))
    (openstack-read-test--with-client calls
      (should (equal (openstack-read-choices "server")
                     '(("web-1 (srv-1)" . "srv-1")
                       ("srv-2" . "srv-2"))))
      (should (equal (openstack-read-choices "container")
                     '(("logs" . "logs") ("backups" . "backups")))))))

(ert-deftest openstack-read-id-completes ()
  "Picking a candidate returns its ID."
  (let ((openstack-resource--list-cache nil))
    (openstack-read-test--with-client calls
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt collection &rest _)
                   (should (functionp collection))
                   (should (equal (funcall collection "web" nil t)
                                  '("web-1 (srv-1)")))
                   "web-1 (srv-1)")))
        (should (equal (openstack-read-id "server") "srv-1"))))))

(ert-deftest openstack-read-id-accepts-raw-id ()
  "A typed UUID wins over the candidate list."
  (let ((openstack-resource--list-cache nil))
    (openstack-read-test--with-client calls
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt _collection &rest _) "srv-9")))
        (should (equal (openstack-read-id "server") "srv-9"))))))

(ert-deftest openstack-read-id-empty-answer-errors ()
  "An empty answer signals a `user-error'."
  (let ((openstack-resource--list-cache nil))
    (openstack-read-test--with-client calls
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt _collection &rest _) "")))
        (should-error (openstack-read-id "server") :type 'user-error)))))

(ert-deftest openstack-read-id-survives-client-failure ()
  "A failing client falls back to a plain prompt."
  (let ((openstack-resource--list-cache nil))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (_args) (error "No cloud")))
              ((symbol-function 'completing-read)
               (lambda (_prompt collection &rest _)
                 (should (functionp collection))
                 (should (null (funcall collection "" nil t)))
                 "srv-1")))
      (should (equal (openstack-read-id "server") "srv-1")))))

(ert-deftest openstack-open-id ()
  "A cached ID opens the display command of its type."
  (let ((openstack-resource--list-cache nil)
        (seen nil))
    (openstack-read-test--with-client calls
      (openstack-resource-list-cached "network")
      (cl-letf (((symbol-function 'openstack-network-display)
                 (lambda (id) (setq seen (cons "network" id)) :buffer)))
        (should (eq (openstack-open-id "net-1") :buffer))
        (should (equal seen '("network" . "net-1")))))))

(ert-deftest openstack-open-id-unknown-type ()
  "A type that no definition names signals a `user-error'."
  (let ((openstack-resource--list-cache nil))
    (should-error (openstack-open-id "abc" "nope") :type 'user-error)))

(ert-deftest openstack-open-id-with-type ()
  "An explicit type skips the lookup."
  (let ((openstack-resource--list-cache nil)
        (seen nil))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (_args) (error "The client must not run")))
              ((symbol-function 'openstack-volume-display)
               (lambda (id) (setq seen id) :buffer)))
      (should (eq (openstack-open-id "vol-1" "volume") :buffer))
      (should (equal seen "vol-1")))))

(ert-deftest openstack-open-id-unknown ()
  "An unknown ID signals a `user-error'."
  (let ((openstack-resource--list-cache nil))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (_args) (error "The client must not run"))))
      (should-error (openstack-open-id "nope") :type 'user-error))))

(ert-deftest openstack-read-display-prompts-use-completion ()
  "Every display command completes the ID of its own type."
  (dolist (entry openstack-resource-types)
    (let* ((type (nth 0 entry))
           (mode (nth 1 entry))
           (command (nth 2 entry))
           (seen nil))
      (cl-letf (((symbol-function 'openstack-read--choices-with-rows)
                 (lambda (asked)
                   (should (equal asked type))
                   (list (cons "web-1 (res-1)"
                               (openstack-read-test--row "res-1" "web-1")))))
                ((symbol-function 'completing-read)
                 (lambda (_prompt _collection &rest _) "web-1 (res-1)"))
                ((symbol-function 'openstack-display)
                 (lambda (id mode-arg) (setq seen (cons id mode-arg)))))
        (call-interactively command)
        (should (equal seen (cons "res-1" mode)))))))

(ert-deftest openstack-read-annotation-uses-fields ()
  "The annotation holds the configured row fields that the row has."
  (let ((openstack-read-annotation-fields '("Status" "Size")))
    (let ((row (openstack-read-test--row "srv-1" "web-1")))
      (puthash "Status" "ACTIVE" row)
      (puthash "Size" "20" row)
      (should (equal (openstack-read--annotation row) "  ACTIVE, 20")))
    (should (null (openstack-read--annotation
                   (openstack-read-test--row "srv-2" "web-2"))))))

(ert-deftest openstack-read-choices-table-metadata ()
  "The completion table answers the metadata action.
It names the annotation function of the rows and the category of
the resource type."
  (let* ((choices (list (cons "web-1 (srv-1)"
                               (openstack-read-test--row "srv-1" "web-1"))))
         (table (openstack-read--choices-table choices "server")))
    (let* ((metadata (funcall table "" nil 'metadata))
           (entries (cdr metadata)))
      (should (eq (car metadata) 'metadata))
      (should (functionp (alist-get 'annotation-function entries)))
      (should (eq (alist-get 'category entries) 'openstack-server)))
    (should (equal (funcall table "web" nil t) '("web-1 (srv-1)")))))

(ert-deftest openstack-read-category-names-the-type ()
  "Every resource type gets its own completion category."
  (dolist (entry openstack-resource-types)
    (let ((type (nth 0 entry)))
      (should (eq (openstack-read--category type)
                  (intern (format "openstack-%s" type)))))))

(ert-deftest openstack-read-id-keeps-a-history ()
  "Every prompt names its own history.
`savehist' adds the value of `minibuffer-history-variable' to
`savehist-minibuffer-history-variables' when a minibuffer runs, so
a named history per prompt keeps the answers of one session in the
history file.  A renamed prompt or a new prompt without a history
fails here."
  (dolist (case '((openstack-read-id . openstack-read-id-history)
                  (openstack-read-resource
                   . openstack-read-resource-history)))
    (let ((openstack-resource--list-cache nil)
          (openstack-resource--show-cache nil)
          (history nil))
      (openstack-read-test--with-client calls
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (_prompt _collection _predicate _require _initial
                            hist)
                     (setq history hist)
                     (if (eq (car case) 'openstack-read-id)
                         "web-1 (srv-1)"
                       "server web-1 (srv-1)"))))
          (cond ((eq (car case) 'openstack-read-id)
                 (should (equal (openstack-read-id "server") "srv-1")))
                (t
                 (should (equal (openstack-read-resource)
                                '(:type "server" :id "srv-1")))))
          (should (eq history (cdr case))))))))

(ert-deftest openstack-read-id-annotation-needs-no-cache ()
  "A choice keeps its row, so the annotation reads no cache entry.
The prompt annotates every candidate of a long list, and a cache
lookup per candidate would scan every type."
  (let ((openstack-resource--list-cache nil)
        (openstack-read-annotation-fields '("Status"))
        (annotation nil))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (_args)
                 (let ((row (openstack-read-test--row "srv-1" "web-1")))
                   (puthash "Status" "ACTIVE" row)
                   (list row))))
              ((symbol-function 'completing-read)
               (lambda (_prompt collection &rest _args)
                 (setq annotation
                       (alist-get 'annotation-function
                                  (cdr (funcall collection "" nil 'metadata))))
                 "web-1 (srv-1)")))
      (should (equal (openstack-read-id "server") "srv-1"))
      (setq openstack-resource--list-cache nil)
      (should (equal (funcall annotation "web-1 (srv-1)") "  ACTIVE")))))

(ert-deftest openstack-read-id-annotates-candidates ()
  "`openstack-read-id' passes a table that annotates each candidate."
  (let ((openstack-resource--list-cache nil)
        (openstack-read-annotation-fields '("Status"))
        (metadata nil))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (_args)
                 (let ((row (openstack-read-test--row "srv-1" "web-1")))
                   (puthash "Status" "ACTIVE" row)
                   (list row))))
              ((symbol-function 'completing-read)
               (lambda (_prompt collection &rest _args)
                 (setq metadata (funcall collection "" nil 'metadata))
                 "web-1 (srv-1)")))
      (should (equal (openstack-read-id "server") "srv-1"))
      (let ((annotation (alist-get 'annotation-function (cdr metadata))))
        (should (equal (funcall annotation "web-1 (srv-1)")
                       "  ACTIVE"))))))

(ert-deftest openstack-read-resource-any-type ()
  "One prompt offers the resources of every cached type."
  (let ((openstack-resource--list-cache nil)
        (labels nil))
    (openstack-read-test--with-client calls
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt collection &rest _)
                   (setq labels (funcall collection "" nil t))
                   "server web-1 (srv-1)")))
        (should (equal (openstack-read-resource)
                       '(:type "server" :id "srv-1")))))
    (should (member "server web-1 (srv-1)" labels))
    (should (member "volume data-1 (vol-1)" labels))))

(ert-deftest openstack-read-resource-accepts-a-typed-id ()
  "A typed ID that no candidate names resolves its type."
  (let ((openstack-resource--list-cache nil))
    (openstack-read-test--with-client calls
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt _collection &rest _) "srv-1")))
        (should (equal (openstack-read-resource)
                       '(:type "server" :id "srv-1")))))))

(ert-deftest openstack-read-resource-table-metadata ()
  "The mixed prompt names one category and annotates each row."
  (let* ((row (openstack-read-test--row "srv-1" "web-1"))
         (choices (list (cons "server web-1 (srv-1)"
                              (list :type "server" :id "srv-1" :row row))))
         (openstack-read-annotation-fields '("Status"))
         (table (openstack-read--any-choices-table choices)))
    (puthash "Status" "ACTIVE" row)
    (let* ((metadata (funcall table "" nil 'metadata))
           (entries (cdr metadata)))
      (should (eq (alist-get 'category entries) 'openstack-resource))
      (should (equal (funcall (alist-get 'annotation-function entries)
                              "server web-1 (srv-1)")
                     "  ACTIVE")))))

(ert-deftest openstack-open-id-interactive-reads-any-resource ()
  "Interactive use of `openstack-open-id' reads any resource."
  (let ((seen nil))
    (cl-letf (((symbol-function 'openstack-read-resource)
               (lambda (&optional _prompt)
                 (list :type "volume" :id "vol-1")))
              ((symbol-function 'openstack-volume-display)
               (lambda (id) (setq seen id))))
      (call-interactively #'openstack-open-id)
      (should (equal seen "vol-1")))))

;;; Console log

(ert-deftest openstack-console-log-mode-is-derived ()
  "The console log view derives from the base mode.
It inherits the refresh pipeline, the ID handling and the bookmark
record, and it turns the URLs of the log into links."
  (with-temp-buffer
    (openstack-console-log-mode)
    (should (derived-mode-p 'openstack-mode))
    (should (eq openstack-fetch-function
                #'openstack-resource-console-log-async))
    (should (eq openstack-render-function #'openstack-console--render))
    (should (equal openstack-id-prefix "compute"))
    (should (eq (key-binding [mouse-1]) #'mouse-set-point))
    (should (bound-and-true-p goto-address-mode))))

(ert-deftest openstack-console-render-inserts-the-log ()
  "The renderer inserts the log text unchanged."
  (with-temp-buffer
    (openstack-console-log-mode)
    (let ((inhibit-read-only t))
      (openstack-console--render "srv-1"
                                 "Booting from Hard Disk...\nlogin: \n"))
    (should (equal (buffer-string)
                   "Booting from Hard Disk...\nlogin: \n"))))

(ert-deftest openstack-console-render-keeps-its-own-section-kind ()
  "The log buffer names its own root section.
A fold then never mixes with the folds of a show buffer, because
the ident of a section starts at the root value."
  (with-temp-buffer
    (openstack-console-log-mode)
    (let ((inhibit-read-only t))
      (openstack-console--render "srv-1" "line one\nline two\n"))
    (should (eq openstack--buffer-kind 'openstack-console-log))
    (should (eq (oref magit-root-section value) 'openstack-console-log))
    (should-not (oref magit-root-section content))
    (should (= (point-max) (oref magit-root-section end)))))

(ert-deftest openstack-console-log-displays-its-own-buffer ()
  "The command displays the log in a buffer named after the mode."
  (let ((seen nil))
    (cl-letf (((symbol-function 'openstack-display)
               (lambda (id &optional mode)
                 (setq seen (list id mode openstack-buffer-name))
                 :buffer)))
      (should (eq (openstack-console-log "srv-1") :buffer))
      (should (equal seen
                     '("srv-1" openstack-console-log-mode
                       "*OpenStack Console Log*"))))))

(ert-deftest openstack-console-log-refreshes ()
  "Delivered text renders through the refresh pipeline."
  (let ((openstack-console-log-buffer-name "*OpenStack Console Log test*"))
    (cl-letf (((symbol-function 'openstack-resource-console-log-async)
               (lambda (_id success-fn error-fn)
                 (ignore error-fn)
                 (funcall success-fn "line one\n")
                 :handle)))
      (unwind-protect
          (progn
            (openstack-console-log "srv-1")
            (let ((buf (get-buffer "*OpenStack Console Log test* <srv-1>")))
              (should buf)
              (with-current-buffer buf
                (should (equal (buffer-string) "line one\n"))
                (should openstack--rendered)
                (should (null openstack--last-error)))))
        (let ((buf (get-buffer "*OpenStack Console Log test* <srv-1>")))
          (when buf (kill-buffer buf)))))))

(provide 'openstack-mode-test)
;;; openstack-mode-test.el ends here
