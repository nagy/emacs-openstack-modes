;;; openstack-buffer-url-test.el --- Tests for openstack-buffer-url -*- lexical-binding: t; -*-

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
(require 'openstack-buffer-url)
(require 'openstack-resources)

;;; Provider

(ert-deftest openstack-buffer-url-show-buffer ()
  "A show buffer returns its core Horizon detail URL."
  (let ((openstack-web-base-url "https://horizon.example.org"))
    (with-temp-buffer
      (openstack-server-mode)
      (setq-local openstack--id "srv-1")
      (should (equal (openstack-buffer-url)
                     "https://horizon.example.org/project/instances/srv-1")))
    (with-temp-buffer
      (openstack-network-mode)
      (setq-local openstack--id "net-1")
      (should (equal (openstack-buffer-url)
                     "https://horizon.example.org/project/networks/net-1/detail")))
    (with-temp-buffer
      (openstack-container-mode)
      (setq-local openstack--id "logs")
      (should (equal (openstack-buffer-url)
                     (concat "https://horizon.example.org/project/containers/"
                             "container/logs"))))))

(ert-deftest openstack-buffer-url-needs-a-base-url ()
  "Without `openstack-web-base-url', a show buffer returns nil."
  (dolist (base '(nil ""))
    (let ((openstack-web-base-url base))
      (with-temp-buffer
        (openstack-server-mode)
        (setq-local openstack--id "srv-1")
        (should-not (openstack-buffer-url))))))

(ert-deftest openstack-buffer-url-skips-other-buffers ()
  "List, console and base buffers return nil."
  (let ((openstack-web-base-url "https://horizon.example.org"))
    (with-temp-buffer
      (openstack-server-list-mode)
      (should-not (openstack-buffer-url)))
    (with-temp-buffer
      (openstack-console-log-mode)
      (setq-local openstack--id "srv-1")
      (should-not (openstack-buffer-url)))
    (with-temp-buffer
      (openstack-mode)
      (setq-local openstack--id "srv-1")
      (should-not (openstack-buffer-url)))))

(ert-deftest openstack-buffer-url-skips-types-without-a-page ()
  "Types without a core Horizon page return nil."
  (let ((openstack-web-base-url "https://horizon.example.org"))
    (dolist (mode '(openstack-flavor-mode openstack-domain-mode
                    openstack-load-balancer-mode openstack-listener-mode
                    openstack-pool-mode openstack-member-mode
                    openstack-health-monitor-mode))
      (with-temp-buffer
        (funcall mode)
        (setq-local openstack--id "res-1")
        (should-not (openstack-buffer-url))))))

(ert-deftest openstack-buffer-url-keeps-a-local-prefix ()
  "A buffer-local prefix enables a URL for a type without a default."
  (let ((openstack-web-base-url "https://horizon.example.org"))
    (with-temp-buffer
      (openstack-flavor-mode)
      (setq-local openstack--id "flavor-1")
      (setq-local openstack-id-prefix "admin/flavors")
      (should (equal (openstack-buffer-url)
                     "https://horizon.example.org/admin/flavors/flavor-1")))))

;;; Autoloads

(ert-deftest openstack-buffer-url-autoloads-register-provider ()
  "The autoloads add the provider when `buffer-url' loads."
  (let ((autoloads (openstack-test--autoloads "openstack-buffer-url.el")))
    (should (string-match-p
             "^(autoload 'openstack-buffer-url \"openstack-buffer-url\""
             autoloads))
    (should (string-match-p
             (regexp-quote
              "(with-eval-after-load 'buffer-url (add-hook 'buffer-url-provider-functions #'openstack-buffer-url))")
             autoloads))))

(provide 'openstack-buffer-url-test)
;;; openstack-buffer-url-test.el ends here
