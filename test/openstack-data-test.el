;;; openstack-data-test.el --- Tests for openstack-data -*- lexical-binding: t; -*-

;; Copyright (C) 2026  Daniel Nagy

;; SPDX-License-Identifier: AGPL-3.0-or-later

;; This file is free software: you can redistribute it and/or modify
;; it under the terms of the GNU Affero General Public License as
;; published by the Free Software Foundation, either version 3 of the
;; License, or (at your option) any later version.
;;
;; This file is distributed in the hope that it will be useful, but
;; WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
;; Affero General Public License for more details.
;;
;; You should have received a copy of the GNU Affero General Public
;; License along with this file.  If not, see
;; <https://www.gnu.org/licenses/>.

;;; Commentary:

;; The data layer is the surface that other packages consume, so the
;; tests call it without a buffer, without a mode and without a real
;; cloud.  Every client call is mocked at the CLI layer.

;;; Code:

(require 'ert)
(require 'openstack-test-helper)
(require 'cl-lib)
(require 'openstack-api)
(require 'openstack-data)
(require 'openstack-resources)

;;; Helpers

(defun openstack-data-test--row (&rest pairs)
  "Return a hash table holding PAIRS as string keys and values."
  (let ((row (make-hash-table :test 'equal)))
    (while pairs
      (puthash (car pairs) (cadr pairs) row)
      (setq pairs (cddr pairs)))
    row))

;;; Data entry points

(ert-deftest openstack-data-show-runs-the-client-command ()
  "The show call runs the client command of the definition.
The type string serves as the command, unless the definition names
one of its own, and a command of two words runs as two arguments."
  (let ((seen nil))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (args) (setq seen args) :data)))
      (should (eq (openstack-resource-show "server" "srv-1") :data))
      (should (equal seen '("server" "show" "srv-1")))
      (let ((openstack-resource-definitions
             '(("fake" :type "fake" :cli "fake-client"))))
        (openstack-resource-show "fake" "res-1")
        (should (equal seen '("fake-client" "show" "res-1"))))
      (let ((openstack-resource-definitions
             '(("fake" :type "fake" :cli "security group"))))
        (should (eq (openstack-resource-show "fake" "res-1") :data))
        (should (equal seen '("security" "group" "show" "res-1")))))))

(ert-deftest openstack-data-async-calls-pass-the-arguments ()
  "The async show and list calls pass the arguments and both callbacks."
  (let ((seen nil)
        (success nil)
        (failure nil)
        (openstack-container-list-arguments '("--long")))
    (cl-letf (((symbol-function 'openstack-cli-async-request)
               (cl-function (lambda (args &key success-fn error-fn)
                              (setq seen args
                                    success success-fn
                                    failure error-fn)
                              :process))))
      (should (eq (openstack-resource-show-async
                   "server" "srv-1"
                   (lambda (_data) nil) (lambda (_err) nil))
                  :process))
      (should (equal seen '("server" "show" "srv-1")))
      (should (functionp success))
      (should (functionp failure))
      (should (eq (openstack-resource-list-async
                   "container"
                   (lambda (_data) nil) (lambda (_err) nil)
                   '("--all"))
                  :process))
      (should (equal seen '("container" "list" "--long" "--all")))
      (should (functionp success))
      (should (functionp failure)))))

(ert-deftest openstack-data-console-log-runs-text-command ()
  "The console log fetch runs `console log show' as plain text."
  (let ((seen nil))
    (cl-letf (((symbol-function 'openstack-cli-request-text)
               (lambda (args)
                 (setq seen args)
                 "line one\nline two\n")))
      (should (equal (openstack-resource-console-log "srv-1")
                     "line one\nline two\n"))
      (should (equal seen '("console" "log" "show" "srv-1"))))))

(ert-deftest openstack-data-console-log-async-uses-the-text-path ()
  "The async console log fetch asks the CLI for text."
  (let ((seen nil)
        (text-seen nil)
        (success-seen nil))
    (cl-letf (((symbol-function 'openstack-cli-async-request)
               (cl-function (lambda (args &key success-fn error-fn text)
                              (ignore error-fn)
                              (setq seen args
                                    text-seen text
                                    success-seen success-fn)
                              :handle))))
      (should (eq (openstack-resource-console-log-async
                   "srv-1"
                   (lambda (_text) nil)
                   (lambda (_err) nil))
                  :handle))
      (should (equal seen '("console" "log" "show" "srv-1")))
      (should text-seen)
      (should (functionp success-seen)))))

(ert-deftest openstack-data-list-uses-definition-arguments ()
  "The list call appends the defcustom arguments and the extra ones.
A user customization of `openstack-TYPE-list-arguments' wins, and
EXTRA follows it."
  (let ((seen nil)
        (openstack-container-list-arguments '("--long")))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (args) (setq seen args) '((:row)))))
      (should (equal (openstack-resource-list "container") '((:row))))
      (should (equal seen '("container" "list" "--long")))
      (openstack-resource-list "container" '("--prefix" "p"))
      (should (equal seen '("container" "list" "--long" "--prefix" "p")))
      (let ((openstack-container-list-arguments nil))
        (openstack-resource-list "container")
        (should (equal seen '("container" "list")))))))

(ert-deftest openstack-data-cancel-kills-a-live-process ()
  "Cancelling a live process deletes it and signals nothing."
  (let ((process (make-process :name "openstack-data-test"
                               :command '("cat")
                               :noquery t)))
    (unwind-protect
        (progn
          (should (process-live-p process))
          (openstack-resource-cancel process)
          (should-not (process-live-p process)))
      (when (process-live-p process) (delete-process process)))
    (should-not (openstack-resource-cancel nil))))

(ert-deftest openstack-data-cancel-uses-the-transport-contract ()
  "Cancelling a transport request handle marks it done."
  (let ((cancelled nil))
    (let ((request
           (openstack-transport--make-request
            :cancel (lambda (_request) (setq cancelled t)))))
      (should (null (openstack-resource-cancel request)))
      (should cancelled)
      (should (openstack-transport-request-done request)))))

(ert-deftest openstack-data-read-path-honors-definition ()
  "The list cache asks the client with the definition of the type.
A type whose client command differs from the type name, and whose
definition carries list arguments, keeps both."
  (let ((openstack-resource-definitions
         '(("fake" :type "fake" :cli "fake-client"
                    :list-arguments ("--long"))))
        (openstack-resource--list-cache nil)
        (seen nil))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (args) (setq seen args) nil)))
      (openstack-resource-list-cached "fake")
      (should (equal seen '("fake-client" "list" "--long"))))))

;;; Cache

(defun openstack-data-test--rows (count)
  "Return COUNT list rows, each with a distinct ID and an ACTIVE status."
  (cl-loop for number below count
           collect (let ((row (make-hash-table :test #'equal)))
                     (puthash "ID" (format "id-%d" number) row)
                     (puthash "Status" "ACTIVE" row)
                     row)))

(ert-deftest openstack-data-equal-handles-a-big-list ()
  "Two answers of 2000 rows compare, and a change is found.
The comparison walks the list with a loop; a cdr recursion exhausts
`max-lisp-eval-depth' on a table of this size."
  (let ((old (openstack-data-test--rows 2000))
        (new (openstack-data-test--rows 2000)))
    (should (openstack--data-equal-p old new))
    (puthash "Status" "ERROR" (car (last new)))
    (should-not (openstack--data-equal-p old new))))

(ert-deftest openstack-resource-list-cached-normalizes-a-single-object ()
  "A one-row list that the client prints as an object reaches the cache."
  (let ((openstack-resource--list-cache nil)
        (row (make-hash-table :test #'equal)))
    (puthash "ID" "srv-1" row)
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (_args) row)))
      (should (equal (openstack-resource-list-cached "server")
                     (list row)))
      ;; The cached entry reads back as the same one-row list.
      (should (equal (openstack-resource-cached-rows "server")
                     (list row))))))

(ert-deftest openstack-resource-list-cached-fetches-once ()
  "A fresh entry comes back without a client call, FORCE refetches."
  (let ((openstack-resource--list-cache nil)
        (calls nil))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (args) (push args calls) '(:row))))
      (should (equal (openstack-resource-list-cached "server") '(:row)))
      (should (equal (openstack-resource-list-cached "server") '(:row)))
      (should (equal calls '(("server" "list"))))
      (should (equal (openstack-resource-list-cached "server" t) '(:row)))
      (should (equal calls '(("server" "list") ("server" "list")))))))

(ert-deftest openstack-resource-list-cached-expires ()
  "An entry older than the TTL triggers a new client call."
  (let ((openstack-resource--list-cache nil)
        (openstack-resource-cache-ttl 0)
        (calls 0))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (_args) (incf calls) '(:row))))
      (openstack-resource-list-cached "server")
      (openstack-resource-list-cached "server")
      (should (= calls 2)))))

(ert-deftest openstack-resource-list-cached-keeps-forever ()
  "A nil TTL keeps an entry even when the clock moves on."
  (let ((openstack-resource--list-cache nil)
        (openstack-resource-cache-ttl nil)
        (calls 0))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (_args) (incf calls) '(:row))))
      (openstack-resource-list-cached "server")
      (cl-letf (((symbol-function 'float-time) (lambda () 1e9)))
        (openstack-resource-list-cached "server"))
      (should (= calls 1)))))

(ert-deftest openstack-resource-cached-rows-never-call ()
  "The cache reader returns an entry without a client call."
  (let ((openstack-resource--list-cache nil)
        (called nil))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (_args) (setq called t) nil)))
      (should (null (openstack-resource-cached-rows "server")))
      (should-not called))))

(ert-deftest openstack-resource-show-cached-fetches-once ()
  "The show cache answers from memory and invalidates one entry."
  (let ((openstack-resource--show-cache nil)
        (calls nil))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (args) (push args calls) :data)))
      (should (eq (openstack-resource-show-cached "server" "srv-1") :data))
      (should (eq (openstack-resource-show-cached "server" "srv-1") :data))
      (should (equal calls '(("server" "show" "srv-1"))))
      (openstack-resource-invalidate "server" "srv-1")
      (openstack-resource-show-cached "server" "srv-1")
      (should (equal calls '(("server" "show" "srv-1")
                             ("server" "show" "srv-1")))))))

(ert-deftest openstack-resource-cache-separates-contexts ()
  "Cache keys include the cloud context of the environment."
  (let ((openstack-resource--list-cache nil)
        (openstack-resource--show-cache nil)
        (openstack-program "openstack")
        (calls nil)
        (answers (list '(:one) :show-one '(:two) :show-two)))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (args)
                 (push args calls)
                 (pop answers))))
      (let ((process-environment '("OS_AUTH_URL=https://one.example")))
        (should (equal (openstack-resource-list-cached "server") '(:one)))
        (should (eq (openstack-resource-show-cached "server" "srv-1")
                    :show-one)))
      (let ((process-environment '("OS_AUTH_URL=https://two.example")))
        (should (equal (openstack-resource-list-cached "server") '(:two)))
        (should (eq (openstack-resource-show-cached "server" "srv-1")
                    :show-two)))
      ;; Returning to the first context reads its cached answers.
      (let ((process-environment '("OS_AUTH_URL=https://one.example")))
        (should (equal (openstack-resource-list-cached "server") '(:one)))
        (should (eq (openstack-resource-show-cached "server" "srv-1")
                    :show-one)))
      (should (= (length calls) 4)))))

(ert-deftest openstack-resource-cache-separates-token-contexts ()
  "Two token-only sessions with the same auth URL do not share entries."
  (let ((openstack-resource--show-cache nil)
        (openstack-resource--show-requests nil)
        (openstack-program "openstack")
        (calls 0))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (_args)
                 (cl-incf calls)
                 :data)))
      (let ((process-environment
             '("OS_AUTH_URL=https://identity.example"
               "OS_TOKEN=token-a")))
        (should (eq (openstack-resource-show-cached "server" "srv-token")
                    :data)))
      (let ((process-environment
             '("OS_AUTH_URL=https://identity.example"
               "OS_TOKEN=token-b")))
        (should (eq (openstack-resource-show-cached "server" "srv-token")
                    :data)))
      (should (= calls 2)))))

(ert-deftest openstack-resource-show-cache-keys-the-parent ()
  "A resource shown through a parent caches one entry per parent."
  (let ((openstack-resource--show-cache nil)
        (calls nil))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (args) (push args calls) :data)))
      (should (eq (openstack-resource-show-cached
                   "member" "m-1" nil "p-1")
                  :data))
      (should (eq (openstack-resource-show-cached
                   "member" "m-1" nil "p-1")
                  :data))
      (should (= (length calls) 1))
      (should (member '("loadbalancer" "member" "show" "p-1" "m-1")
                      calls))
      (should (eq (openstack-resource-show-cached
                   "member" "m-1" nil "p-2")
                  :data))
      (should (= (length calls) 2))
      (should (member '("loadbalancer" "member" "show" "p-2" "m-1")
                      calls)))))

(ert-deftest openstack-resource-show-cache-keeps-stable-fields ()
  "Stable fields survive expiry and fill missing fields of a new answer."
  (let* ((openstack-resource--show-cache nil)
         (openstack-resource-cache-ttl 0)
         (calls 0)
         (answers
          (list
           (openstack-data-test--row
            "id" "proj-1" "domain_id" "default" "is_domain" t
            "name" "old" "enabled" t)
           (openstack-data-test--row "name" "new"))))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (_args)
                 (cl-incf calls)
                 (pop answers))))
      (should (equal (openstack-resource-field
                      (openstack-resource-show-cached "project" "proj-1")
                      "name")
                     "old"))
      (let ((fresh (openstack-resource-show-cached "project" "proj-1")))
        (should (= calls 2))
        (should (equal (openstack-resource-field fresh "name") "new"))
        ;; The old mutable value is not kept after expiry.
        (should (null (openstack-resource-field fresh "enabled")))
        ;; The immutable fields come back from the stable cache.
        (should (equal (openstack-resource-field fresh "domain_id") "default"))
        (should (eq (openstack-resource-field fresh "is_domain") t)))
      (let* ((key (openstack-resource--show-key "project" "proj-1" nil))
             (entry (assoc key openstack-resource--show-cache))
             (stable (nth 3 entry)))
        (should (equal (gethash "domain_id" stable) "default"))
        (should (null (gethash "name" stable)))))))

(ert-deftest openstack-resource-show-expiry-equal-answer-is-silent ()
  "An expired fetch with equal content runs no change hook."
  (let* ((openstack-resource--show-cache nil)
         (openstack-resource--show-requests nil)
         (openstack-resource-cache-ttl 0)
         (events nil)
         (openstack-resource-change-functions
          (list (lambda (event) (push event events)))))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (_args)
                 (openstack-data-test--row
                  "id" "proj-1" "domain_id" "default"
                  "name" "demo"))))
      (openstack-resource-show-cached "project" "proj-1")
      (should (= (length events) 1))
      (setq events nil)
      (openstack-resource-show-cached "project" "proj-1")
      (should (null events)))))

(ert-deftest openstack-resource-show-async-fills-the-show-cache ()
  "A successful async show updates the cache."
  (let* ((openstack-resource--show-cache nil)
         (data (openstack-data-test--row "id" "proj-1"
                                         "name" "demo"))
         (success nil))
    (cl-letf (((symbol-function 'openstack-cli-async-request)
               (cl-function
                (lambda (_args &key success-fn error-fn)
                  (ignore error-fn)
                  (setq success success-fn)
                  :handle))))
      (should (eq (openstack-resource-show-async
                   "project" "proj-1" #'ignore #'ignore)
                  :handle))
      (funcall success data))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (_args) (error "The cache must answer"))))
      (should (eq (openstack-resource-show-cached "project" "proj-1")
                  data)))))

(ert-deftest openstack-resource-show-async-latest-fetch-wins ()
  "An older async answer does not overwrite a newer cache entry."
  (let ((openstack-resource--show-cache nil)
        (openstack-resource--show-requests nil)
        (openstack-resource--show-sequence 0)
        (successes nil)
        (newer (openstack-data-test--row "id" "p-1" "name" "newer"))
        (older (openstack-data-test--row "id" "p-1" "name" "older")))
    (cl-letf (((symbol-function 'openstack-cli-async-request)
               (cl-function
                (lambda (_args &key success-fn error-fn)
                  (ignore error-fn)
                  (push success-fn successes)
                  :handle))))
      (openstack-resource-show-async "project" "p-1" #'ignore #'ignore)
      (openstack-resource-show-async "project" "p-1" #'ignore #'ignore))
    (funcall (car successes) newer)
    (funcall (cadr successes) older)
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (_args) (error "The cache must answer"))))
      (let ((cached (openstack-resource-show-cached "project" "p-1")))
        (should (eq cached newer))
        (should (equal (openstack-resource-field cached "name") "newer"))))))

(ert-deftest openstack-resource-invalidate-clears-cache-before-hook ()
  "An invalidation hook sees the entry gone and can repopulate the cache."
  (let* ((openstack-resource--show-cache nil)
         (openstack-resource--show-requests nil)
         (calls 0)
         (repopulated nil)
         (openstack-resource-change-functions
          (list (lambda (event)
                  (when (eq (plist-get event :event) 'invalidated)
                    (setq repopulated
                          (openstack-resource-show-cached "server" "srv-1")))))))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (_args)
                 (cl-incf calls)
                 (if (= calls 1) :old :new))))
      (should (eq (openstack-resource-show-cached "server" "srv-1") :old))
      (openstack-resource-invalidate "server" "srv-1")
      (should (eq repopulated :new))
      (should (eq (openstack-resource-show-cached "server" "srv-1") :new))
      (should (= calls 2)))))

(ert-deftest openstack-resource-invalidate-clears-by-scope ()
  "List, show and whole-cache invalidation stay apart."
  (let ((openstack-resource--list-cache nil)
        (openstack-resource--show-cache nil)
        (calls nil))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (args) (push args calls) :data)))
      (openstack-resource-list-cached "server")
      (openstack-resource-show-cached "server" "srv-1")
      (should (= (length calls) 2))
      ;; A list invalidation keeps the show entry.
      (openstack-resource-invalidate "server")
      (should (null (openstack-resource-cached-rows "server")))
      (openstack-resource-show-cached "server" "srv-1")
      (should (= (length calls) 2))
      ;; A full invalidation drops both.
      (openstack-resource-invalidate)
      (openstack-resource-list-cached "server")
      (openstack-resource-show-cached "server" "srv-1")
      (should (= (length calls) 4)))))

(ert-deftest openstack-resource-fields-read-the-defcustom ()
  "The field orders come from the generated defcustoms when bound."
  (should (equal (openstack-resource-fields "server")
                 openstack-server-fields))
  (let ((openstack-server-fields '("name")))
    (should (equal (openstack-resource-fields "server") '("name"))))
  (should-error (openstack-resource-fields "nope")
                :type 'openstack-resource-error)
  (should (equal (openstack-resource-list-fields "server")
                 openstack-server-list-fields))
  (let ((openstack-server-list-fields '("ID")))
    (should (equal (openstack-resource-list-fields "server") '("ID"))))
  (should-error (openstack-resource-list-fields "nope")
                :type 'openstack-resource-error))

(ert-deftest openstack-resource-change-hook-runs ()
  "A changed answer runs the hook, an equal one stays silent."
  (let* ((openstack-resource--list-cache nil)
         (answer '(:row))
         (events nil)
         (openstack-resource-change-functions
          (list (lambda (event) (push event events)))))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (_args) answer)))
      (openstack-resource-list-cached "server")
      (should (= (length events) 1))
      (should (equal (plist-get (car events) :type) "server"))
      (should (eq (plist-get (car events) :kind) 'list))
      (should (eq (plist-get (car events) :event) 'fetched))
      (should (equal (plist-get (car events) :new) '(:row)))
      ;; An equal answer signals nothing.
      (setq events nil)
      (openstack-resource-list-cached "server" t)
      (should (null events))
      ;; A different answer signals once.
      (setq answer '(:other))
      (openstack-resource-list-cached "server" t)
      (should (= (length events) 1))
      (should (equal (plist-get (car events) :old) '(:row)))
      ;; Invalidation reports the value that goes away.
      (setq events nil)
      (openstack-resource-invalidate "server")
      (should (= (length events) 1))
      (should (eq (plist-get (car events) :event) 'invalidated))
      (should (equal (plist-get (car events) :old) '(:other)))
      (should (null (plist-get (car events) :new))))))

(ert-deftest openstack-resource-change-hook-reports-show ()
  "A show fetch reports its type and ID."
  (let* ((openstack-resource--show-cache nil)
         (events nil)
         (openstack-resource-change-functions
          (list (lambda (event) (push event events)))))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (_args) :data)))
      (openstack-resource-show-cached "server" "srv-1")
      (should (= (length events) 1))
      (should (equal (plist-get (car events) :id) "srv-1"))
      (should (eq (plist-get (car events) :kind) 'show))
      (should (eq (plist-get (car events) :new) :data)))))

;;; Field access

(ert-deftest openstack-data-field-ignores-case ()
  "A field reads under any key case, absent or non-table data is nil."
  (let ((row (openstack-data-test--row "ID" "id-1" "Name" "web-1"
                                       "Status" "ACTIVE")))
    (should (equal (openstack-resource-field row "id") "id-1"))
    (should (equal (openstack-resource-field row "name") "web-1"))
    (should (equal (openstack-resource-field row "STATUS") "ACTIVE"))
    (should (null (openstack-resource-field row "flavor")))
    (should (null (openstack-resource-field "not a table" "id")))
    (should (null (openstack-resource-field nil "id")))))

(ert-deftest openstack-data-id-and-name ()
  "The accessors read the id and the name of a show hash table."
  (let ((data (openstack-data-test--row "id" "srv-1" "name" "web-1")))
    (should (equal (openstack-resource-id data) "srv-1"))
    (should (equal (openstack-resource-name data) "web-1")))
  (let ((row (openstack-data-test--row "ID" "id-1" "Name" "web-1")))
    (should (equal (openstack-resource-id row) "id-1"))
    (should (equal (openstack-resource-name row) "web-1"))))

(ert-deftest openstack-data-row-id-reads-any-case ()
  "The row identifier accepts title case and lower case keys."
  (let ((row (openstack-data-test--row "id" "lower-1" "name" "lower-name")))
    (should (equal (openstack-resource-row-id row) "lower-1"))
    (should (equal (openstack-resource-name row) "lower-name")))
  (should (null (openstack-resource-row-id "not a row"))))

(ert-deftest openstack-data-row-id-falls-back-to-name ()
  "A row without an ID field takes its name as the identifier.
A Swift container has a name and no UUID."
  (should (equal (openstack-resource-row-id
                  (openstack-data-test--row "Name" "logs"))
                 "logs"))
  (should (null (openstack-resource-row-id
                 (openstack-data-test--row "Name" "")))))

(ert-deftest openstack-data-cached-lookups ()
  "Cached lookups read rows and never run the client."
  (let ((openstack-resource--list-cache
         (list (cons (openstack-resource--list-key "server")
                     (cons 0 (list (openstack-data-test--row
                                    "ID" "srv-1" "Name" "web-1")
                                   (openstack-data-test--row
                                    "ID" "srv-2" "Name" ""))))
               (cons (openstack-resource--list-key "network")
                     (cons 0 (list (openstack-data-test--row
                                    "ID" "net-1" "Name" "provider")))))))
    (cl-letf (((symbol-function 'openstack-cli-request)
               (lambda (_args) (error "The client must not run"))))
      (should (equal (openstack-resource-cached-type "srv-1") "server"))
      (should (equal (openstack-resource-cached-type "net-1") "network"))
      (should (null (openstack-resource-cached-type "nope")))
      (should (equal (openstack-resource-cached-name "srv-1") "web-1"))
      (should (null (openstack-resource-cached-name "srv-2")))
      (should (equal (openstack-resource-cached-ids "server")
                     '("srv-1" "srv-2")))
      (should (equal (openstack-resource-cached-ids)
                     '("srv-1" "srv-2" "net-1"))))))

(ert-deftest openstack-data-cached-references ()
  "A cached row that mentions the ID in a field references it."
  (let* ((server (openstack-data-test--row "ID" "srv-1" "Name" "web-1"
                                           "Image ID" "img-1"))
         (image (openstack-data-test--row "ID" "img-1" "Name" "ubuntu"))
         (openstack-resource--list-cache
          (list (cons (openstack-resource--list-key "server")
                      (cons 0 (list server)))
                (cons (openstack-resource--list-key "image")
                      (cons 0 (list image))))))
    (should (equal (openstack-resource-cached-references "img-1")
                   (list (list :type "server"
                               :id "srv-1"
                               :name "web-1"))))
    (should (null (openstack-resource-cached-references "srv-1")))
    (should (null (openstack-resource-cached-references "nope")))))

;;; Conditions

(ert-deftest openstack-data-unknown-type-signals ()
  "An unknown type signals the documented condition."
  (should-error (openstack-resource-show "nope" "res-1")
                :type 'openstack-resource-error)
  (should-error (openstack-resource-list "nope")
                :type 'openstack-resource-error)
  (should-error (openstack-resource-arguments "nope")
                :type 'openstack-resource-error)
  ;; The subtype stays catchable as the package-wide parent.
  (should-error (openstack-resource-show "nope" "res-1")
                :type 'openstack-error))

(ert-deftest openstack-error-children-derive-from-the-parent ()
  "Every condition of the package derives from `openstack-error'."
  (dolist (child '(openstack-resource-error
                   openstack-cli-error openstack-cli-timeout
                   openstack-api-error openstack-api-timeout))
    (should (memq 'openstack-error (get child 'error-conditions)))))

(ert-deftest openstack-data-transport-error-passes-through ()
  "A client failure reaches the caller as its own condition."
  (cl-letf (((symbol-function 'openstack-cli-request)
             (lambda (_args)
               (signal 'openstack-cli-error (list :reason 'failed)))))
    (should-error (openstack-resource-show "server" "srv-1")
                  :type 'openstack-cli-error)
    (should-error (openstack-resource-show "server" "srv-1")
                  :type 'openstack-error)))

(ert-deftest openstack-data-loads-without-the-modes ()
  "The data layer names no mode or link library.
A consumer loads the data entry points alone and pays nothing for
buffers, faces or keymaps."
  (let ((source (with-temp-buffer
                  (insert-file-contents
                   (openstack-test--source "openstack-data.el"))
                  (buffer-string))))
    (dolist (library '("openstack-mode" "openstack-links"
                       "openstack-resources"))
      (should-not (string-match-p
                   (format "^(require '%s)$" (regexp-quote library))
                   source)))))

;;; Parent relations

(ert-deftest openstack-data-parent-spec ()
  "The registry keeps the parent spec of every definition."
  (should (equal (openstack-resource-parent-type "server") "project"))
  (should (equal (openstack-resource-parent-field "server")
                 '("project_id")))
  (should (equal (openstack-resource-parent-arguments "server" "proj-1")
                 '("--project" "proj-1")))
  ;; A field list tries every name, so a client that renames the owner
  ;; field keeps working.
  (should (equal (openstack-resource-parent-field "volume")
                 '("os-vol-tenant-attr:tenant_id" "project_id" "tenant_id")))
  (should (equal (openstack-resource-parent-type "network") "project"))
  (should (equal (openstack-resource-parent-type "image") "project"))
  ;; A resource without a single parent leaves the spec out.
  (should (null (openstack-resource-parent "project")))
  (should (null (openstack-resource-parent "container")))
  (should (null (openstack-resource-parent-field "container")))
  (should-error (openstack-resource-parent "unknown")
                :type 'openstack-resource-error))

(ert-deftest openstack-data-parent-positional-argument ()
  "A bare `:id' becomes a positional argument of the list command."
  (let ((openstack-resource-definitions
         (cons '("object" :type "object"
                          :parent (:type "container"
                                   :field "container"
                                   :arguments (:id)))
               openstack-resource-definitions)))
    (should (equal (openstack-resource-parent-arguments "object" "logs")
                   '("logs")))))

(ert-deftest openstack-data-show-arguments-default-to-id ()
  "A definition without `:show-arguments' shows the bare ID."
  (should (equal (openstack-resource-show-arguments "server" "srv-1")
                 '("srv-1"))))

(ert-deftest openstack-data-show-arguments-fill-the-parent ()
  "The template keeps its order and takes the parent ID."
  (let ((openstack-resource-definitions
         (cons '("fake-member" :type "fake-member"
                               :cli "fake member"
                               :show-arguments (:parent :id))
               openstack-resource-definitions)))
    (should (equal (openstack-resource-show-arguments
                    "fake-member" "m-1" "p-1")
                   '("p-1" "m-1")))
    ;; The template needs the parent, so it signals without one.
    (should-error (openstack-resource-show-arguments "fake-member" "m-1")
                  :type 'user-error)))

(ert-deftest openstack-data-show-async-passes-the-parent ()
  "The async show call fills the parent slot of the template."
  (let ((seen nil)
        (openstack-resource-definitions
         (cons '("fake-member" :type "fake-member"
                               :cli "fake member"
                               :show-arguments (:parent :id))
               openstack-resource-definitions)))
    (cl-letf (((symbol-function 'openstack-cli-async-request)
               (cl-function (lambda (args &key _success-fn _error-fn)
                              (setq seen args)
                              :handle))))
      (should (eq (openstack-resource-show-async
                   "fake-member" "m-1" #'ignore #'ignore "p-1")
                  :handle))
      (should (equal seen '("fake" "member" "show" "p-1" "m-1"))))))

(ert-deftest openstack-data-parent-id ()
  "Read the parent ID from the show data, without regard to key case."
  (should (equal (openstack-resource-parent-id
                  "server" (openstack-data-test--row "PROJECT_ID" "p-2"))
                 "p-2"))
  ;; A missing first field falls through to the next one.
  (should (equal (openstack-resource-parent-id
                  "volume" (openstack-data-test--row "project_id" "p-3"))
                 "p-3"))
  (should (null (openstack-resource-parent-id "server" nil)))
  (should (null (openstack-resource-parent-id
                 "server" (openstack-data-test--row "id" "srv-1"))))
  ;; A field that holds a list of IDs answers its first element.
  (should (equal (openstack-resource-parent-id
                  "listener"
                  (openstack-data-test--row "loadbalancers"
                                            '("lb-1" "lb-2")))
                 "lb-1")))

(provide 'openstack-data-test)
;;; openstack-data-test.el ends here
