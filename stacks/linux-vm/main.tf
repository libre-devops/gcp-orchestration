# A private Linux VM that people reach through Identity-Aware Proxy and sign in to with OS Login.
# The VM has no external address, and nobody holds an SSH key for it: who may sign in is decided by
# IAM, on this one instance. The only way in from outside is the proxy's range on port 22, and the
# way out to the internet, when asked for, is a Cloud NAT gateway.
locals {
  region = lookup(var.regions, var.loc, "europe-west2")
  zone   = "${local.region}-${var.zone_letter}"
  suffix = "${var.short}-${var.loc}-${terraform.workspace}-001"

  network_name  = "vpc-${local.suffix}"
  subnet_name   = "snet-${local.suffix}"
  router_name   = "cr-${local.suffix}"
  nat_name      = "nat-${local.suffix}"
  firewall_name = "fw-${var.short}-${var.loc}-${terraform.workspace}-iap-ssh-001"
  account_id    = "sa-${var.short}-${var.loc}-${terraform.workspace}-vm-001"
  instance_name = "vm-${local.suffix}"

  # Where Identity-Aware Proxy's TCP forwarding connects from. Google publishes the range.
  iap_range = "35.235.240.0/20"

  # Everybody who signs in, whichever role they sign in with. Each needs to get through the proxy
  # and to be allowed to act as the VM's service account, which OS Login asks for.
  login_members = toset(concat(var.os_login_members, var.os_admin_login_members))
}

# Labels first: one set for everything in the stack that takes labels. The last_updated label is
# left out, because it changes on every plan and the VM would be updated each time.
module "labels" {
  source  = "libre-devops/labels/google"
  version = "~> 8.0"

  cost_centre     = "1888/67"
  owner           = "platform@example.com"
  deployed_branch = var.deployed_branch
  deployed_repo   = var.deployed_repo

  include_timestamp_labels = false

  additional_labels = {
    application = "gcp-orchestration-linux-vm"
    managed_by  = "terraform"
  }
}

# The network and the one subnet the VM sits in. Private Google Access is on by default, so the VM
# reaches Google APIs (OS Login among them) with no external address and no NAT gateway.
module "network" {
  source  = "libre-devops/network/google"
  version = "~> 8.0"

  name        = local.network_name
  description = "Network of the Linux VM stack."
  region      = local.region

  subnets = {
    vm = { name = local.subnet_name, ip_cidr_range = var.subnet_ip_cidr_range }
  }
}

# The account the VM runs as: its own, with no key, and the two roles that let an agent on the VM
# send logs and metrics. Everybody who signs in may act as it, on this one account, which OS Login
# requires of anyone connecting to a VM that runs as a service account.
module "service_account" {
  source  = "libre-devops/service-account/google"
  version = "~> 8.0"

  service_accounts = {
    (local.account_id) = {
      display_name = "Linux VM"
      description  = "Runs ${local.instance_name}, the VM of the gcp-orchestration linux-vm stack."

      project_roles = {
        logs    = { role = "roles/logging.logWriter" }
        metrics = { role = "roles/monitoring.metricWriter" }
      }

      iam_members = {
        for member in local.login_members : "act-as/${member}" => {
          role   = "roles/iam.serviceAccountUser"
          member = member
        }
      }
    }
  }
}

# The one way in: SSH from Identity-Aware Proxy, to machines that run as the VM's account and to no
# other. Nothing is open to the internet.
module "firewall" {
  source  = "libre-devops/firewall/google"
  version = "~> 8.0"

  network = module.network.network_id

  rules = {
    iap_ssh = {
      name                    = local.firewall_name
      description             = "SSH through Identity-Aware Proxy TCP forwarding"
      allow                   = [{ protocol = "tcp", ports = ["22"] }]
      source_ranges           = [local.iap_range]
      target_service_accounts = [module.service_account.emails[local.account_id]]
    }
  }
}

# The way out: a Cloud Router and a Cloud NAT gateway for the VM's subnet, so the VM can fetch
# packages with no external address of its own. Google reserves the gateway's address. It is billed
# while a VM uses it, so outbound_internet = false leaves it out.
module "cloud_nat" {
  source  = "libre-devops/cloud-nat/google"
  version = "~> 8.0"

  count = var.outbound_internet ? 1 : 0

  name    = local.router_name
  network = module.network.network_id
  region  = local.region

  nats = {
    egress = {
      name = local.nat_name

      subnetworks = {
        vm = { self_link = module.network.subnet_self_links["vm"] }
      }
    }
  }
}

# The VM. The module's defaults do the rest: no external address, Shielded VM (secure boot, vTPM,
# integrity monitoring), OS Login on, the project's SSH keys blocked and the serial port off.
module "compute_instance" {
  source  = "libre-devops/compute-instance/google"
  version = "~> 8.0"

  name         = local.instance_name
  zone         = local.zone
  description  = "Private Linux VM, reached through Identity-Aware Proxy with OS Login."
  machine_type = var.machine_type
  labels       = module.labels.labels

  service_account_email = module.service_account.emails[local.account_id]

  boot_disk = {
    initialize_params = {
      image = var.image
      size  = var.boot_disk_size_gb
      type  = var.boot_disk_type
    }
  }

  # One interface, with no access_configs: the VM has no external address.
  network_interfaces = [
    { subnetwork = module.network.subnet_self_links["vm"] }
  ]

  # Terraform may stop the VM to change its machine type, and a destroy takes it away.
  allow_stopping_for_update = true
  deletion_protection       = false

  # Who signs in, and as what: an ordinary user or an administrator (with sudo). The roles are held
  # on this instance and on no other.
  iam_members = merge(
    {
      for member in var.os_login_members : "os-login/${member}" => {
        role   = "roles/compute.osLogin"
        member = member
      }
    },
    {
      for member in var.os_admin_login_members : "os-admin-login/${member}" => {
        role   = "roles/compute.osAdminLogin"
        member = member
      }
    },
  )

  # Who may open a tunnel to the VM: the same people, to the SSH port and to nothing else.
  iap_tunnel_members = {
    for member in local.login_members : "ssh/${member}" => {
      member = member
      condition = {
        title       = "ssh_only"
        description = "The SSH port and no other."
        expression  = "destination.port == 22"
      }
    }
  }
}

# With configure = true, the same apply configures the VM with Ansible and nobody clicks anything:
# the session module registers a key that expires with OS Login for the identity running Terraform
# and waits until SSH signs in through Identity-Aware Proxy, the role calls below run through it,
# and the session is closed once they have finished. Nothing is made in Google Cloud for it, and
# with configure = false (the default) there is no session and no role run.
module "iap_session" {
  source  = "libre-devops/iap-session/google"
  version = "~> 8.0"

  name      = "linux-vm"
  configure = var.configure

  # The key is the VM's name in the Ansible inventory.
  targets = {
    (local.instance_name) = { id = module.compute_instance.id }
  }

  # Every call that runs through the session, so that it closes only after they finish.
  close_after = [module.python[*].run_ids]

  # The session waits for SSH, so the way in has to be there first, and so does the way out: a role
  # that installs packages needs the NAT gateway.
  depends_on = [module.firewall, module.cloud_nat]
}

# The first role on any new machine: it makes sure the VM has the Python that Ansible's modules
# need, which is why facts are not gathered before it. Chain the roles that install what the VM is
# for after it, each a call like this one with depends_on = [module.python], and add its run_ids to
# close_after above.
module "python" {
  source  = "libre-devops/role/ansible"
  version = "~> 4.1"
  count   = var.configure ? 1 : 0

  name               = "python"
  roles              = [{ name = "libre_devops.python", version = "1.1.0" }]
  hosts              = module.iap_session.ansible_hosts
  gather_facts       = false
  wait_for_ssh       = false
  run_on_every_apply = true
}
