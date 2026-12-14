;;; openstack-transport.el --- Shared OpenStack transport lifecycle -*- lexical-binding: t; -*-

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

;; Shared lifecycle for the OpenStack transports.  The CLI and HTTP
;; adapters keep their protocol details, while this module owns the
;; rules that every asynchronous request must follow: callbacks are
;; functions, JSON uses the package's wire shape, a request completes
;; at most once, a timeout timer is cancelled on settlement, and
;; callers cancel any handle through `openstack-transport-cancel'.
;;
;; A transport request handle carries the cancellation closure and
;; the timeout timer.  The HTTP request structure includes that
;; handle, and the CLI adapter returns one too, so the data layer and
;; the display pipeline have one cancellation contract instead of
;; branching on processes and API objects.  The legacy process method
;; remains for custom fetchers that return a process directly.
;;
;; The error root stays in `openstack-error.el', independent of both
;; adapters.  Each adapter keeps its own condition subtype.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'openstack-error)

;;; Requests

(cl-defstruct (openstack-transport-request
               (:constructor openstack-transport--make-request))
  "Handle of one asynchronous transport request.
DONE is non-nil once the request completed or was cancelled.
TIMER is an optional timeout timer.  CANCEL is a function called
with the request when a caller cancels it; it releases the process
or socket the adapter owns."
  done
  timer
  cancel)

;;; Shared checks and parsing

(defun openstack-transport--check-callbacks (success-fn error-fn)
  "Signal `user-error' unless SUCCESS-FN and ERROR-FN are functions.
Both callbacks are mandatory: an adapter would otherwise fail with
`funcall' on nil, far away from the call site that omitted one."
  (dolist (pair `((success-fn . ,success-fn) (error-fn . ,error-fn)))
    (unless (functionp (cdr pair))
      (user-error "openstack-transport: %s must be a function" (car pair))))
  t)

(defun openstack-transport--parse-json (text)
  "Parse TEXT as JSON with hash tables, lists, and nil for nulls.
Signal an error when TEXT is not valid JSON."
  (declare (side-effect-free t))
  (with-temp-buffer
    (insert text)
    (goto-char (point-min))
    (json-parse-buffer
     :object-type 'hash-table
     :array-type 'list
     :null-object nil
     :false-object nil)))

;;; Lifecycle

(defun openstack-transport--cancel-timer (request)
  "Cancel the timeout timer of REQUEST, when one runs."
  (when-let* ((timer (openstack-transport-request-timer request)))
    (cancel-timer timer)
    (setf (openstack-transport-request-timer request) nil)))

(defun openstack-transport--claim (request)
  "Claim REQUEST for completion, returning non-nil when claimed.
The first caller marks the request done and cancels its timeout
timer; every later completion or cancellation returns nil, so an
adapter runs at most one callback."
  (unless (openstack-transport-request-done request)
    (setf (openstack-transport-request-done request) t)
    (openstack-transport--cancel-timer request)
    t))

(cl-defgeneric openstack-transport-cancel (request)
  "Cancel REQUEST and run no callback afterwards.
REQUEST is a transport request handle, a CLI process, or an API
request.  A nil, finished or already cancelled request does
nothing.  Return nil.")

(cl-defmethod openstack-transport-cancel ((request openstack-transport-request))
  "Cancel the transport request handle REQUEST."
  (unless (openstack-transport-request-done request)
    (setf (openstack-transport-request-done request) t)
    (openstack-transport--cancel-timer request)
    (when-let* ((cancel (openstack-transport-request-cancel request)))
      (funcall cancel request)))
  nil)

(cl-defmethod openstack-transport-cancel ((request process))
  "Cancel the CLI process REQUEST."
  (when (process-live-p request)
    (delete-process request))
  nil)

(cl-defmethod openstack-transport-cancel ((_request t))
  "Ignore the non-handle REQUEST and return nil."
  nil)

(provide 'openstack-transport)
;;; openstack-transport.el ends here
