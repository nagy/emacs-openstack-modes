;;; openstack-buffer-url.el --- buffer-url support for OpenStack modes -*- lexical-binding: t; -*-

;; Copyright (C) 2026  Daniel Nagy

;; SPDX-License-Identifier: AGPL-3.0-or-later
;; Author: Daniel Nagy <danielnagy@posteo.de>
;; Version: 0.1.0
;; Keywords: tools, convenience
;; URL: https://github.com/nagy/emacs-openstack-modes

;; This file is not part of GNU Emacs.

;; This program is free software: you can redistribute it and/or modify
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

;; Optional adapter from OpenStack show buffers to `buffer-url'.  The
;; file stays opt-in and out of `openstack.el', so a user who does not
;; use `buffer-url' loads nothing extra.
;;
;; `openstack-buffer-url' returns the Horizon URL of a single-resource
;; show buffer, or nil.  It never switches project or region, so the
;; link works only when the Horizon session's active project and region
;; match the resource.  List buffers and the console log return nil,
;; as do resource types without a core Horizon page and buffers
;; without `openstack-web-base-url'.
;;
;; Requiring the module adds the provider to
;; `buffer-url-provider-functions' when `buffer-url' loads, and the
;; installed autoloads queue the same registration before the module
;; loads:
;;
;;   (require 'openstack-buffer-url)

;;; Code:

(require 'openstack-mode)
(require 'openstack-resources)

;;;###autoload
(defun openstack-buffer-url ()
  "Return the Horizon URL of the current OpenStack show buffer, or nil.
Return nil outside a single-resource show buffer, when
`openstack-web-base-url' is nil, or when the resource type has no
core Horizon detail page."
  (when (and (derived-mode-p 'openstack-mode)
             (eq openstack--buffer-kind 'openstack-show))
    (when-let* ((type (openstack-resource-type-for-mode major-mode))
                (id (openstack--resource-id)))
      (condition-case nil
          (openstack--dashboard-url-of type id)
        (user-error nil)))))

;;;###autoload
(with-eval-after-load 'buffer-url
  (add-hook 'buffer-url-provider-functions #'openstack-buffer-url))

(provide 'openstack-buffer-url)
;;; openstack-buffer-url.el ends here
