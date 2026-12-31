# The stack with a mocked provider: no credentials, no project and nothing made in Google Cloud.
#   terraform init -backend=false && terraform test
# Every run applies, which with a mocked provider only fills in the values Google would have
# computed, so the outputs of one module can be followed into the next. No run here sets configure:
# an apply with it would open a session for real. tests/configure.tftest.hcl plans it.

mock_provider "google" {
  # The provider checks the form of an account's name, email address and member, so the mocked
  # account has real-looking ones in place of random text.
  mock_resource "google_service_account" {
    defaults = {
      name   = "projects/my-project/serviceAccounts/sa-ldo-euw2-tst-vm-001@my-project.iam.gserviceaccount.com"
      email  = "sa-ldo-euw2-tst-vm-001@my-project.iam.gserviceaccount.com"
      member = "serviceAccount:sa-ldo-euw2-tst-vm-001@my-project.iam.gserviceaccount.com"
    }
  }

  # The session module reads the project, the zone and the name from the instance's id, and
  # refuses one of another form, so the mocked instance has a real-looking id too.
  mock_resource "google_compute_instance" {
    defaults = {
      id = "projects/my-project/zones/europe-west2-a/instances/vm-ldo-euw2-tst-001"
    }
  }
}

run "defaults" {
  command = apply

  assert {
    condition     = output.configured == false && length(output.configured_hosts) == 0 && length(module.python) == 0
    error_message = "An apply should open no session and run no role unless configure is set."
  }

  assert {
    condition     = output.instance_name == "vm-ldo-euw2-${terraform.workspace}-001"
    error_message = "The VM's name should be vm-<short>-<loc>-<workspace>-001: the deploy workflow looks for it by that name."
  }

  assert {
    condition     = output.instance_zone == "europe-west2-a"
    error_message = "The VM should be in zone a of europe-west2 by default: the deploy workflow looks for it there."
  }

  assert {
    condition     = module.compute_instance.has_external_address == false
    error_message = "The VM should have no external address."
  }

  assert {
    condition     = module.compute_instance.os_login_enabled == true
    error_message = "OS Login should be on."
  }

  assert {
    condition     = output.network_name == "vpc-ldo-euw2-${terraform.workspace}-001"
    error_message = "The network should be named vpc-<short>-<loc>-<workspace>-001."
  }

  assert {
    condition     = module.network.subnet_names["vm"] == "snet-ldo-euw2-${terraform.workspace}-001"
    error_message = "The subnet should be named snet-<short>-<loc>-<workspace>-001."
  }

  assert {
    condition     = module.network.subnet_private_ip_google_access["vm"] == true
    error_message = "Private Google Access should be on: OS Login needs Google APIs, and the VM has no external address."
  }

  assert {
    condition     = keys(module.service_account.emails) == ["sa-ldo-euw2-${terraform.workspace}-vm-001"]
    error_message = "The stack should make one service account, sa-<short>-<loc>-<workspace>-vm-001."
  }

  assert {
    condition     = length(module.firewall.rules) == 1
    error_message = "The stack should make one firewall rule."
  }

  assert {
    condition     = module.firewall.rules["iap_ssh"].name == "fw-ldo-euw2-${terraform.workspace}-iap-ssh-001"
    error_message = "The firewall rule should be named fw-<short>-<loc>-<workspace>-iap-ssh-001."
  }

  assert {
    condition     = module.firewall.rules["iap_ssh"].direction == "INGRESS" && module.firewall.rules["iap_ssh"].source_ranges == toset(["35.235.240.0/20"])
    error_message = "The one way in should be Identity-Aware Proxy's range, and nothing wider."
  }

  assert {
    condition     = one(module.firewall.rules["iap_ssh"].allow).protocol == "tcp" && one(module.firewall.rules["iap_ssh"].allow).ports == tolist(["22"])
    error_message = "The firewall rule should allow TCP port 22 and no other."
  }

  assert {
    condition     = module.firewall.rules["iap_ssh"].target_service_accounts == toset([module.service_account.emails["sa-ldo-euw2-${terraform.workspace}-vm-001"]]) && module.firewall.rules["iap_ssh"].target_tags == null
    error_message = "The firewall rule should pick its machines by the VM's service account."
  }

  assert {
    condition     = length(module.cloud_nat) == 1
    error_message = "There should be a Cloud NAT gateway by default."
  }

  assert {
    condition     = module.cloud_nat[0].router_name == "cr-ldo-euw2-${terraform.workspace}-001" && module.cloud_nat[0].nat_names["egress"] == "nat-ldo-euw2-${terraform.workspace}-001"
    error_message = "The router and its gateway should be named cr- and nat-<short>-<loc>-<workspace>-001."
  }

  assert {
    condition     = module.cloud_nat[0].region == "europe-west2"
    error_message = "The router should be in the VM's region."
  }

  assert {
    condition     = length(module.compute_instance.iam_members) == 0 && length(module.compute_instance.iap_tunnel_members) == 0
    error_message = "Nobody should hold a role on the VM until they are named."
  }

  assert {
    condition     = module.labels.labels["application"] == "gcp-orchestration-linux-vm" && !contains(keys(module.labels.labels), "last_updated")
    error_message = "The labels should name the stack, and leave out the label that changes on every plan."
  }
}

run "no_outbound_internet" {
  command = apply

  variables {
    outbound_internet = false
  }

  assert {
    condition     = length(module.cloud_nat) == 0
    error_message = "outbound_internet = false should leave the router and the NAT gateway out."
  }

  assert {
    condition     = output.outbound_internet == false
    error_message = "The output should say there is no way out to the internet."
  }
}

run "people_who_sign_in" {
  command = apply

  variables {
    os_login_members       = ["user:jane@example.com", "group:developers@example.com"]
    os_admin_login_members = ["group:platform@example.com"]
  }

  assert {
    condition = (
      module.compute_instance.iam_members["os-login/user:jane@example.com"].role == "roles/compute.osLogin" &&
      module.compute_instance.iam_members["os-login/group:developers@example.com"].role == "roles/compute.osLogin" &&
      module.compute_instance.iam_members["os-admin-login/group:platform@example.com"].role == "roles/compute.osAdminLogin" &&
      length(module.compute_instance.iam_members) == 3
    )
    error_message = "Each member should hold its OS Login role on the VM, and nobody else any."
  }

  assert {
    condition = (
      length(module.compute_instance.iap_tunnel_members) == 3 &&
      alltrue([for grant in module.compute_instance.iap_tunnel_members : grant.role == "roles/iap.tunnelResourceAccessor"]) &&
      alltrue([for grant in module.compute_instance.iap_tunnel_members : one(grant.condition).expression == "destination.port == 22"])
    )
    error_message = "Each member should be allowed a tunnel to the VM, to port 22 and no other."
  }

  assert {
    condition = (
      length(module.service_account.service_account_iam_members) == 3 &&
      alltrue([for grant in module.service_account.service_account_iam_members : grant.role == "roles/iam.serviceAccountUser"])
    )
    error_message = "Each member should be allowed to act as the VM's service account, which OS Login requires."
  }
}

run "one_person_in_both_lists" {
  command = apply

  variables {
    os_login_members       = ["user:jane@example.com"]
    os_admin_login_members = ["user:jane@example.com"]
  }

  assert {
    condition     = length(module.compute_instance.iam_members) == 2
    error_message = "A member in both lists should hold both OS Login roles."
  }

  assert {
    condition     = length(module.compute_instance.iap_tunnel_members) == 1 && length(module.service_account.service_account_iam_members) == 1
    error_message = "A member in both lists should get one tunnel grant and one grant on the service account, not two."
  }
}

run "another_region_and_zone" {
  command = apply

  variables {
    loc         = "euw1"
    zone_letter = "c"
  }

  assert {
    condition     = output.instance_zone == "europe-west1-c" && output.instance_name == "vm-ldo-euw1-${terraform.workspace}-001"
    error_message = "loc and zone_letter should move the VM and rename it."
  }

  assert {
    condition     = module.cloud_nat[0].region == "europe-west1" && module.network.subnet_regions["vm"] == "europe-west1"
    error_message = "The subnet and the router should follow the VM to its region."
  }
}
