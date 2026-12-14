;;; openstack-transport-test.el --- Tests for openstack-transport -*- lexical-binding: t; -*-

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
(require 'openstack-transport)

(ert-deftest openstack-transport-parse-json-wire-shape ()
  "The shared JSON parser yields hash tables, lists and nil nulls."
  (let ((object (openstack-transport--parse-json
                 "{\"name\": \"web-1\", \"active\": true, \"links\": [1],
                   \"flavor\": null}")))
    (should (hash-table-p object))
    (should (equal (gethash "name" object) "web-1"))
    (should (eq (gethash "active" object) t))
    (should (equal (gethash "links" object) '(1)))
    (should (null (gethash "flavor" object))))
  (should-error (openstack-transport--parse-json "not json")))

(ert-deftest openstack-transport-check-callbacks ()
  "Both callbacks are mandatory functions."
  (should (openstack-transport--check-callbacks #'ignore #'ignore))
  (should-error (openstack-transport--check-callbacks nil #'ignore)
                :type 'user-error)
  (should-error (openstack-transport--check-callbacks #'ignore "bad")
                :type 'user-error))

(ert-deftest openstack-transport-cancel-runs-the-cancel-closure ()
  "Cancelling a request handle runs its closure once and marks it done."
  (let ((calls 0))
    (let ((request
           (openstack-transport--make-request
            :cancel (lambda (_request) (setq calls (1+ calls))))))
      (should-not (openstack-transport-request-done request))
      (should (null (openstack-transport-cancel request)))
      (should (openstack-transport-request-done request))
      (should (= calls 1))
      (should (null (openstack-transport-cancel request)))
      (should (= calls 1)))))

(ert-deftest openstack-transport-cancel-accepts-a-process ()
  "The cancellation contract also accepts a custom fetcher's process."
  (let ((process (make-process :name "openstack-transport-test"
                               :command '("cat")
                               :noquery t)))
    (unwind-protect
        (progn
          (should (process-live-p process))
          (should (null (openstack-transport-cancel process)))
          (should-not (process-live-p process))
          ;; Cancelling the dead process again is harmless.
          (should (null (openstack-transport-cancel process))))
      (when (process-live-p process)
        (delete-process process)))))

(ert-deftest openstack-transport-cancel-ignores-idle-values ()
  "Nil and other non-handles cancel to nil."
  (should (null (openstack-transport-cancel nil)))
  (should (null (openstack-transport-cancel t)))
  (should (null (openstack-transport-cancel :handle))))

(ert-deftest openstack-transport-claim-cancels-the-timer ()
  "The first claim completes a request and cancels its timeout timer.
A later claim loses, so no adapter runs a second callback."
  (let ((request (openstack-transport--make-request
                  :timer (run-at-time 100 nil #'ignore))))
    (should (openstack-transport--claim request))
    (should (openstack-transport-request-done request))
    (should (null (openstack-transport-request-timer request)))
    (should-not (openstack-transport--claim request))))

(provide 'openstack-transport-test)
;;; openstack-transport-test.el ends here
