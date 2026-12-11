// project, region and zone default to the ones of the google provider block
data "google_client_config" "current" {}

locals {
  name_prefix = var.name_prefix

  create_network     = lookup(var.provider_settings, "create_network", true)
  project            = data.google_client_config.current.project
  zone               = lookup(var.provider_settings, "zone", data.google_client_config.current.zone)
  // a zone is its region plus a "-<letter>" suffix
  region             = regex("^(.*)-[a-z]$", local.zone)[0]
  allowed_ips        = lookup(var.provider_settings, "allowed_ips", [])
  additional_network = lookup(var.provider_settings, "additional_network", "172.16.2.0/24")

  public_subnetwork             = lookup(var.provider_settings, "public_subnetwork", null)
  private_subnetwork            = lookup(var.provider_settings, "private_subnetwork", null)
  private_additional_subnetwork = lookup(var.provider_settings, "private_additional_subnetwork", null)
  bastion_host                  = lookup(var.provider_settings, "bastion_host", null)
  public_key_location           = lookup(var.provider_settings, "public_key_location", null)
  key_file                      = lookup(var.provider_settings, "key_file", null)

  // client tools repositories, used by the startup script to install venv-salt-minion
  tools_repo = "https://download.opensuse.org/repositories/systemsmanagement:/Uyuni:/Stable:"
}

module "network" {
  source = "../network"

  region             = local.region
  allowed_ips        = local.allowed_ips
  name_prefix        = local.name_prefix
  create_network     = local.create_network
  additional_network = local.additional_network
}

locals {
  configuration_output = merge({
    cc_username          = var.cc_username
    cc_password          = var.cc_password
    timezone             = var.timezone
    use_ntp              = var.use_ntp
    ssh_key_path         = var.ssh_key_path
    mirror               = var.mirror
    use_mirror_images    = var.use_mirror_images
    use_avahi            = var.use_avahi
    domain               = var.domain
    name_prefix          = var.name_prefix
    use_shared_resources = var.use_shared_resources
    testsuite            = var.testsuite
    product_version      = var.product_version

    additional_network = local.additional_network

    project = local.project
    zone    = local.zone

    public_key_location = local.public_key_location
    key_file            = local.key_file
    // public images, resolved by the host module only for the image it uses: `family` picks the latest image of
    // a family, `filter` the most recent image matching it (for projects without per-version families)
    image_info = {
      opensuse160o = { project = "opensuse-cloud", filter = "name eq \"opensuse-leap-16-0-v.*-x86-64\"", tools_repo = "${local.tools_repo}/openSUSE_Leap_16-Uyuni-Client-Tools/openSUSE_Leap_16.0/" },
      sles12sp5o   = { project = "suse-byos-cloud", filter = "name eq \"sles-12-sp5-byos-v.*-x86-64\"", tools_repo = "${local.tools_repo}/SLE12-Uyuni-Client-Tools/SLE_12/" },
      sles15sp5o   = { project = "suse-byos-cloud", filter = "name eq \"sles-15-sp5-byos-v.*-x86-64\"", tools_repo = "${local.tools_repo}/SLE15-Uyuni-Client-Tools/SLE_15/" },
      sles15sp6o   = { project = "suse-byos-cloud", filter = "name eq \"sles-15-sp6-byos-v.*-x86-64\"", tools_repo = "${local.tools_repo}/SLE15-Uyuni-Client-Tools/SLE_15/" },
      sles15sp7o   = { project = "suse-byos-cloud", filter = "name eq \"sles-15-sp7-byos-v.*-x86-64\"", tools_repo = "${local.tools_repo}/SLE15-Uyuni-Client-Tools/SLE_15/" },
      rhel8        = { project = "rhel-cloud", family = "rhel-8", tools_repo = "${local.tools_repo}/EL8-Uyuni-Client-Tools/EL_8/" },
      rhel9        = { project = "rhel-cloud", family = "rhel-9", tools_repo = "${local.tools_repo}/EL9-Uyuni-Client-Tools/EL_9/" },
      ubuntu2204   = { project = "ubuntu-os-cloud", family = "ubuntu-2204-lts", tools_repo = "${local.tools_repo}/Ubuntu2204-Uyuni-Client-Tools/xUbuntu_22.04/" },
      ubuntu2404   = { project = "ubuntu-os-cloud", family = "ubuntu-2404-lts-amd64", tools_repo = "${local.tools_repo}/Ubuntu2404-Uyuni-Client-Tools/xUbuntu_24.04/" },
    }
    },
    module.network.configuration,
    local.create_network ? {} : {
      public_subnetwork             = local.public_subnetwork
      private_subnetwork            = local.private_subnetwork
      private_additional_subnetwork = local.private_additional_subnetwork
    },
  )
}

module "bastion" {
  source                        = "../host"
  quantity                      = local.create_network ? 1 : 0
  base_configuration            = local.configuration_output
  image                         = "opensuse160o"
  name                          = "bastion"
  main_disk_size                = 50
  connect_to_additional_network = true
  provider_settings = {
    machine_type    = "e2-small"
    public_instance = true
  }
}

output "configuration" {
  value = merge(local.configuration_output, {
    bastion_host = local.create_network ? (length(module.bastion.configuration.public_names) > 0 ? module.bastion.configuration.public_names[0] : null) : local.bastion_host
  })
}
