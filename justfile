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
        Invoke-LdoTrivy -CodePath $path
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

# Destroy a stack. Example: just destroy linux-vm
destroy stack="linux-vm":
    just _run destroy {{ stack }} {{ workspace }}

# Apply a stack then always destroy it in the same run (destroy even if the apply fails), so
# nothing is left running to cost money. Example: just e2e linux-vm
e2e stack="linux-vm":
    just _run e2e {{ stack }} {{ workspace }}

# SSH to the stack's VM through Identity-Aware Proxy: no external address, no stored key. Anything
# after the stack name is run on the VM. Example: just ssh linux-vm uname -a
ssh stack="linux-vm" *command:
    #!/usr/bin/env pwsh
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $path = 'stacks/{{ stack }}'
    $name = terraform "-chdir=$path" output -raw instance_name
    $zone = terraform "-chdir=$path" output -raw instance_zone
    if (-not ($name -and $zone)) { throw "No instance in the state of $path. Run: just apply {{ stack }}" }
    $command = '{{ command }}'
    if ($command) {
        gcloud compute ssh $name --zone $zone --tunnel-through-iap --command $command
    } else {
        gcloud compute ssh $name --zone $zone --tunnel-through-iap
    }
    exit $LASTEXITCODE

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
        Invoke-LdoTrivy -CodePath $path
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
