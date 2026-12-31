# What the stack refuses: an input of the wrong form fails the plan, before anything is made.
# These runs only plan, so the mocked values are filled in at plan (override_during): a check in a
# module that reads one of them then has an answer.

mock_provider "google" {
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

run "zone_letter_is_one_letter" {
  command = plan

  variables {
    zone_letter = "europe-west2-a"
  }

  expect_failures = [var.zone_letter]
}

run "subnet_range_is_a_range" {
  command = plan

  variables {
    subnet_ip_cidr_range = "10.30.0.0"
  }

  expect_failures = [var.subnet_ip_cidr_range]
}
