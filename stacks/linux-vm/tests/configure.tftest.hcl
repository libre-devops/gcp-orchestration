# The stack with configure = true: the session and the role run that the same apply would make.
#   terraform init -backend=false && terraform test
# These runs only plan. An apply would run the session's scripts for real (gcloud, SSH, Ansible),
# which is what the deploy workflow and `just configure` are for. Only the google provider is
# mocked: a plan of a session and a role run reaches nothing.

mock_provider "google" {
  # The mocked values are filled in at plan, so that a check in a module that reads one of them
  # has an answer, and so that the session knows which instance it is for.
  override_during = plan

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

run "configure_opens_one_session_for_the_vm" {
  command = plan

  variables {
    configure = true
  }

  assert {
    condition     = output.configured == true
    error_message = "configure = true should open a session."
  }

  assert {
    condition     = output.configured_hosts == tolist(["vm-ldo-euw2-${terraform.workspace}-001"])
    error_message = "The session should reach one host, named after the VM."
  }

  assert {
    condition     = length(module.python) == 1 && module.python[0].hosts == tolist(["vm-ldo-euw2-${terraform.workspace}-001"])
    error_message = "libre_devops.python should run once, on the VM, through the session."
  }

  assert {
    condition     = endswith(module.iap_session.working_directory, ".terraform/iap-session/linux-vm")
    error_message = "The session's working directory should be .terraform/iap-session/linux-vm in the stack: the deploy workflow's always() step closes the session it finds there."
  }

  assert {
    condition     = endswith(module.iap_session.close_script, "/scripts/close.sh")
    error_message = "The close script should be scripts/close.sh in the module: the deploy workflow's always() step runs it."
  }
}

run "configure_without_a_nat_gateway" {
  command = plan

  variables {
    configure         = true
    outbound_internet = false
  }

  assert {
    condition     = output.configured_hosts == tolist(["vm-ldo-euw2-${terraform.workspace}-001"])
    error_message = "The session should open whether or not the VM has a way out to the internet: Identity-Aware Proxy is the way in."
  }
}
