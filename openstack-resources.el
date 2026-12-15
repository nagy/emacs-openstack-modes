;;; openstack-resources.el --- OpenStack resource types -*- lexical-binding: t; -*-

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

;; The resource types this package displays, one
;; `openstack-define-resource' form each.  The macro in
;; openstack-mode.el writes the show mode, the list mode, their
;; display commands, fetchers, renderers and defcustoms from the form,
;; and registers the type for the ID prompts, the Org links and the
;; xref backend.
;;
;; The order of the forms is the order of `openstack-resource-types':
;; `openstack-resource-cached-type' and the type prompt walk it, so a
;; frequently used resource belongs near the top.
;;
;; A resource form carries:
;;
;;   :noun           plural name for the buffer name and the mode line
;;   :id-prefix      leading dashboard URL segments (default: the type);
;;                   nil means core Horizon has no page for the type
;;   :url-suffix     trailing dashboard URL segments (default: none)
;;   :fields         fields the show mode renders first
;;   :stable-fields  show fields that are immutable in the API
;;   :list-fields    columns the list mode shows first
;;   :list-arguments extra client arguments of `RESOURCE list'
;;   :parent         parent spec of the resource: the type that owns
;;                   it, the show fields that hold its ID and the
;;                   list arguments that filter by it
;;
;; The `:parent' spec drives `openstack-go-to-parent': the resource
;; buffer climbs to its own list, filtered by the parent, and the
;; next climb opens the parent itself.
;;
;; openstack-mode.el ends with an autoloaded `require' of this file, so
;; an installed package loads the resource types, and fills the
;; registries, at startup.

;;; Code:

(require 'openstack-mode)

;;; Servers

;; Core Horizon serves the server detail view at
;; `project/instances/ID'.

(openstack-define-resource "server"
  :noun "servers"
  :id-prefix "project/instances"
  :fields '("name" "status" "host_status" "vm_state"
            "OS-EXT-AZ:availability_zone" "project_id"
            "flavor" "addresses" "image"
            "created_at" "updated_at")
  :stable-fields '("id" "project_id" "tenant_id" "user_id" "created")
  :parent '(:type "project" :field "project_id"
            :arguments ("--project" :id))
  :list-fields '("ID" "Name" "Status" "Host" "Task State"
                 "Networks" "Image Name" "Flavor"))

;;; Volumes

;; Core Horizon serves the volume detail view at `project/volumes/ID'.

(openstack-define-resource "volume"
  :noun "volumes"
  :id-prefix "project/volumes"
  :fields '("name" "status" "size" "volume_type" "bootable"
            "attachments" "availability_zone"
            "created_at" "updated_at")
  :stable-fields '("id" "project_id" "os-vol-tenant-attr:tenant_id"
                   "tenant_id" "user_id" "created_at"
                   "source_volid" "snapshot_id")
  :parent '(:type "project"
            :field ("os-vol-tenant-attr:tenant_id" "project_id" "tenant_id")
            :arguments ("--project" :id))
  :list-fields '("ID" "Name" "Status" "Size" "Volume Type"
                 "Attached to"))

;;; Images

;; Core Horizon serves the image detail view at `project/images/ID'.

(openstack-define-resource "image"
  :noun "images"
  :id-prefix "project/images"
  :fields '("name" "status" "visibility" "disk_format" "container_format"
            "size" "owner" "tags" "created_at" "updated_at")
  :stable-fields '("id" "created_at" "disk_format" "container_format")
  :value-formatters '(("size" . openstack--format-size)
                      ("virtual_size" . openstack--format-size))
  :parent '(:type "project" :field "owner"
            :arguments ("--project" :id))
  :list-prefix-arguments '("--all")
  :list-fields '("ID" "Name" "Status" "Disk Format" "Container Format"
                 "Size"))

;;; Networks

(openstack-define-resource "network"
  :noun "networks"
  :id-prefix "project/networks"
  :url-suffix "/detail"
  :fields '("name" "status" "admin_state_up" "shared" "router:external"
            "subnets" "project_id"
            "provider:network_type" "provider:physical_network"
            "provider:segmentation_id" "mtu"
            "created_at" "updated_at")
  :stable-fields '("id" "project_id" "tenant_id" "created_at"
                   "provider:network_type" "provider:physical_network")
  :parent '(:type "project" :field ("project_id" "tenant_id")
            :arguments ("--project" :id))
  :list-fields '("ID" "Name" "Status" "Subnets" "Shared"
                 "Router External"))

;;; Domains

;; A domain is the top-level container of the Identity service.  Core
;; Horizon has no per-domain detail page, so the type has no dashboard
;; URL.  A project names its domain in `domain_id' and a top-level
;; project repeats the same ID in `parent_id'; the project reference
;; resolver tells that parent from a nested project's parent ID.

(defun openstack--project-parent-reference-type (field value data)
  "Return the reference type override for project FIELD with VALUE.
DATA is the project show data.  `parent_id' names the domain when it
equals `domain_id'; any other parent is the project that
`openstack-reference-fields' names.  Return nil for no override."
  (when (and (string-equal-ignore-case
              (string-replace " " "_" field) "parent_id")
             (let ((domain (and (hash-table-p data)
                                (openstack-resource-field data "domain_id"))))
               (and (stringp domain)
                    (stringp value)
                    (equal value domain))))
    "domain"))

(openstack-define-resource "domain"
  :noun "domains"
  :id-prefix nil
  :fields '("name" "enabled" "description" "options")
  :stable-fields '("id")
  :list-fields '("ID" "Name" "Enabled" "Description"))

;;; Projects

;; The Identity service serves a project under its own dashboard
;; panel, so the URL differs from the other resource types: the
;; project detail view lives at `identity/projects/ID/detail/'.  The
;; `parent_id' of a nested project holds a project ID, but the field
;; of a top-level project repeats its `domain_id', so the resolver
;; above links it to the domain in that case.

(openstack-define-resource "project"
  :noun "projects"
  :id-prefix "identity/projects"
  :url-suffix "/detail"
  :fields '("name" "enabled" "description" "domain_id" "parent_id"
            "is_domain" "tags" "options")
  :stable-fields '("id" "domain_id" "is_domain")
  :reference-resolver 'openstack--project-parent-reference-type
  :list-arguments '("--long")
  :list-fields '("ID" "Name" "Enabled" "Domain ID" "Description"))

;;; Containers

;; A Swift container has no UUID: its name acts as the resource ID, and
;; `openstack container list' reports that name in place of an ID.  The
;; extra "--long" makes the client report the byte and object counts.
;; The S3 API of Swift is a separate interface on the same service: its
;; access key and secret come from `ec2 credentials' of the Identity
;; service, which this package does not display.

;; Core Horizon serves a container at
;; `project/containers/container/NAME'.

(openstack-define-resource "container"
  :noun "containers"
  :id-prefix "project/containers/container"
  :fields '("container" "bytes_used" "object_count" "storage_policy"
            "read_acl" "write_acl" "account" "sync_to" "sync_key"
            "properties")
  :stable-fields '("container" "account")
  :list-fields '("Name" "Bytes" "Count")
  :list-arguments '("--long"))

;;; Subnets

;; A subnet belongs to a network, so its list takes `--network' and its
;; `network_id' field opens that network.  Horizon shows a subnet below
;; the network panel, at `project/networks/subnets/ID/detail'.

(openstack-define-resource "subnet"
  :noun "subnets"
  :id-prefix "project/networks/subnets"
  :url-suffix "/detail"
  :fields '("name" "network_id" "cidr" "gateway_ip" "ip_version"
            "enable_dhcp" "dns_nameservers" "subnetpool_id"
            "allocation_pools" "host_routes" "project_id"
            "created_at" "updated_at")
  :stable-fields '("id" "network_id" "project_id" "tenant_id"
                   "ip_version" "cidr" "created_at")
  :parent '(:type "network" :field "network_id"
            :arguments ("--network" :id))
  :list-fields '("ID" "Name" "Network" "Subnet"))

;;; Ports

;; A port belongs to a network and connects a device: its
;; `fixed_ips' name the subnets and its `device_owner' names the
;; service that holds it.  Horizon serves the port detail view below
;; the network panel, at `project/networks/ports/ID/detail'.

(openstack-define-resource "port"
  :noun "ports"
  :id-prefix "project/networks/ports"
  :url-suffix "/detail"
  :fields '("name" "status" "mac_address" "fixed_ips" "device_owner"
            "device_id" "network_id" "security_group_ids"
            "admin_state_up" "created_at" "updated_at")
  :stable-fields '("id" "network_id" "project_id" "tenant_id" "created_at")
  :parent '(:type "network" :field "network_id"
            :arguments ("--network" :id))
  :list-fields '("ID" "Name" "MAC Address" "Fixed IP Addresses" "Status"))

;;; Routers

;; A router belongs to a project and holds its gateway, its interfaces
;; and its extra routes as nested values.  Horizon serves the router
;; detail view at `project/routers/ID', without a trailing segment.

(openstack-define-resource "router"
  :noun "routers"
  :id-prefix "project/routers"
  :fields '("name" "status" "admin_state_up" "ha" "distributed"
            "external_gateway_info" "interfaces_info" "routes"
            "project_id" "created_at" "updated_at")
  :stable-fields '("id" "project_id" "tenant_id" "created_at")
  :parent '(:type "project" :field "project_id"
            :arguments ("--project" :id))
  :list-fields '("ID" "Name" "Status" "State" "Project"))

;;; Flavors

;; A flavor belongs to no project: it describes a size that a server
;; takes.  Horizon serves flavors in the admin panel only, and that
;; panel has no page per flavor, so the type has no dashboard URL.

(openstack-define-resource "flavor"
  :noun "flavors"
  :id-prefix nil
  :fields '("name" "vcpus" "ram" "disk" "ephemeral" "swap"
            "is_public" "rxtx_factor" "extra_specs" "description")
  :stable-fields '("id" "vcpus" "ram" "disk" "ephemeral" "swap"
                   "rxtx_factor")
  :list-fields '("ID" "Name" "RAM" "Disk" "Ephemeral" "VCPUs"
                 "Is Public"))

;;; Security groups

;; The client names this command in two words, so the type string takes
;; a hyphen and `:cli' names the command.  A security group belongs to
;; a project and lists its rules.  Horizon serves the detail view at
;; `project/security_groups/ID'.

(openstack-define-resource "security-group"
  :noun "security groups"
  :title "Security Group"
  :cli "security group"
  :id-prefix "project/security_groups"
  :fields '("name" "description" "rules" "project_id" "shared"
            "stateful" "tags" "created_at" "updated_at")
  :stable-fields '("id" "project_id" "tenant_id" "created_at")
  :parent '(:type "project" :field "project_id"
            :arguments ("--project" :id))
  :list-fields '("ID" "Name" "Description" "Project" "Tags" "Shared"))

;;; Load balancers

;; The Octavia client names its resources in several words, so every
;; form below sets `:cli'.  It also prints its list columns in lower
;; case with underscores, unlike every other client in this package,
;; so the `:list-fields' keep the snake case of the client and the
;; table header title-cases them (see `openstack-list--column-label').
;;
;; A load balancer owns its listeners and its pools.  Both hang
;; directly below it, because `openstack loadbalancer pool list'
;; filters by load balancer only and takes no `--listener'.
;;
;; Core Horizon has no Octavia panels; the load balancer UI lives in a
;; separate plugin.  None of these types has a core Horizon URL.

(openstack-define-resource "load-balancer"
  :noun "load balancers"
  :title "Load Balancer"
  :cli "loadbalancer"
  :id-prefix nil
  :fields '("name" "provisioning_status" "operating_status"
            "vip_address" "vip_network_id" "vip_subnet_id"
            "vip_port_id" "listeners" "pools" "provider"
            "flavor_id" "availability_zone" "admin_state_up"
            "description" "project_id" "tags"
            "created_at" "updated_at")
  :stable-fields '("id" "project_id" "vip_address" "vip_network_id"
                   "vip_subnet_id" "vip_port_id")
  :parent '(:type "project" :field "project_id"
            :arguments ("--project" :id))
  :list-fields '("id" "name" "provisioning_status"
                 "operating_status" "vip_address" "provider"
                 "project_id"))

;;; Listeners

;; A listener listens on one port of a load balancer and names its
;; default pool.  Its show data reports the owning load balancers as
;; a list of IDs, so `openstack-resource-parent-id' reads its first
;; element.

(openstack-define-resource "listener"
  :noun "listeners"
  :cli "loadbalancer listener"
  :id-prefix nil
  :fields '("name" "provisioning_status" "operating_status"
            "protocol" "protocol_port" "default_pool_id"
            "loadbalancers" "admin_state_up" "connection_limit"
            "sni_container_refs" "description" "project_id"
            "tags" "created_at" "updated_at")
  :stable-fields '("id" "project_id" "protocol" "protocol_port"
                   "loadbalancers")
  :parent '(:type "load-balancer" :field "loadbalancers"
            :arguments ("--loadbalancer" :id))
  :list-fields '("id" "name" "default_pool_id" "protocol"
                 "protocol_port" "admin_state_up" "project_id"))

;;; Pools

;; A pool names the load balancer that holds it, its members and its
;; health monitor.  Its `members' field lists the member IDs.

(openstack-define-resource "pool"
  :noun "pools"
  :cli "loadbalancer pool"
  :id-prefix nil
  :fields '("name" "provisioning_status" "operating_status"
            "lb_algorithm" "protocol" "members" "healthmonitor_id"
            "listeners" "loadbalancers" "session_persistence"
            "admin_state_up" "description" "project_id" "tags"
            "created_at" "updated_at")
  :stable-fields '("id" "project_id" "protocol" "loadbalancers")
  :parent '(:type "load-balancer" :field "loadbalancers"
            :arguments ("--loadbalancer" :id))
  :list-fields '("id" "name" "provisioning_status"
                 "lb_algorithm" "protocol" "admin_state_up"
                 "project_id"))

;;; Members

;; A member is the only resource of this package that the client
;; shows through its parent: `openstack loadbalancer member show'
;; takes the pool first and the member second, so `:show-arguments'
;; names both and the fetcher reads the pool from
;; `openstack--show-parent'.  Its list takes the pool as its only
;; positional argument.

(openstack-define-resource "member"
  :noun "members"
  :cli "loadbalancer member"
  :id-prefix nil
  :fields '("name" "provisioning_status" "operating_status"
            "address" "protocol_port" "weight" "subnet_id"
            "pools" "monitor_address" "monitor_port" "backup"
            "admin_state_up" "project_id" "tags"
            "created_at" "updated_at")
  :stable-fields '("id" "project_id" "subnet_id" "address"
                   "protocol_port" "pools")
  :show-arguments '(:parent :id)
  :parent '(:type "pool" :field "pools"
            :arguments (:id))
  :list-fields '("id" "name" "provisioning_status"
                 "operating_status" "address" "protocol_port"
                 "weight" "project_id"))

;;; Health monitors

;; A health monitor belongs to a pool, but `openstack loadbalancer
;; healthmonitor list' takes no filter at all, so the definition names
;; no parent: the table lists every monitor of the project and the
;; pool's `healthmonitor_id' field is the way down from the pool.

(openstack-define-resource "health-monitor"
  :noun "health monitors"
  :title "Health Monitor"
  :cli "loadbalancer healthmonitor"
  :id-prefix nil
  :fields '("name" "type" "provisioning_status" "operating_status"
            "delay" "timeout" "max_retries" "max_retries_down"
            "expected_codes" "http_method" "url_path"
            "http_version" "domain_name" "pools" "admin_state_up"
            "description" "project_id" "tags"
            "created_at" "updated_at")
  :stable-fields '("id" "project_id" "type" "pools")
  :list-fields '("id" "name" "type" "admin_state_up"
                 "project_id"))

(provide 'openstack-resources)
;;; openstack-resources.el ends here
