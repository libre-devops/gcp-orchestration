# The project comes from the environment (GOOGLE_PROJECT), which the terraform-gcp action sets in CI
# and the just recipes set from the gcloud configuration.
provider "google" {
  region = local.region
}
