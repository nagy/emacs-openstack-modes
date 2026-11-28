;;; openstack-url-test.el --- Tests for openstack-url -*- lexical-binding: t; -*-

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
(require 'openstack-url)

;;; Tests

(ert-deftest openstack-url-registers-handler ()
  "Loading the library registers the scheme with `browse-url'."
  (should (assoc openstack-url-regexp browse-url-default-handlers)))

(ert-deftest openstack-url-regexp-autoloaded ()
  "The regexp reaches the autoload file together with the handler.
Without a cookie on the defconst, the copied registration form
would reference a void variable when the autoloads load."
  (let ((source (with-temp-buffer
                  (insert-file-contents
                   (openstack-test--source "openstack-url.el"))
                  (buffer-string))))
    (should (string-match-p
             "^;;;###autoload\n(defconst openstack-url-regexp\\b" source))))

(ert-deftest openstack-url-browse-autoloaded ()
  "The handler registration reaches the autoload file with a stub.
The form names `openstack-url-browse', and `browse-url' calls that
symbol as its handler.  The autoload file needs both the
registration and the stub: the registration alone names a void
function, and the stub alone leaves the scheme unregistered."
  (let ((autoloads (openstack-test--autoloads "openstack-url.el")))
    (should (string-match-p "^(autoload 'openstack-url-browse \"openstack-url\""
                            autoloads))
    (should (string-match-p
             "^(add-to-list 'browse-url-default-handlers (cons openstack-url-regexp #'openstack-url-browse)"
             autoloads))))

(ert-deftest openstack-url-split-type-and-id ()
  "A URL of the TYPE/ID form yields both parts."
  (should (equal (openstack-url-split "server/srv-1")
                 (cons "server" "srv-1")))
  ;; An ID may hold a slash-free name with a dash, and the type ends
  ;; at the first slash only.
  (should (equal (openstack-url-split "network/project/net-1")
                 (cons "network" "project/net-1"))))

(ert-deftest openstack-url-split-id-alone ()
  "A URL without a slash yields a nil type."
  (should (equal (openstack-url-split "srv-1") (cons nil "srv-1"))))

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

(provide 'openstack-url-test)
;;; openstack-url-test.el ends here
