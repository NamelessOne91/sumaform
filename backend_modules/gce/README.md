# Google Compute Engine (GCE) specific configuration

## Overview

Base Module will create:

- A VPC network with two subnetworks
  - one private, that can only access other hosts in the network and outbound connections to the Internet, through Cloud NAT
  - one public, whose hosts get an external IP and accept SSH and HTTPS connections from an IP whitelist
- a second VPC network for the additional network, with one private subnetwork that only allows communications between hosts inside it and no outbound connections. GCE requires each network interface of an instance to be in a different VPC network
- firewall rules, a Cloud Router and Cloud NAT as appropriate
- one `bastion` host in the public subnetwork

A mirror is necessary for SUSE Multi-Linux Manager installations and for SLES clients.

The GCE backend does not support pxe_boot hosts.

## Prerequisites

You will need:

- a Google Cloud project with the Compute Engine API enabled
- credentials for the `google` provider, for example `gcloud auth application-default login`, see the [Google Provider documentation](https://registry.terraform.io/providers/hashicorp/google/latest/docs/guides/provider_reference)
- an SSH key pair
- the project ID and a zone, set in the `provider "google"` block (or `provider_settings.zone`)

Hosts get their SSH key from instance metadata, so OS Login is disabled on each instance. An organization policy that enforces OS Login prevents that and is not supported.

## Select GCE backend to be used

Create a symbolic link to the `gce` backend module directory inside the `modules` directory: `ln -sfn ../backend_modules/gce modules/backend`

## GCE backend specific variables

### Base Module

| Variable name                 | Type   | Default value             | Description                                                                                                     |
|-------------------------------|--------|---------------------------|-----------------------------------------------------------------------------------------------------------------|
| zone                          | string | zone of the provider      | zone where hosts are created, its region is used for the network                                                |
| allowed_ips                   | array  | `[]`                      | IPs or CIDRs allowed to SSH and HTTPS into public hosts, at least one is required when creating the network     |
| key_file                      | string | `null`                    | SSH private key file                                                                                            |
| public_key_location           | string | `null`                    | SSH public key file                                                                                             |
| additional_network            | string | `172.16.2.0/24`           | A network mask for the additional network (needs to follow the pattern 172.16.X.Y/24, where X cannot be 0 or 1) |
| create_network                | bool   | `true`                    | `false` to reuse an existing network, see below                                                                 |
| public_subnetwork             | string | `null`                    | self link of an existing public subnetwork, with `create_network = false`                                      |
| private_subnetwork            | string | `null`                    | self link of an existing private subnetwork, with `create_network = false`                                     |
| private_additional_subnetwork | string | `null`                    | self link of an existing additional subnetwork (in another VPC network), with `create_network = false`         |
| bastion_host                  | string | `null`                    | bastion host used to reach the private subnetwork, with `create_network = false`                               |

With `create_network = false` no bastion is created. Public hosts are tagged `<name_prefix>public`, the existing firewall rules need to allow what they should accept.

All resource names start with `name_prefix`: GCE names only allow lowercase letters, digits and dashes.

### Host modules

| Variable name       | Type    | Default value                                                      | Description                                                         |
|---------------------|---------|--------------------------------------------------------------------|---------------------------------------------------------------------|
| public_key_location | string  | from base Module                                                   | SSH public key file                                                 |
| key_file            | string  | from base Module                                                   | SSH private key file                                                |
| bastion_host        | string  | from base Module                                                   | bastion host used to connect to machines in the private network     |
| public_instance     | boolean | `false`                                                            | connect the host to the public subnetwork, with an external IP      |
| volume_size         | number  | `main_disk_size` of the module                                     | boot disk size in GB                                                |
| machine_type        | string  | `e2-small` ([apart from specific roles](#default-provider-settings-by-role)) | [machine type](https://cloud.google.com/compute/docs/machine-resource) |

`server`, `proxy` and `mirror` modules accept `volume_provider_settings.volume_snapshot`: a `google_compute_snapshot` data source to create the data disk from, see `main.tf.gce.example`.

#### Default provider settings by role

| Role                 | Default values                       |
|----------------------|--------------------------------------|
| server_containerized | `{machine_type = "n2d-standard-8"}`  |
| proxy_containerized  | `{machine_type = "e2-standard-2"}`   |
| mirror               | `{machine_type = "e2-small"}`        |
| controller           | `{machine_type = "e2-medium"}`       |
| grafana              | `{machine_type = "e2-medium"}`       |
| virthost             | `{machine_type = "e2-small"}`        |
| jenkins              | `{machine_type = "e2-standard-4"}`   |

## Images

Available images: `opensuse160o`, `sles12sp5o`, `sles15sp5o`, `sles15sp6o`, `sles15sp7o`, `rhel8`, `rhel9`, `ubuntu2204` and `ubuntu2404`. Each resolves to the latest matching public image when the plan is made.

- SLES images are BYOS: a mirror is needed to get their repositories.
- The default SL Micro images of `server_containerized` and `proxy_containerized` are not available on GCE. Set `image = "sles15sp7o"`.
- Any other image can be given as a path, such as `projects/<project>/global/images/<image>` or `projects/<project>/global/images/family/<family>`. sumaform does not install Salt on those: the image must already ship `venv-salt-minion` or `salt-minion`.

There is no cloud-init on most GCE images: a startup script run by the GCE guest environment installs `venv-salt-minion` from the client tools repositories and, on private hosts, enables root access. Its log is in `journalctl -u google-startup-scripts`.

## Data disks

Additional disks are attached with the device names `data` (`repository_disk_size`, or the mirror disk) and `second-data` (`database_disk_size`), and used through the `/dev/disk/by-id/google-<name>` symlinks the GCE guest environment creates, on SCSI and NVMe machine types alike.

## Accessing instances

`bastion` is accessible through SSH at the public name noted in outputs, as the `sumaform` user, and other hosts are accessible as root from the `bastion` itself.

```bash
$ ssh -i key.pem sumaform@<bastion_public_name>
```
