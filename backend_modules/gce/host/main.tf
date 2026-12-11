locals {
  // known image names resolve to public images, anything containing a "/" is used as-is
  // (e.g. "projects/<project>/global/images/<image>" or "<project>/<family>")
  image_info = lookup(var.base_configuration["image_info"], var.image, null)
  ssh_user   = "sumaform"
  provider_settings = merge({
    public_key_location = var.base_configuration["public_key_location"]
    key_file            = var.base_configuration["key_file"]
    volume_size         = var.main_disk_size
    bastion_host        = lookup(var.base_configuration, "bastion_host", null)
    machine_type        = "e2-small" },
    contains(var.roles, "server_containerized") ? { machine_type = "n2d-standard-8" } : {},
    contains(var.roles, "proxy_containerized") ? { machine_type = "e2-standard-2" } : {},
    contains(var.roles, "mirror") ? { machine_type = "e2-small" } : {},
    contains(var.roles, "controller") ? { machine_type = "e2-medium" } : {},
    contains(var.roles, "grafana") ? { machine_type = "e2-medium" } : {},
    contains(var.roles, "virthost") ? { machine_type = "e2-small" } : {},
    contains(var.roles, "jenkins") ? { machine_type = "e2-standard-4" } : {},
  var.provider_settings)
  disk_snapshot        = lookup(var.volume_provider_settings, "volume_snapshot", null)
  resource_name_prefix = "${var.base_configuration["name_prefix"]}${var.name}"
  public_instance      = lookup(var.provider_settings, "public_instance", false)
  zone                 = var.base_configuration["zone"]
  product_version      = var.product_version != null ? var.product_version : var.base_configuration["product_version"]
  // GCE allows one network interface per VPC network: the additional network has its own
  main_subnetwork = var.connect_to_base_network ? (local.public_instance ? var.base_configuration.public_subnetwork : var.base_configuration.private_subnetwork) : var.connect_to_additional_network ? var.base_configuration.private_additional_subnetwork : var.base_configuration.private_subnetwork
  additional_nic  = var.connect_to_base_network && var.connect_to_additional_network && var.base_configuration.private_additional_subnetwork != null
  // stable udev symlinks by disk device name, created by the GCE guest environment for SCSI and NVMe disks alike
  data_disk_roles = contains(var.roles, "server_containerized") || contains(var.roles, "proxy_containerized") || contains(var.roles, "mirror") || contains(var.roles, "jenkins")

  // keys the hosts authorize for root: hosts Salt does not provision (e.g. the proxy) must accept the controller
  authorized_keys = concat(
    var.base_configuration["ssh_key_path"] != null ? [trimspace(file(var.base_configuration["ssh_key_path"]))] : [],
    var.ssh_key_path != null ? [trimspace(file(var.ssh_key_path))] : [],
  )

  // GCE images do not all ship cloud-init: the guest environment runs this at every boot instead
  startup_script = templatefile("${path.module}/startup_script.sh", {
    image           = var.image
    public_instance = local.public_instance
    tools_repo      = local.image_info == null ? "" : local.image_info["tools_repo"]
    authorized_keys = local.authorized_keys
  })
}

data "google_compute_image" "image" {
  count       = local.image_info == null ? 0 : 1
  project     = local.image_info["project"]
  family      = lookup(local.image_info, "family", null)
  filter      = lookup(local.image_info, "filter", null)
  most_recent = lookup(local.image_info, "filter", null) != null ? true : null
}

resource "google_compute_disk" "data" {
  count    = var.additional_disk_size > 0 ? var.quantity : 0
  name     = "${local.resource_name_prefix}-data-volume${var.quantity > 1 ? "-${count.index + 1}" : ""}"
  zone     = local.zone
  type     = "pd-balanced"
  size     = var.additional_disk_size
  snapshot = local.disk_snapshot == null ? null : local.disk_snapshot.self_link
}

resource "google_compute_disk" "second_data" {
  count = var.second_additional_disk_size > 0 ? var.quantity : 0
  name  = "${local.resource_name_prefix}-second-data-volume${var.quantity > 1 ? "-${count.index + 1}" : ""}"
  zone  = local.zone
  type  = "pd-balanced"
  size  = var.second_additional_disk_size
}

resource "google_compute_instance" "instance" {
  count        = var.quantity
  name         = "${local.resource_name_prefix}${var.quantity > 1 ? "-${count.index + 1}" : ""}"
  zone         = local.zone
  machine_type = local.provider_settings["machine_type"]
  tags         = local.public_instance ? [var.base_configuration["public_tag"]] : []

  boot_disk {
    initialize_params {
      image = local.image_info == null ? var.image : data.google_compute_image.image[0].self_link
      size  = local.provider_settings["volume_size"]
      type  = "pd-balanced"
    }
  }

  // device names must match the data_disk_device / second_data_disk_device grains below
  dynamic "attached_disk" {
    for_each = length(google_compute_disk.data) > 0 ? [google_compute_disk.data[count.index].self_link] : []
    content {
      source      = attached_disk.value
      device_name = "data"
    }
  }

  dynamic "attached_disk" {
    for_each = length(google_compute_disk.second_data) > 0 ? [google_compute_disk.second_data[count.index].self_link] : []
    content {
      source      = attached_disk.value
      device_name = "second-data"
    }
  }

  network_interface {
    subnetwork = local.main_subnetwork
    dynamic "access_config" {
      for_each = local.public_instance ? [1] : []
      content {}
    }
  }

  dynamic "network_interface" {
    for_each = local.additional_nic ? [1] : []
    content {
      subnetwork = var.base_configuration.private_additional_subnetwork
    }
  }

  metadata = {
    // metadata SSH keys are ignored when OS Login is on
    enable-oslogin = "FALSE"
    ssh-keys       = "${local.ssh_user}:${trimspace(file(local.provider_settings["public_key_location"]))}"
  }
  metadata_startup_script = local.startup_script

  lifecycle {
    precondition {
      condition     = local.image_info != null || strcontains(var.image, "/")
      error_message = "Image \"${var.image}\" is not available on GCE, use one of: ${join(", ", sort(keys(var.base_configuration["image_info"])))}, or an image path such as projects/<project>/global/images/<image>."
    }
  }
}

/** START: provisioning */
resource "terraform_data" "host_salt_configuration" {
  // only ordering: the provisioning waits for it, see the "wait_for" variable
  input      = var.wait_for
  depends_on = [google_compute_instance.instance]
  count      = var.provision ? var.quantity : 0

  triggers_replace = {
    main_volume_id = length(google_compute_disk.data) == var.quantity ? google_compute_disk.data[count.index].id : null
    domain_id      = length(google_compute_instance.instance) == var.quantity ? google_compute_instance.instance[count.index].id : null
    grains_subset = yamlencode(
      {
        timezone              = var.base_configuration["timezone"]
        use_ntp               = var.base_configuration["use_ntp"]
        testsuite             = var.base_configuration["testsuite"]
        roles                 = var.roles
        install_salt_bundle   = var.install_salt_bundle
        additional_repos      = var.additional_repos
        additional_repos_only = var.additional_repos_only
        additional_certs      = var.additional_certs
        additional_packages   = var.additional_packages
        swap_file_size        = var.swap_file_size
        authorized_keys       = var.ssh_key_path
        gpg_keys              = var.gpg_keys
        ipv6                  = var.ipv6
    })
  }
  connection {
    host        = local.public_instance ? google_compute_instance.instance[count.index].network_interface[0].access_config[0].nat_ip : google_compute_instance.instance[count.index].network_interface[0].network_ip
    private_key = file(local.provider_settings["key_file"])
    user        = local.ssh_user

    bastion_host        = local.public_instance ? null : local.provider_settings["bastion_host"]
    bastion_user        = local.ssh_user
    bastion_private_key = file(local.provider_settings["key_file"])
    timeout             = "120s"
  }

  provisioner "file" {
    source      = "salt"
    destination = "/tmp"
  }

  provisioner "file" {
    content = yamlencode(merge(
      {
        hostname  = google_compute_instance.instance[count.index].name
        domain    = "${local.zone}.c.${var.base_configuration["project"]}.internal"
        use_avahi = false
        provider  = "gce"

        timezone                      = var.base_configuration["timezone"]
        use_ntp                       = var.base_configuration["use_ntp"]
        testsuite                     = var.base_configuration["testsuite"]
        roles                         = var.roles
        product_version               = local.product_version
        use_os_released_updates       = var.use_os_released_updates
        additional_repos              = var.additional_repos
        additional_repos_only         = var.additional_repos_only
        additional_certs              = var.additional_certs
        additional_packages           = var.additional_packages
        install_salt_bundle           = var.install_salt_bundle
        swap_file_size                = var.swap_file_size
        authorized_keys               = local.authorized_keys
        gpg_keys                      = var.gpg_keys
        connect_to_base_network       = var.connect_to_base_network
        connect_to_additional_network = var.connect_to_additional_network
        reset_ids                     = true
        ipv6                          = var.ipv6
        data_disk_device              = local.data_disk_roles ? "disk/by-id/google-data" : null
        second_data_disk_device       = local.data_disk_roles ? "disk/by-id/google-second-data" : null
      },
    var.grains))
    destination = "/tmp/grains"
  }

  // the startup script installs venv-salt-minion and writes its exit code, wait_for_salt.sh expects Salt to be there
  provisioner "remote-exec" {
    inline = [
      "timeout 900 bash -c 'until [ -f /var/lib/sumaform-startup ]; do sleep 5; done' || { echo 'startup script still running after 15 minutes'; exit 1; }",
      "[ \"$(cat /var/lib/sumaform-startup)\" = 0 ] || { echo 'startup script failed, see: journalctl -u google-startup-scripts'; exit 1; }",
      "sudo bash /tmp/salt/wait_for_salt.sh",
    ]
  }

  provisioner "remote-exec" {
    inline = [
      "sudo rm -rf /root/salt",
      "sudo mv /tmp/salt /root",
      "sudo bash /root/salt/first_deployment_highstate.sh"
    ]
  }
}

/** END: provisioning */

locals {
  configuration = {
    ids          = google_compute_instance.instance[*].id
    hostnames    = [for i in google_compute_instance.instance : i.network_interface[0].network_ip]
    public_names = local.public_instance ? [for i in google_compute_instance.instance : i.network_interface[0].access_config[0].nat_ip] : []
    macaddrs     = []
  }
}

output "configuration" {
  depends_on = [google_compute_instance.instance, terraform_data.host_salt_configuration]
  value      = local.configuration
}

// The same value as "configuration" (this backend cannot provide it earlier, see the libvirt backend).
output "early_configuration" {
  depends_on = [google_compute_instance.instance, terraform_data.host_salt_configuration]
  value      = local.configuration
}
