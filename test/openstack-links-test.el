;;; openstack-links-test.el --- Tests for openstack-links -*- lexical-binding: t; -*-

;; Copyright (C) 2026  Daniel Nagy

;; SPDX-License-Identifier: AGPL-3.0-or-later

;; This file is free software: you can redistribute it and/or modify
;; it under the terms of the GNU Affero General Public License as
;; published by the Free Software Foundation, either version 3 of the
;; License, or (at your option) any later version.
;;
;; This file is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
;; Affero General Public License for more details.
;;
;; You should have received a copy of the GNU Affero General Public
;; License along with this file.  If not, see
;; <https://www.gnu.org/licenses/>.

;;; Code:

(require 'ert)
(require 'openstack-test-helper)
(require 'openstack-links)
(require 'openstack-resources)

;;; URL scheme

(ert-deftest openstack-url-registers-handler ()
  "Loading the library registers the scheme with `browse-url'."
  (should (assoc openstack-url-regexp browse-url-default-handlers)))

(ert-deftest openstack-url-regexp-autoloaded ()
  "The regexp reaches the autoload file together with the handler.
Without a cookie on the defconst, the copied registration form
would reference a void variable when the autoloads load."
  (let ((source (with-temp-buffer
                  (insert-file-contents
                   (openstack-test--source "openstack-links.el"))
                  (buffer-string))))
    (should (string-match-p
             "^;;;###autoload\n(defconst openstack-url-regexp\\b" source))))

(ert-deftest openstack-url-browse-autoloaded ()
  "The handler registration reaches the autoload file with a stub.
The form names `openstack-url-browse', and `browse-url' calls that
symbol as its handler.  The autoload file needs both the
registration and the stub: the registration alone names a void
function, and the stub alone leaves the scheme unregistered."
  (let ((autoloads (openstack-test--autoloads "openstack-links.el")))
    (should (string-match-p
             "^(autoload 'openstack-url-browse \"openstack-links\""
             autoloads))
    (should (string-match-p
             "^(add-to-list 'browse-url-default-handlers (cons openstack-url-regexp #'openstack-url-browse)"
             autoloads))))

(ert-deftest openstack-url-parser-type-and-id ()
  "A URL of the TYPE/ID form yields both parts."
  (should (equal (openstack--link-object "openstack:server/srv-1")
                 (cons "server" "srv-1")))
  ;; The type ends at the first slash only.
  (should (equal (openstack--link-object
                  "openstack:network/project/net-1")
                 (cons "network" "project/net-1"))))

(ert-deftest openstack-url-parser-id-alone ()
  "A URL without a slash yields a nil type."
  (should (equal (openstack--link-object "openstack:srv-1")
                 (cons nil "srv-1"))))

(ert-deftest openstack-url-browse-opens-resource ()
  "The handler passes the parsed type and ID to `openstack-open-id'."
  (let (seen)
    (cl-letf (((symbol-function 'openstack-open-id)
               (lambda (id &optional type)
                 (setq seen (list id type))
                 'opened)))
      (should (eq (openstack-url-browse "openstack:server/srv-1") 'opened))
      (should (equal seen '("srv-1" "server")))
      (openstack-url-browse "openstack://network/net-1")
      (should (equal seen '("net-1" "network")))
      (openstack-url-browse "openstack:srv-1")
      (should (equal seen '("srv-1" nil))))))

;;; Org links

(ert-deftest openstack-links-org-registers-link-type ()
  "The `openstack' link type carries all four handlers."
  (should (eq (org-link-get-parameter "openstack" :follow)
              #'openstack-org-follow))
  (should (eq (org-link-get-parameter "openstack" :complete)
              #'openstack-org-complete))
  (should (eq (org-link-get-parameter "openstack" :store)
              #'openstack-org-store))
  (should (eq (org-link-get-parameter "openstack" :export)
              #'openstack-org-export)))

(ert-deftest openstack-links-org-types-are-reachable ()
  "Every link type names a mode and a display command."
  (dolist (entry openstack-resource-types)
    (should (fboundp (nth 1 entry)))
    (should (fboundp (nth 2 entry)))))

(ert-deftest openstack-links-org-split ()
  "A well-formed path splits into type and ID, a bad one signals."
  (should (equal (openstack-org--object "server/srv-1")
                 '("server" . "srv-1")))
  ;; IDs never contain a slash, so the first slash separates the parts.
  (should (equal (openstack-org--object "network/net/1")
                 '("network" . "net/1")))
  (should-error (openstack-org--object "server") :type 'user-error)
  (should-error (openstack-org--object "server/") :type 'user-error)
  (should-error (openstack-org--object "/server/srv-1") :type 'user-error))

(ert-deftest openstack-links-org-follow-dispatches-by-type ()
  "Following a link calls the display command of its type."
  (dolist (case '(("server" . openstack-server-display)
                  ("volume" . openstack-volume-display)
                  ("image" . openstack-image-display)
                  ("network" . openstack-network-display)
                  ("project" . openstack-project-display)
                  ("container" . openstack-container-display)))
    (let ((seen nil))
      (cl-letf (((symbol-function (cdr case))
                 (lambda (id) (setq seen id))))
        (openstack-org-follow (format "%s/res-1" (car case)))
        (should (equal seen "res-1"))))))

(ert-deftest openstack-links-org-follow-rejects-unknown-type ()
  "An unknown type and a malformed path signal a `user-error'."
  (should-error (openstack-org-follow "ironic/res-1") :type 'user-error)
  (should-error (openstack-org-follow "res-1") :type 'user-error))

(ert-deftest openstack-links-org-store ()
  "Storing from a resource buffer writes TYPE/ID and the name."
  (let ((buf (generate-new-buffer " *ol-openstack-store*"))
        (props nil))
    (unwind-protect
        (progn
          (with-current-buffer buf
            (openstack-server-mode)
            (setq-local openstack--id "srv-1")
            (setq-local openstack--last-data
                        (let ((data (make-hash-table :test 'equal)))
                          (puthash "name" "web-1" data)
                          data)))
          (cl-letf (((symbol-function 'org-link-store-props)
                     (lambda (&rest plist) (setq props plist))))
            (with-current-buffer buf
              (should (eq (openstack-org-store) t))))
          (should (equal (plist-get props :type) "openstack"))
          (should (equal (plist-get props :link) "openstack:server/srv-1"))
          (should (equal (plist-get props :description)
                         "OpenStack server web-1")))
      (kill-buffer buf))))

(ert-deftest openstack-links-org-store-falls-back-to-id ()
  "Without rendered data the description uses the ID."
  (let ((buf (generate-new-buffer " *ol-openstack-store*")))
    (unwind-protect
        (with-current-buffer buf
          (openstack-network-mode)
          (setq-local openstack--id "net-1")
          (should (string-match-p
                   "OpenStack network net-1"
                   (openstack-org--description "network" "net-1"))))
      (kill-buffer buf))))

(ert-deftest openstack-links-org-store-ignores-other-buffers ()
  "A plain buffer, an unknown mode and a collection store nothing."
  (with-temp-buffer
    (should (null (openstack-org-store))))
  (let ((buf (generate-new-buffer " *ol-openstack-store*")))
    (unwind-protect
        (with-current-buffer buf
          (openstack-mode)
          (setq-local openstack--id "res-1")
          ;; The base mode is not in `openstack-resource-types'.
          (should (null (openstack-org-store))))
      (kill-buffer buf)))
  (let ((buf (generate-new-buffer " *ol-openstack-store*")))
    (unwind-protect
        (with-current-buffer buf
          (openstack-network-list-mode)
          (setq-local openstack-collection t)
          ;; A collection buffer has no resource ID.
          (should (null (openstack-org-store))))
      (kill-buffer buf))))

(ert-deftest openstack-links-org-dashboard-url-follows-modes ()
  "The exported URL uses the mode's own path settings."
  (let ((openstack-web-base-url "https://horizon.example.org"))
    (dolist (entry openstack-resource-types)
      (let ((type (nth 0 entry)))
        (with-temp-buffer
          (funcall (nth 1 entry))
          (should (equal (openstack--dashboard-url-of type "res-1")
                         (openstack-dashboard-url "res-1"))))))
    (should (equal (openstack--dashboard-url-of "network" "net-1")
                   "https://horizon.example.org/project/networks/net-1/detail"))
    (should (equal (openstack--dashboard-url-of "server" "srv-1")
                   "https://horizon.example.org/compute/srv-1"))))

(ert-deftest openstack-links-org-export ()
  "Export builds dashboard URLs for HTML, LaTeX and markdown."
  (let ((openstack-web-base-url "https://horizon.example.org"))
    (should (equal
             (openstack-org-export "server/srv-1" "web-1" 'html nil)
             "<a href=\"https://horizon.example.org/compute/srv-1\">web-1</a>"))
    (should (equal
             (openstack-org-export "network/net-1" nil 'latex nil)
             "\\href{https://horizon.example.org/project/networks/net-1/detail}{network/net-1}"))
    (should (equal (openstack-org-export "server/srv-1" "web-1" 'md nil)
                   "[web-1](https://horizon.example.org/compute/srv-1)"))
    (should (equal (openstack-org-export "image/img-1" "ubuntu" 'ascii nil)
                   "ubuntu"))))

(ert-deftest openstack-links-org-export-escapes-html ()
  "HTML export escapes the description and the URL.
A container or server name comes from the cloud, so it must not
reach the exported document as markup."
  (let ((openstack-web-base-url "https://horizon.example.org"))
    (should (equal
             (openstack-org-export "container/a&b"
                                   "x\"><script>alert(1)</script>" 'html nil)
             (concat "<a href=\"https://horizon.example.org/project/containers/a&amp;b\">"
                     "x&quot;&gt;&lt;script&gt;alert(1)&lt;/script&gt;</a>")))))

(ert-deftest openstack-links-org-export-escapes-latex-and-markdown ()
  "LaTeX and markdown escape the characters that end their argument."
  (let ((openstack-web-base-url "https://horizon.example.org"))
    (should (equal
             (openstack-org-export "container/a_b" "50% of x" 'latex nil)
             "\\href{https://horizon.example.org/project/containers/a\\_b}{50\\% of x}"))
    (should (equal (openstack-org-export "server/srv-1" "a]b" 'md nil)
                   "[a\\]b](https://horizon.example.org/compute/srv-1)"))
    (should (equal (openstack-org-export "container/a(b)" "web-1" 'md nil)
                   "[web-1](https://horizon.example.org/project/containers/a\\(b\\))"))))

(ert-deftest openstack-links-org-export-keeps-unknown-types-plain ()
  "An unknown type exports the link text, so a document still builds."
  (should (equal (openstack-org-export "ironic/r-1" "an ironic node" 'html nil)
                 "an ironic node"))
  (should (equal (openstack-org-export "broken" nil 'html nil) "broken")))

(ert-deftest openstack-links-org-complete ()
  "Completion prompts for a type and an ID."
  (cl-letf (((symbol-function 'completing-read)
             (lambda (_prompt collection &rest _)
               (should (member "network" collection))
               "network"))
            ((symbol-function 'read-string) (lambda (_prompt) "net-1")))
    (should (equal (openstack-org-complete) "openstack:network/net-1"))))

(ert-deftest openstack-links-org-complete-keeps-a-history ()
  "The type prompt names `openstack-read-type-history'.
`savehist' then saves the types that the link prompt answered, so
the next session offers them again."
  (let ((history nil))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt _collection _predicate _require _initial hist)
                 (setq history hist)
                 "network"))
              ((symbol-function 'read-string) (lambda (_prompt) "net-1")))
      (openstack-org-complete)
      (should (eq history 'openstack-read-type-history)))))

;;; xref backend

(defconst openstack-xref-test--uuid "6f1e2d3c-0000-4000-8000-0000000000cc"
  "A UUID that no test row carries.")

(defun openstack-xref-test--row (id name)
  "Return a list row hash table with ID and NAME."
  (let ((row (make-hash-table :test 'equal)))
    (puthash "ID" id row)
    (puthash "Name" name row)
    row))

(defmacro openstack-xref-test--with-cache (&rest body)
  "Run BODY with a warm cache and a stubbed CLI client."
  (declare (indent 0))
  `(let ((openstack-resource--list-cache nil))
     (cl-letf (((symbol-function 'openstack-cli-request)
                (lambda (args)
                  (pcase (car args)
                    ("server"
                     (list (openstack-xref-test--row "srv-1" "web-1")))
                    ("network"
                     (list (openstack-xref-test--row
                            openstack-xref-test--uuid "provider")))
                    (_ nil)))))
       (openstack-resource-list-cached "server")
       (openstack-resource-list-cached "network")
       ,@body)))

(ert-deftest openstack-xref-registers-backend ()
  "Loading the library adds the backend probe to xref."
  (should (memq #'openstack-xref-backend xref-backend-functions)))

(ert-deftest openstack-xref-identifier-at-point ()
  "The identifier comes from the text property or a UUID."
  (openstack-xref-test--with-cache
    (let* ((buffer (generate-new-buffer " *openstack-xref-test*"))
           (id "srv-1"))
      (unwind-protect
          (with-current-buffer buffer
            (insert "no id here")
            (should (null (openstack-xref-identifier-at-point)))
            (should (null (openstack-xref-backend)))
            (erase-buffer)
            (insert (propertize id 'openstack-id id))
            (goto-char (point-min))
            (should (equal (openstack-xref-identifier-at-point) id))
            (should (eq (openstack-xref-backend) 'openstack))
            (erase-buffer)
            (insert "log line " openstack-xref-test--uuid " end")
            (goto-char (point-min))
            (search-forward "6f1e2d3c")
            (should (equal (openstack-xref-identifier-at-point)
                           openstack-xref-test--uuid))
            ;; The UUID belongs to a cached network, so the backend claims it.
            (should (eq (openstack-xref-backend) 'openstack))
            (erase-buffer)
            (insert "foreign 00000000-0000-4000-8000-00000000dead id")
            (goto-char (point-min))
            (search-forward "00000000")
            ;; No type carries this UUID, so other backends may run.
            (should (null (openstack-xref-backend))))
        (kill-buffer buffer)))))

(ert-deftest openstack-xref-definitions ()
  "A known ID yields one xref item with a location."
  (openstack-xref-test--with-cache
    (let* ((items (xref-backend-definitions 'openstack
                                            openstack-xref-test--uuid))
           (item (car items))
           (location (xref-item-location item)))
      (should (equal (length items) 1))
      (should (equal (xref-item-summary item)
                     "OpenStack network provider"))
      (should (eq (type-of location) 'openstack-xref-location))
      (should (equal (openstack-xref-location-type location) "network"))
      (should (equal (openstack-xref-location-id location)
                     openstack-xref-test--uuid))
      (should (equal (xref-location-group location) "OpenStack network"))
      (should (equal (xref-location-line location) 1)))))

(ert-deftest openstack-xref-definitions-unknown ()
  "An ID that no cached row carries signals a `user-error'."
  (openstack-xref-test--with-cache
    (should-error (xref-backend-definitions 'openstack "00000000-0000")
                  :type 'user-error)))

(ert-deftest openstack-xref-hints-at-a-cold-cache ()
  "An xref jump to an uncached UUID says how to cache it."
  ;; Any other command over the same UUID stays quiet, because every
  ;; buffer runs the probe.
  (let ((openstack-resource--list-cache nil)
        (this-command 'xref-find-definitions)
        (seen nil))
    (with-temp-buffer
      (insert "id " openstack-xref-test--uuid " here")
      (goto-char (point-min))
      (search-forward "6f1e2d3c")
      (cl-letf (((symbol-function 'message)
                 (lambda (format-string &rest args)
                   (setq seen (apply #'format format-string args)))))
        (should (null (openstack-xref-backend)))
        (should (string-match-p "openstack-read-refresh" seen)))))
  (let ((openstack-resource--list-cache nil)
        (this-command 'xref-find-references)
        (seen nil))
    (with-temp-buffer
      (insert "id " openstack-xref-test--uuid " here")
      (goto-char (point-min))
      (search-forward "6f1e2d3c")
      (cl-letf (((symbol-function 'message)
                 (lambda (&rest _args) (setq seen t))))
        (should (null (openstack-xref-backend)))
        (should-not seen)))))

(ert-deftest openstack-xref-completion-table ()
  "The completion table offers the cached IDs."
  (openstack-xref-test--with-cache
    (should (equal (xref-backend-identifier-completion-table 'openstack)
                   (list "srv-1" openstack-xref-test--uuid)))))

(ert-deftest openstack-xref-location-marker ()
  "The marker opens the display buffer of the location."
  (let* ((buffer (generate-new-buffer " *openstack-xref-target*"))
         (seen nil))
    (unwind-protect
        (with-current-buffer buffer
          (openstack-server-mode)
          (cl-letf (((symbol-function 'openstack-server-display)
                     (lambda (id) (setq seen id) buffer)))
            (let ((marker (xref-location-marker
                           (make-openstack-xref-location
                            :type "server" :id "srv-1"))))
              (should (equal seen "srv-1"))
              (should (eq (marker-buffer marker) buffer))
              (should (equal (marker-position marker) 1)))))
      (kill-buffer buffer))))

(ert-deftest openstack-xref-identifier-errors ()
  "Asking for an identifier away from an ID signals."
  (with-temp-buffer
    (insert "nothing")
    (goto-char (point-min))
    (should-error (xref-backend-identifier-at-point 'openstack)
                  :type 'user-error)))

(ert-deftest openstack-xref-references ()
  "A cached list row that mentions the ID yields a reference."
  (let ((openstack-resource--list-cache nil))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (args)
                 (pcase (car args)
                   ("server"
                    (list (let ((row (openstack-xref-test--row
                                      "srv-1" "web-1")))
                            (puthash "Image ID"
                                     openstack-xref-test--uuid row)
                            row)))
                   ("network"
                    (list (openstack-xref-test--row
                           openstack-xref-test--uuid "provider")))
                   (_ nil)))))
      (openstack-resource-list-cached "server")
      (openstack-resource-list-cached "network")
      (let* ((items (xref-backend-references 'openstack
                                             openstack-xref-test--uuid))
             (item (car items)))
        (should (equal (length items) 1))
        (should (equal (xref-item-summary item)
                       "OpenStack server web-1"))
        (should (eq (type-of (xref-item-location item))
                    'openstack-xref-location))))))

(ert-deftest openstack-xref-references-unknown ()
  "An ID that no cached row mentions yields no reference."
  (openstack-xref-test--with-cache
    (should (null (xref-backend-references
                   'openstack "00000000-0000-4000-8000-00000000dead")))))

(ert-deftest openstack-xref-backend-autoloaded ()
  "The hook entry reaches the autoload file with a stub.
The `add-hook' form names `openstack-xref-backend', and
`xref-find-backend' runs that hook in every buffer.  The autoload
file needs both the hook entry and the stub: the entry alone names
a void function, and the stub alone leaves the hook empty."
  (let ((autoloads (openstack-test--autoloads "openstack-links.el")))
    (should (string-match-p
             "^(autoload 'openstack-xref-backend \"openstack-links\""
             autoloads))
    (should (string-match-p
             "^(add-hook 'xref-backend-functions #'openstack-xref-backend)"
             autoloads))))

(provide 'openstack-links-test)
;;; openstack-links-test.el ends here
