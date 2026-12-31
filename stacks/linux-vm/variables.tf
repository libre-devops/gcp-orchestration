variable "boot_disk_size_gb" {
  description = "Size of the VM's boot disk in GB."
  type        = number
  default     = 10
}

variable "boot_disk_type" {
  description = "Type of the VM's boot disk. pd-standard is the cheapest; pd-balanced is the usual choice for a machine that does real work."
  type        = string
  default     = "pd-standard"
}

variable "configure" {
  description = <<DESC
Configure the VM with Ansible in this apply. When true, the iap-session module opens an SSH session
through Identity-Aware Proxy as the identity running Terraform (a key that expires, registered with
OS Login), libre_devops.python runs through it, and the session is closed once it finishes: one
apply, nothing to click and nothing left behind. It needs gcloud and Ansible on the machine running
Terraform. false (the default) is an ordinary infrastructure apply.
DESC
  type        = bool
  default     = false
}

variable "deployed_branch" {
  description = "Git branch the deployment came from. Auto-filled in CI from TF_VAR_deployed_branch."
  type        = string
  default     = null
}

variable "deployed_repo" {
  description = "Repository URL the deployment came from. Auto-filled in CI from TF_VAR_deployed_repo."
  type        = string
  default     = null
}

variable "image" {
  description = "Boot image of the VM: an image or an image family. The default is Google's Debian 12 family, which carries no licence fee."
  type        = string
  default     = "projects/debian-cloud/global/images/family/debian-12"
}

variable "loc" {
  description = "Outfix: short Google Cloud region code used in resource names (for example euw2)."
  type        = string
  default     = "euw2"
}

variable "machine_type" {
  description = "Machine type of the VM. e2-micro is the smallest general purpose type."
  type        = string
  default     = "e2-micro"
}

variable "os_admin_login_members" {
  description = <<DESC
Principals who may SSH to the VM with sudo, for example ["group:platform@example.com"]. Each gets
the OS Login administrator role and the IAP tunnel role on this instance only, and may act as the
VM's service account, which OS Login requires. Nobody needs listing for the pipeline's own check:
its identity already owns the project.
DESC
  type        = list(string)
  default     = []
}

variable "os_login_members" {
  description = <<DESC
Principals who may SSH to the VM without sudo, for example ["user:jane@example.com"]. Each gets the
OS Login role and the IAP tunnel role on this instance only, and may act as the VM's service
account, which OS Login requires.
DESC
  type        = list(string)
  default     = []
}

variable "outbound_internet" {
  description = "Give the VM a way out to the internet through a Cloud NAT gateway, which is billed while a VM uses it. Without it the VM still reaches Google APIs through Private Google Access."
  type        = bool
  default     = true
}

variable "regions" {
  description = "Map of short region codes to Google Cloud region names."
  type        = map(string)
  default = {
    euw1 = "europe-west1"
    euw2 = "europe-west2"
    eun1 = "europe-north1"
    use1 = "us-east1"
  }
}

variable "short" {
  description = "Infix: short product code used in resource names."
  type        = string
  default     = "ldo"
}

variable "subnet_ip_cidr_range" {
  description = "IPv4 range of the VM's subnet."
  type        = string
  default     = "10.30.0.0/24"

  validation {
    condition     = can(cidrhost(var.subnet_ip_cidr_range, 0))
    error_message = "subnet_ip_cidr_range must be an IPv4 range in CIDR form, such as 10.30.0.0/24."
  }
}

variable "zone_letter" {
  description = "Letter of the zone in the region that holds the VM (a, b or c)."
  type        = string
  default     = "a"

  validation {
    condition     = can(regex("^[a-f]$", var.zone_letter))
    error_message = "zone_letter must be one lowercase letter, such as a."
  }
}
