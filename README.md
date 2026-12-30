<div align="center">
  <a href="https://libredevops.org">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://libredevops.org/assets/libre-devops-white.png">
      <img alt="Libre DevOps" src="https://libredevops.org/assets/libre-devops-black.png" width="300">
    </picture>
  </a>
</div>

# GCP Orchestration

Stacks that put the Libre DevOps Terraform modules for Google Cloud together. A stack is deployed
and destroyed by its own GitHub workflows, which sign in with GitHub's OIDC token: no service
account keys.

[![CI](https://github.com/libre-devops/gcp-orchestration/actions/workflows/ci.yml/badge.svg)](https://github.com/libre-devops/gcp-orchestration/actions/workflows/ci.yml)
[![License](https://img.shields.io/github/license/libre-devops/gcp-orchestration)](./LICENSE)

---

## Overview

No stack is on `main` yet. The first one, a private Linux VM that is reached through
Identity-Aware Proxy with OS Login (no external address, no stored SSH key), is being written on
the [`linux-vm`](https://github.com/libre-devops/gcp-orchestration/tree/linux-vm) branch. It is not
finished and has never been deployed. It will be built from these modules:

| It builds | With |
|-----------|------|
| Labels for everything in the stack | [terraform-google-labels](https://github.com/libre-devops/terraform-google-labels) |
| The network and its subnet | [terraform-google-network](https://github.com/libre-devops/terraform-google-network) |
| The firewall rule that lets Identity-Aware Proxy reach SSH | [terraform-google-firewall](https://github.com/libre-devops/terraform-google-firewall) |
| A way out to the internet for a VM with no external address | [terraform-google-cloud-nat](https://github.com/libre-devops/terraform-google-cloud-nat) |
| The service account the VM runs as | [terraform-google-service-account](https://github.com/libre-devops/terraform-google-service-account) |
| The VM | [terraform-google-compute-instance](https://github.com/libre-devops/terraform-google-compute-instance) |

What is on `main` today is what every stack will share: the `just` recipes, the CI checks and the
leftovers check below.

## Azure equivalent

None yet. The table belongs to a stack, and this repository holds no finished stack: each stack's
section will carry its own.

Libre DevOps Azure repository: [azure-orchestration](https://github.com/libre-devops/azure-orchestration).

## Leftovers

Stacks and module tests in the project are built to be destroyed. The **Leftovers** workflow checks
that they were: every morning, and on demand, it looks in the project for what is billed while it
exists (instances, disks, snapshots, images, external addresses, Cloud NAT gateways, load balancers,
VPN tunnels, secrets, buckets, key versions) and fails when it finds any. It also lists:

- what is billed for now and already set to end by itself: a Cloud KMS key version that is waiting
  to be destroyed, with the day it ends. This does not fail the run;
- what has no charge but should have gone with a stack: networks, firewall rules, service accounts,
  key rings with nothing live in them, and a Terraform state file that still holds resources.

It only reads, and prints kinds and names, never the project id, the project number or the
pipeline's own identity. Signed in yourself, `just leftovers` runs the same
[script](./scripts/leftovers.sh). Set `GCP_TFSTATE_BUCKET` first, so that the state bucket is read
for state files and not reported as a leftover.

## Developing

`just validate` runs the format check, validate, TFLint and Trivy on every stack, and `just test`
runs the Terraform tests (a mocked provider, no Google Cloud project). CI runs the same. `just plan`,
`just apply`, `just destroy` and `just e2e` take the name of a stack and use the state bucket named
in `GCP_TFSTATE_BUCKET`, the value the
[organisation bootstrap](https://github.com/libre-devops/terraform-gcp-org-bootstrap) publishes.
