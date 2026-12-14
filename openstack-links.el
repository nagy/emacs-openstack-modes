;;; openstack-links.el --- Optional OpenStack resource links -*- lexical-binding: t; -*-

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
;;
;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
;; Affero General Public License for more details.
;;
;; You should have received a copy of the GNU Affero General Public
;; License along with this program.  If not, see
;; <https://www.gnu.org/licenses/>.

;;; Commentary:

;; Optional adapters that connect the OpenStack link grammar to three
;; Emacs protocols: `browse-url', Org links and xref.  The module
;; stays opt-in and out of `openstack.el', so a user who does not want
;; these integrations installs and loads nothing extra.
;;
;; The grammar itself lives in `openstack-mode.el': `openstack--link-object'
;; parses `openstack:TYPE/ID' and `openstack:ID', `openstack-dashboard-url'
;; builds the dashboard URL, and `openstack-open-id' is the one display
;; dispatch.  The adapters below only translate their protocol to those
;; two entry points.
;;
;; The URL scheme opens a resource from mail, logs, `goto-address-mode',
;; and other buffers.  A URL has the form `openstack:TYPE/ID' or
;; `openstack:ID'.  The Org link type names `TYPE/ID' and exports it as
;; the dashboard URL.  The xref backend opens the resource whose ID sits
;; at point and lists cached references for `M-?'.
;;
;; Enable the Org link type in your init file:
;;
;;   (with-eval-after-load 'org
;;     (require 'openstack-links))
;;
;; The installed autoloads already carry the URL handler registration,
;; the xref hook entry, and the stubs that load this library on first
;; use.  Requiring the module enables the Org link type as well.

;;; Code:

(require 'browse-url)
(require 'ol)
(require 'thingatpt)
(require 'xref)
(require 'openstack-mode)
(require 'openstack-resources)

;;; URL scheme

;;;###autoload
(defconst openstack-url-regexp "\\`openstack:"
  "Regexp that matches an `openstack:' URL.")

;;;###autoload
(defun openstack-url-browse (url &rest _args)
  "Open the OpenStack resource named by URL.
URL takes the form `openstack:TYPE/ID' or `openstack:ID'.  ARGS
are ignored, as `browse-url-handlers' require.
This function carries an autoload cookie, because the `add-to-list'
form below reaches the autoload file through its own cookie.  That
form names this function, so the stub here must exist: a handler
list without a definition signals `void-function' on the first
`openstack:' URL.  The stub loads this library then."
  (pcase (openstack--link-object url)
    (`(,type . ,id)
     (openstack-open-id id type))))

;; The cookie copies this form into the autoload file, so `browse-url'
;; knows the scheme before this library loads.  The cookie on
;; `openstack-url-browse' above writes the stub that the copied form
;; calls, which loads this library on the first `openstack:' URL.
;; Keep both cookies: the form alone names a void function, and the
;; stub alone leaves the scheme unregistered.  The defconst needs its
;; own cookie, because the copied form reads the variable.
;;;###autoload
(add-to-list 'browse-url-default-handlers
             (cons openstack-url-regexp #'openstack-url-browse))

;;; Org links

(defun openstack-org--object (path)
  "Return the (TYPE . ID) pair that the Org link PATH names.
Signal a `user-error' when PATH does not follow the TYPE/ID form."
  (declare (side-effect-free t))
  (let ((object (and (stringp path)
                     (not (string-prefix-p "/" path))
                     (openstack--link-object (concat "openstack:" path)))))
    (unless (and object
                 (stringp (car object))
                 (not (string-empty-p (car object)))
                 (stringp (cdr object))
                 (not (string-empty-p (cdr object))))
      (user-error "Malformed OpenStack link, expected TYPE/ID: %s" path))
    object))

(defun openstack-org-follow (path &optional _arg)
  "Open the OpenStack resource named by the link PATH.
PATH is TYPE/ID; the display command of TYPE opens the resource
in its own mode.  ARG is ignored."
  (pcase-let ((`(,type . ,id) (openstack-org--object path)))
    (openstack-open-id id type)))

(defun openstack-org-complete (&optional _arg)
  "Complete an `openstack' link, prompting for type and ID.
ARG is ignored.  Return the link path TYPE/ID.  The type prompt
keeps its answers in `openstack-read-type-history'."
  (let ((type (completing-read "OpenStack resource type: "
                               (mapcar #'car openstack-resource-types)
                               nil t nil 'openstack-read-type-history)))
    (format "openstack:%s/%s" type
            (read-string "OpenStack resource ID: "))))

(defun openstack-org--description (type id)
  "Return a link description for the resource of TYPE with ID.
Prefer the name the last fetch rendered, fall back to ID."
  (declare (side-effect-free t))
  (let ((name (openstack-resource-name openstack--last-data)))
    (format "OpenStack %s %s" type
            (if (and (stringp name) (not (string-empty-p name)))
                name
              id))))

(defun openstack-org-store ()
  "Store an `openstack' link to the resource in the current buffer.
Return nil outside a resource buffer and in collection buffers,
which have no resource ID."
  (when (derived-mode-p 'openstack-mode)
    (when-let* ((id (openstack--resource-id))
                (type (openstack-resource-type-for-mode major-mode)))
      (org-link-store-props
       :type "openstack"
       :link (format "openstack:%s/%s" type id)
       :description (openstack-org--description type id))
      t)))

(defconst openstack-org--html-escapes
  '(("&" . "&amp;") ("<" . "&lt;") (">" . "&gt;") ("\"" . "&quot;"))
  "Characters that need an entity in exported HTML.
The list stays here instead of calling `org-html-encode-plain-text',
because that function lives in `ox-html' and this library must
load without the HTML exporter.")

(defun openstack-org--html-escape (text)
  "Return TEXT with every HTML metacharacter replaced by an entity.
The result is safe in element content and in a quoted attribute,
so a hostile resource name cannot inject markup into the export."
  (declare (side-effect-free t))
  (replace-regexp-in-string
   (regexp-opt (mapcar #'car openstack-org--html-escapes))
   (lambda (match) (cdr (assoc match openstack-org--html-escapes)))
   text t t))

(defconst openstack-org--latex-escapes
  '(("\\" . "\\textbackslash{}") ("{" . "\\{") ("}" . "\\}")
    ("$" . "\\$") ("%" . "\\%") ("&" . "\\&")
    ("_" . "\\_") ("#" . "\\#") ("~" . "\\textasciitilde{}")
    ("^" . "\\textasciicircum{}"))
  "Characters that need an escape in a LaTeX argument.
The list stays here instead of calling `org-latex--protect-text',
because that function lives in `ox-latex' and this library must
load without the LaTeX exporter.")

(defun openstack-org--latex-escape (text)
  "Return TEXT with every LaTeX metacharacter escaped.
A resource name with a brace, a percent sign or a backslash would
otherwise end the argument or comment out the rest of the line."
  (declare (side-effect-free t))
  (replace-regexp-in-string
   (regexp-opt (mapcar #'car openstack-org--latex-escapes))
   (lambda (match) (cdr (assoc match openstack-org--latex-escapes)))
   text t t))

(defun openstack-org--md-escape-text (text)
  "Return TEXT with the characters that end a markdown link escaped."
  (declare (side-effect-free t))
  (replace-regexp-in-string
   (regexp-opt '("\\" "[" "]"))
   (lambda (match) (concat "\\" match))
   text t t))

(defun openstack-org--md-escape-url (url)
  "Return URL with the parentheses and backslashes escaped.
An unescaped parenthesis ends the destination of a markdown link."
  (declare (side-effect-free t))
  (replace-regexp-in-string
   (regexp-opt '("\\" "(" ")"))
   (lambda (match) (concat "\\" match))
   url t t))

(defun openstack-org-export (path description backend _info)
  "Export the `openstack' link PATH to the dashboard.
PATH is TYPE/ID, DESCRIPTION is the link text, BACKEND is the
export backend.  The URL comes from `openstack--dashboard-url-of'.
HTML and markdown keep the link; a backend without a link syntax
keeps the description.  Every backend that takes the URL escapes it
and the description, because a container or server name comes from
the cloud.  An unknown type exports the plain path, so a document
still builds."
  (declare (side-effect-free t))
  (condition-case nil
      (pcase-let* ((`(,type . ,id) (openstack-org--object path))
                   (desc (or description path))
                   (url (openstack--dashboard-url-of type id)))
        (pcase backend
          ('html (format "<a href=\"%s\">%s</a>"
                         (openstack-org--html-escape url)
                         (openstack-org--html-escape desc)))
          ('latex (format "\\href{%s}{%s}"
                          (openstack-org--latex-escape url)
                          (openstack-org--latex-escape desc)))
          ('md (format "[%s](%s)"
                       (openstack-org--md-escape-text desc)
                       (openstack-org--md-escape-url url)))
          (_ desc)))
    (user-error (or description path))))

(org-link-set-parameters "openstack"
                         :follow #'openstack-org-follow
                         :complete #'openstack-org-complete
                         :store #'openstack-org-store
                         :export #'openstack-org-export)

;;; Xref backend

;;; Location

(cl-defstruct openstack-xref-location
  "Location of an OpenStack resource, for `xref'."
  type
  id)

(cl-defmethod xref-location-marker ((location openstack-xref-location))
  "Open the display buffer of LOCATION and return a marker there."
  (let ((buffer (openstack-open-id
                 (openstack-xref-location-id location)
                 (openstack-xref-location-type location))))
    (with-current-buffer buffer
      (copy-marker (point-min)))))

(cl-defmethod xref-location-group ((location openstack-xref-location))
  "Return the group title of LOCATION."
  (format "OpenStack %s" (openstack-xref-location-type location)))

(cl-defmethod xref-location-line ((_location openstack-xref-location))
  "Return the line number of an OpenStack resource, which is 1."
  1)

;;; Identifier

(defun openstack-xref-identifier-at-point ()
  "Return the OpenStack resource ID at point, or nil.
Ask the `openstack-id' thing, which prefers a collection row
object or the `openstack-id' text property of a rendered field and
falls back to a UUID under point."
  (declare (side-effect-free t))
  (thing-at-point 'openstack-id t))

;;;###autoload
(defun openstack-xref-backend ()
  "Return the OpenStack xref backend when point holds a resource ID.
A collection row object or an `openstack-id' text property claims
the identifier at once; a bare UUID claims it only when
`openstack-resource-cached-type' finds its type, so another backend
still handles a foreign UUID.  When `xref-find-definitions' asks and
the cache does not hold the ID, the probe says how to teach it.
This function carries an autoload cookie, because the `add-hook'
form below reaches the autoload file through its own cookie.  That
form names this function, so the stub here must exist: a hook entry
without a definition signals `void-function', and
`xref-find-backend' runs that hook in every buffer.  The stub loads
this library on the first xref request."
  (let ((id (openstack-xref-identifier-at-point)))
    (when id
      (cond ((openstack--id-property-at-point) 'openstack)
            ((openstack-resource-cached-type id) 'openstack)
            ;; A probe stays quiet for a foreign UUID, because every
            ;; buffer runs it.  The user who asks for a definition
            ;; over the UUID needs the hint.
            ((eq this-command 'xref-find-definitions)
             (message "OpenStack: %s is not in the list cache; %s"
                      id "run M-x openstack-read-refresh")
             nil)))))

;;; Backend

(cl-defmethod xref-backend-identifier-at-point ((_backend (eql openstack)))
  "Return the identifier at point, or signal a `user-error'."
  (or (openstack-xref-identifier-at-point)
      (user-error "No OpenStack resource ID at point")))

(cl-defmethod xref-backend-identifier-completion-table
    ((_backend (eql openstack)))
  "Return the cached resource IDs as completion candidates."
  (openstack-resource-cached-ids))

(cl-defmethod xref-backend-definitions ((_backend (eql openstack)) identifier)
  "Return the definition of the resource with IDENTIFIER.
Signal a `user-error' when the list cache holds no row of
IDENTIFIER: the type lookup runs no client call, so a jump to a
resource that the cache does not know cannot resolve."
  (let ((type (openstack-resource-cached-type identifier)))
    (unless type
      (user-error "OpenStack: %s is not in the list cache; %s"
                  identifier "run M-x openstack-read-refresh"))
    (list (xref-make
           (format "OpenStack %s %s" type
                   (or (openstack-resource-cached-name identifier) identifier))
           (make-openstack-xref-location :type type :id identifier)))))

(cl-defmethod xref-backend-references ((_backend (eql openstack)) identifier)
  "Return the cached resources that mention IDENTIFIER in a field.
Read the cached `RESOURCE list' rows only, so the scan runs no
client call.  It finds the direct relations a list row reports,
such as the image of a server or the network of a port; fill the
cache with `openstack-read-refresh' to widen it."
  (mapcar
   (lambda (reference)
     (xref-make
      (format "OpenStack %s %s"
              (plist-get reference :type)
              (or (plist-get reference :name)
                  (plist-get reference :id)))
      (make-openstack-xref-location
       :type (plist-get reference :type)
       :id (plist-get reference :id))))
   (openstack-resource-cached-references identifier)))

;; The cookie copies this form into the autoload file, so the
;; backend claims a buffer before this library loads.  The cookie on
;; `openstack-xref-backend' above writes the stub that the copied
;; form calls, which loads this library on the first xref request.
;; Keep both cookies: the form alone names a void function, and the
;; stub alone leaves the hook empty.
;;;###autoload
(add-hook 'xref-backend-functions #'openstack-xref-backend)

(provide 'openstack-links)
;;; openstack-links.el ends here
