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

[`stacks/linux-vm`](./stacks/linux-vm) builds a private Linux VM: it has no external address, and
nobody keeps an SSH key for it. People reach it through Identity-Aware Proxy and sign in with OS
Login, so who may sign in, and whether with sudo, is decided by IAM on this one VM. The same apply
can configure the VM with Ansible through that proxy, with nothing to click.

| It builds | With |
|-----------|------|
| Labels for everything in the stack that takes them | [terraform-google-labels](https://github.com/libre-devops/terraform-google-labels) |
| The network and its subnet, with Private Google Access | [terraform-google-network](https://github.com/libre-devops/terraform-google-network) |
| The service account the VM runs as, with no key | [terraform-google-service-account](https://github.com/libre-devops/terraform-google-service-account) |
| The one firewall rule: SSH from Identity-Aware Proxy, to machines that run as that account | [terraform-google-firewall](https://github.com/libre-devops/terraform-google-firewall) |
| A way out to the internet for a VM with no external address | [terraform-google-cloud-nat](https://github.com/libre-devops/terraform-google-cloud-nat) |
| The VM: Debian 12, Shielded VM, OS Login on, the project's SSH keys blocked | [terraform-google-compute-instance](https://github.com/libre-devops/terraform-google-compute-instance) |
| With `configure = true`: an SSH session through Identity-Aware Proxy for the length of the apply | [terraform-google-iap-session](https://github.com/libre-devops/terraform-google-iap-session) |
| With `configure = true`: the Ansible role run through that session | [terraform-ansible-role](https://github.com/libre-devops/terraform-ansible-role) |

## Azure equivalent

| Azure | Google Cloud | Notes |
|-------|--------------|-------|
| Azure Virtual Machines | Compute Engine | |
| Trusted launch (Secure Boot, vTPM) | Shielded VM (Secure Boot, vTPM, integrity monitoring) | |
| Virtual network and subnet | VPC network and subnet | A VPC network is global and its subnets are regional. An Azure virtual network belongs to one region. |
| Network security group | VPC firewall rules | A rule belongs to the network and picks its machines by service account or network tag. A network security group is attached to a subnet or a network interface. |
| Azure Bastion | Identity-Aware Proxy TCP forwarding | The proxy is a Google service: there is no bastion host or bastion subnet to build. So a session that configures the VM creates nothing, where the Azure stack creates a bastion for the run and deletes it afterwards. |
| Microsoft Entra ID login for Linux VMs, with the Virtual Machine User Login and Virtual Machine Administrator Login roles | OS Login, with the Compute OS Login and Compute OS Admin Login roles | Both sign a person in as themselves, with or without sudo, and neither leaves a key on the VM. |
| Azure NAT Gateway | Cloud NAT | A Cloud NAT gateway is a setting on a Cloud Router, not a device that traffic passes through. |
| User-assigned managed identity | Service account attached to the VM | |
| Virtual network service endpoints | Private Google Access | The nearest match: how a VM with no external address reaches the cloud's own APIs. |
| Tags | Labels | Labels are lower case, and a value cannot hold a slash or an at sign. |

Libre DevOps Azure repository: [azure-orchestration](https://github.com/libre-devops/azure-orchestration),
where the nearest stack is `mde-linux`.

## Linux VM

### Deploying it

Two workflows, both started by hand, sign in to Google Cloud with GitHub's OIDC token:

- **Linux VM - deploy** plans and applies the stack and, with `configure` ticked (the default),
  configures the VM with Ansible in the same apply. Then it opens an SSH session to the VM through
  Identity-Aware Proxy as the pipeline's own identity, the way a person would, to prove the VM can
  be reached and managed. With `destroy_after` ticked it destroys the stack at the end, whatever
  happened before: an end-to-end test that leaves nothing behind.
- **Linux VM - destroy** takes the whole stack away. It asks for the workspace name twice.

Signed in yourself, with `GCP_TFSTATE_BUCKET` set:

```sh
just plan linux-vm      # what would change
just apply linux-vm     # build it
just configure linux-vm # build it and configure it with Ansible, in one apply
just ssh linux-vm       # a shell on the VM, or: just ssh linux-vm uname -a
just destroy linux-vm   # take it all away
just e2e linux-vm       # apply, then always destroy
```

`just ssh` makes a key for the session in a temporary folder, has OS Login forget it after ten
minutes, and deletes the folder when the session ends.

### Configuring it with Ansible

With `configure = true` one apply builds the VM and configures it, and nobody clicks anything:

| Step | What happens |
|------|--------------|
| Open | The [iap-session module](https://github.com/libre-devops/terraform-google-iap-session) makes a key pair for the run, registers the public half with OS Login for the identity running Terraform, to expire by itself, and waits until SSH signs in through Identity-Aware Proxy. |
| Run | [terraform-ansible-role](https://github.com/libre-devops/terraform-ansible-role) runs `libre_devops.python` on the VM through the session. |
| Close | Once the run has finished, the module stops the tunnel, takes the key out of OS Login and deletes it. |

Nothing is made in Google Cloud for the session, so it adds nothing to the bill and leaves nothing
to sweep up. The identity running Terraform signs in as itself, with the roles it already holds: an
owner of the project needs no other, and that is what the pipeline's identity is. With
`configure = false`, the default, there is no session and no role run, and a plan of an unchanged
stack says "No changes".

`libre_devops.python` is the first role on any new machine: it makes sure the VM has the Python
that Ansible needs. The roles that install what a VM is for chain after it in
[`main.tf`](./stacks/linux-vm/main.tf), each a call like it with `depends_on`.

The machine running Terraform needs `gcloud`, signed in, and Ansible
(`pipx install ansible-core`); the deploy workflow installs Ansible when the runner has none. It
has to be Linux or WSL. If a role run fails, the apply stops before the close step: the workflow
closes the session in a step that always runs, the next apply closes it too, and the key expires by
itself after two hours whatever happens.

### Who can sign in

Nobody, until they are named, apart from people whose roles on the whole project already allow
it, such as its owners:

| Variable | They sign in as | Role on the VM |
|----------|-----------------|----------------|
| `os_login_members` | Themselves, without sudo | `roles/compute.osLogin` |
| `os_admin_login_members` | Themselves, with sudo | `roles/compute.osAdminLogin` |

Each member, for example `group:platform@example.com`, also gets the two other things a sign-in
needs: a tunnel through Identity-Aware Proxy to this VM, to port 22 and no other, and leave to act
as the VM's service account, which OS Login asks of anyone who connects to a VM that runs as one.
All three are held on this VM and its account, not on the project.

### What it costs

About two US cents an hour in London while it is up, at the prices on Google's pricing pages on
30 December 2026: the `e2-micro` VM (about $0.011 an hour), its 10 GB standard disk ($0.048 a GB a month), and
the Cloud NAT gateway ($0.0014 an hour for the VM that uses it, $0.005 an hour for its external
address, and $0.045 for each GB that passes through). `outbound_internet = false` leaves the
gateway out: the VM still reaches Google APIs, and nothing else. The network, the subnet, the
firewall rule, the Cloud Router and the service account have no charge. The firewall rule and the
gateway write logs, which count towards the 50 GiB a month that Cloud Logging gives a project free.
An end-to-end run lasts a few minutes, which comes to a fraction of a cent.

### Things to know

- While the stack is up, the Leftovers workflow below lists its VM, disk and NAT gateway and fails.
  That is what it is for: in this project a stack is a test, and is destroyed when the test is over.
- The deploy workflow finds the VM by its name and zone (`vm-ldo-euw2-<workspace>-001` in
  `europe-west2-a`). Change `short`, `loc` or `zone_letter` and the `INSTANCE` and `ZONE` values at
  the top of the workflow have to follow.
- The labels leave out `last_updated`, which changes on every plan: a second plan of an unchanged
  stack shows no changes.
- An apply with `configure = true` always has something to do: the session is opened and the role
  is run again each time, which is how a change to a role reaches the VM. The first
  `configure = false` apply after it shows the session and the run being removed from the state;
  that changes nothing on the VM.
- The deploy workflow closes a session by its place in the stack's folder
  (`.terraform/iap-session/linux-vm`). Rename the session or the module call in `main.tf` and the
  `SESSION_CLOSE` and `SESSION_DIR` values at the top of the workflow have to follow.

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
for state files and not reported as a leftover, and `GCP_SERVICE_ACCOUNT` (the pipeline's service
account), so that it is not reported either.

## Developing

`just validate` runs the format check, validate, TFLint and Trivy on every stack, and `just test`
runs the Terraform tests (a mocked provider, no Google Cloud project). CI runs the same. `just plan`,
`just apply`, `just configure`, `just destroy` and `just e2e` take the name of a stack and use the
state bucket named in `GCP_TFSTATE_BUCKET`, the value the
[organisation bootstrap](https://github.com/libre-devops/terraform-gcp-org-bootstrap) publishes.
`TF_VAR_configure=true just e2e linux-vm` is the whole end-to-end test: build, configure, destroy.

The Trivy scans in the recipes leave out `.terraform/ansible`, where terraform-ansible-role puts
the roles and collections it downloads from Ansible Galaxy when a stack is configured.

## Security scan exceptions

The stacks are scanned with [Trivy](https://github.com/aquasecurity/trivy); HIGH and CRITICAL
findings fail the build. A waiver is a deliberate, reviewed decision, never a way to quiet a finding
that should be fixed. Waivers live in [`.trivyignore.yaml`](./.trivyignore.yaml), which the scans
read, and are mirrored here so the reason is auditable.

| Trivy ID | Resource | Finding | Justification |
|----------|----------|---------|---------------|
| DS-0002 | `.terraform/modules/*/tests/e2e/image/Containerfile` | Container image runs as root | Not this repository's code: the `linux-vm` stack downloads [terraform-ansible-role](https://github.com/libre-devops/terraform-ansible-role), and with it its end-to-end test fixture, whose SSH hosts run systemd as PID 1 (which must be root). That repository waives the same finding for the same file. |
