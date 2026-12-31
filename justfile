# Libre DevOps stack task runner. Run `just` to list recipes.
#
# Install just with either:
#   brew install just
#   uv tool add rust-just     # then call recipes as: uv run just <recipe>
#
# The recipes wrap the LibreDevOpsHelpers engine functions in PowerShell. plan, apply, destroy and
# e2e use the remote gcs backend, reading the state bucket from the environment variable published
# by the organisation bootstrap:
#   export GCP_TFSTATE_BUCKET=...
# Sign in first with `gcloud auth login` and `gcloud auth application-default login`: no service
# account keys.

#
# The Trivy scans leave out .terraform/ansible: that is where terraform-ansible-role puts the roles
# and collections it downloads from Ansible Galaxy when a stack is configured. They are not this
# repository's code, and a fresh checkout (CI) never has them.

set shell := ["pwsh", "-NoProfile", "-Command"]

workspace := env_var_or_default("TF_WORKSPACE", "dev")

# List available recipes.
default:
    just --list

# Install or force-update LibreDevOpsHelpers (the engine the recipes wrap) from PSGallery.
update-ldo-pwsh:
    if (Get-Module -ListAvailable LibreDevOpsHelpers) { Update-Module LibreDevOpsHelpers -Force; Write-Host 'Updated LibreDevOpsHelpers to the latest from PSGallery.' } else { Install-Module LibreDevOpsHelpers -Scope CurrentUser -Force -AllowClobber; Write-Host 'Installed LibreDevOpsHelpers from PSGallery.' }

# What is left in the project you are signed in to: billed things first. Regions, or all of them.
leftovers *regions:
    bash ./scripts/leftovers.sh {{ regions }}

# Format every Terraform file in place.
fmt:
    terraform fmt -recursive

# Offline quality gates for every stack: format check, validate, tflint, trivy.
validate:
    #!/usr/bin/env pwsh
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    Import-Module LibreDevOpsHelpers -Force
    Set-LdoLogFormat -Format Text
    Clear-LdoFinding
    foreach ($stack in Get-ChildItem -Path stacks -Directory) {
        $path = "stacks/$($stack.Name)"
        Write-Host "== $path =="
        Invoke-LdoTerraformFmtCheck -CodePath $path
        terraform "-chdir=$path" init -backend=false -input=false | Out-Null
        Invoke-LdoTerraformValidate -CodePath $path
        Invoke-LdoTfLint -CodePath $path
        Invoke-LdoTrivy -CodePath $path -ExtraArgs @('--skip-dirs', '**/.terraform/ansible')
    }
    Show-LdoFindingsSummary

# Run each stack's terraform tests (mocked provider, no cloud credentials).
test:
    #!/usr/bin/env pwsh
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    foreach ($stack in Get-ChildItem -Path stacks -Directory) {
        $path = "stacks/$($stack.Name)"
        Write-Host "== $path =="
        terraform "-chdir=$path" init -backend=false -input=false | Out-Null
        terraform "-chdir=$path" test
        if ($LASTEXITCODE -ne 0) { throw "terraform test failed in $path." }
    }

# Plan a stack against the remote state. Example: just plan linux-vm
plan stack="linux-vm":
    just _run plan {{ stack }} {{ workspace }}

# Apply a stack (plans first). Example: just apply linux-vm
apply stack="linux-vm":
    just _run apply {{ stack }} {{ workspace }}

# The session opens as whoever gcloud is signed in as, and Ansible has to be on this machine
# (pipx install ansible-core). TF_VAR_configure=true does the same for any other recipe, such as
# e2e.
# Apply a stack and configure its VM with Ansible in the same run. Example: just configure linux-vm
configure stack="linux-vm":
    $env:TF_VAR_configure = 'true'; just _run apply {{ stack }} {{ workspace }}

# Destroy a stack. Example: just destroy linux-vm
destroy stack="linux-vm":
    just _run destroy {{ stack }} {{ workspace }}

# The destroy runs even if the apply fails, so nothing is left running to cost money.
# Apply a stack, then always destroy it in the same run. Example: just e2e linux-vm
e2e stack="linux-vm":
    just _run e2e {{ stack }} {{ workspace }}

# No external address, and no key kept: gcloud makes a key for the session in a temporary folder,
# OS Login forgets it ten minutes after it is registered, and the folder is deleted when the session
# ends. Run it after a plan or an apply of the stack, which is what points Terraform at the stack's
# state. Anything after the stack name is run on the VM.
# SSH to a stack's VM through Identity-Aware Proxy. Example: just ssh linux-vm uname -a
ssh stack="linux-vm" *command:
    #!/usr/bin/env pwsh
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $path = 'stacks/{{ stack }}'
    $name = terraform "-chdir=$path" output -raw instance_name 2>$null
    $zone = terraform "-chdir=$path" output -raw instance_zone 2>$null
    if (-not ($name -and $zone)) { throw "No instance in the state of $path. Run: just apply {{ stack }}" }
    $keys = Join-Path ([System.IO.Path]::GetTempPath()) "ldo-ssh-$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $keys | Out-Null
    $code = 1
    try {
        $arguments = @(
            'compute', 'ssh', $name, '--zone', $zone, '--tunnel-through-iap', '--quiet',
            '--ssh-key-file', (Join-Path $keys 'key'), '--ssh-key-expire-after', '10m'
        )
        $command = '{{ command }}'
        if ($command) { $arguments += @('--command', $command) }
        gcloud @arguments
        $code = $LASTEXITCODE
    }
    finally {
        Remove-Item -Recurse -Force $keys
    }
    exit $code

# Internal: run one Terraform operation against the remote backend, mirroring the action's engine.
_run op stack ws:
    #!/usr/bin/env pwsh
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    Import-Module LibreDevOpsHelpers -Force
    Set-LdoLogFormat -Format Text
    Set-LdoTraceContext -Generate
    Clear-LdoFinding

    $bucket = $env:GCP_TFSTATE_BUCKET
    if (-not $bucket) {
        throw 'Set GCP_TFSTATE_BUCKET (the value published by the organisation bootstrap).'
    }
    # The google provider reads the project from the environment, not from the gcloud configuration.
    if (-not $env:GOOGLE_PROJECT) { $env:GOOGLE_PROJECT = (gcloud config get-value project 2>$null) }
    if (-not $env:GOOGLE_PROJECT) {
        throw 'Set GOOGLE_PROJECT, or name a project with: gcloud config set project <id>.'
    }

    $path = 'stacks/{{ stack }}'
    # The name the terraform-gcp action builds for the same stack: <repository>-<stack path>.
    $prefix = 'gcp-orchestration-stacks-{{ stack }}'

    Invoke-LdoTerraformFmtCheck -CodePath $path
    Invoke-LdoTerraformInit -CodePath $path -InitArgs @(
        '-reconfigure',
        "-backend-config=bucket=$bucket",
        "-backend-config=prefix=$prefix"
    )
    Invoke-LdoTerraformWorkspaceSelect -CodePath $path -WorkspaceName '{{ ws }}'
    Invoke-LdoTerraformValidate -CodePath $path

    # Lint and scan gates run for plan and apply, not for a destroy teardown (matching the action).
    if ('{{ op }}' -ne 'destroy') {
        Invoke-LdoTfLint -CodePath $path
        Invoke-LdoTrivy -CodePath $path -ExtraArgs @('--skip-dirs', '**/.terraform/ansible')
    }

    switch ('{{ op }}') {
        'destroy' {
            Invoke-LdoTerraformPlanDestroy -CodePath $path
            Invoke-LdoTerraformDestroy -CodePath $path -SkipApprove
        }
        'e2e' {
            try {
                Invoke-LdoTerraformPlan -CodePath $path
                Show-LdoFindingsSummary
                Invoke-LdoTerraformApply -CodePath $path -SkipApprove
            }
            finally {
                # Always tear the stack down, even when the apply failed, so nothing lingers.
                Invoke-LdoTerraformPlanDestroy -CodePath $path
                Invoke-LdoTerraformDestroy -CodePath $path -SkipApprove
            }
        }
        default {
            Invoke-LdoTerraformPlan -CodePath $path
            Show-LdoFindingsSummary
            if ('{{ op }}' -eq 'apply') {
                Invoke-LdoTerraformApply -CodePath $path -SkipApprove
            }
        }
    }
