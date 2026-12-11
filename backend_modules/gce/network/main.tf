/*
  This module sets up a VPC network with a public and a private subnetwork, plus an optional additional VPC network
  with one private subnetwork: GCE requires every network interface of an instance to be in a different VPC network.
  The private subnetwork reaches the Internet through Cloud NAT, the additional one does not reach it at all.
  Instances tagged "<name_prefix>public" accept SSH and HTTPS connections from a whitelist of trusted IPs.
*/
locals {
  public_cidr  = "172.16.0.0/24"
  private_cidr = "172.16.1.0/24"
  public_tag   = "${var.name_prefix}public"
}

resource "google_compute_network" "main" {
  count                   = var.create_network ? 1 : 0
  name                    = "${var.name_prefix}network"
  auto_create_subnetworks = false
}

resource "google_compute_subnetwork" "public" {
  count         = var.create_network ? 1 : 0
  name          = "${var.name_prefix}public-sn"
  region        = var.region
  network       = google_compute_network.main[0].id
  ip_cidr_range = local.public_cidr
}

resource "google_compute_subnetwork" "private" {
  count                    = var.create_network ? 1 : 0
  name                     = "${var.name_prefix}private-sn"
  region                   = var.region
  network                  = google_compute_network.main[0].id
  ip_cidr_range            = local.private_cidr
  private_ip_google_access = true
}

resource "google_compute_network" "additional" {
  count                   = var.create_network && var.additional_network != null ? 1 : 0
  name                    = "${var.name_prefix}additional-network"
  auto_create_subnetworks = false
}

resource "google_compute_subnetwork" "private_additional" {
  count         = length(google_compute_network.additional)
  name          = "${var.name_prefix}private-additional-sn"
  region        = var.region
  network       = google_compute_network.additional[0].id
  ip_cidr_range = var.additional_network
}

// ingress is denied by default in GCE VPC networks, egress is allowed
resource "google_compute_firewall" "internal" {
  count         = var.create_network ? 1 : 0
  name          = "${var.name_prefix}allow-internal"
  network       = google_compute_network.main[0].id
  source_ranges = [local.public_cidr, local.private_cidr]
  allow {
    protocol = "all"
  }
}

resource "google_compute_firewall" "additional_internal" {
  count         = length(google_compute_network.additional)
  name          = "${var.name_prefix}additional-allow-internal"
  network       = google_compute_network.additional[0].id
  source_ranges = [var.additional_network]
  allow {
    protocol = "all"
  }
}

# NOTE: SSH and HTTPS are allowed only from var.allowed_ips
resource "google_compute_firewall" "public" {
  count         = var.create_network ? 1 : 0
  name          = "${var.name_prefix}allow-public"
  network       = google_compute_network.main[0].id
  source_ranges = var.allowed_ips
  target_tags   = [local.public_tag]
  allow {
    protocol = "tcp"
    ports    = ["22", "443"]
  }

  lifecycle {
    precondition {
      condition     = length(var.allowed_ips) > 0
      error_message = "provider_settings.allowed_ips must list at least one IP or CIDR when create_network is true, as the SSH and HTTPS rules need a source."
    }
  }
}

resource "google_compute_router" "router" {
  count   = var.create_network ? 1 : 0
  name    = "${var.name_prefix}router"
  region  = var.region
  network = google_compute_network.main[0].id
}

resource "google_compute_router_nat" "nat" {
  count                              = var.create_network ? 1 : 0
  name                               = "${var.name_prefix}nat"
  region                             = var.region
  router                             = google_compute_router.router[0].name
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "LIST_OF_SUBNETWORKS"
  subnetwork {
    name                    = google_compute_subnetwork.private[0].id
    source_ip_ranges_to_nat = ["ALL_IP_RANGES"]
  }
}

output "configuration" {
  // private hosts download venv-salt-minion at boot: they need NAT to be ready
  depends_on = [google_compute_router_nat.nat, google_compute_firewall.internal, google_compute_firewall.additional_internal, google_compute_firewall.public]
  value = {
    public_subnetwork             = length(google_compute_subnetwork.public) > 0 ? google_compute_subnetwork.public[0].self_link : null
    private_subnetwork            = length(google_compute_subnetwork.private) > 0 ? google_compute_subnetwork.private[0].self_link : null
    private_additional_subnetwork = length(google_compute_subnetwork.private_additional) > 0 ? google_compute_subnetwork.private_additional[0].self_link : null
    public_tag                    = local.public_tag
  }
}
