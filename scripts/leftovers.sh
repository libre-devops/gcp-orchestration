#!/usr/bin/env bash
# Lists what is left in the Google Cloud project the caller is signed in to: first what is billed
# while it exists, then what is billed but already set to end by itself, then what a destroyed stack
# should have taken with it. It only reads. The project id, the project number and the caller's own
# identity are not printed, only kinds, names and counts.
#
# Usage: leftovers.sh [location ...]    default: every Cloud KMS location. Only Cloud KMS is listed
#                                       by location; every other list covers the whole project.
# Environment:
#   GCP_TFSTATE_BUCKET   the Terraform state bucket: expected, so not reported as a leftover, and
#                        read for state files that still hold resources
#   GCP_SERVICE_ACCOUNT  the pipeline's service account: expected, so not reported
# Exit:  0 nothing billed is left, 1 something billed is left, 2 a listing could not be read
set -u -o pipefail

locations=("$@")

project=$(gcloud config get-value project 2>/dev/null)
[ -n "${project}" ] || { echo "No project: sign in, then gcloud config set project <id>." >&2; exit 2; }
number=$(gcloud projects describe "${project}" --format='value(projectNumber)' 2>/dev/null)
[ -n "${number}" ] || { echo "The project could not be read: is the caller signed in?" >&2; exit 2; }
caller=$(gcloud auth list --filter=status:ACTIVE --format='value(account)' 2>/dev/null | head -n 1)
state_bucket=${GCP_TFSTATE_BUCKET:-}
pipeline_account=${GCP_SERVICE_ACCOUNT:-}

work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT
found="${work}/found"
: > "${found}"

# Takes the project id and number out of whatever passes through.
scrub() {
  sed -e "s/${project}/<project>/g" -e "s/${number}/<number>/g"
}

enabled=$(gcloud services list --enabled --format='value(config.name)' 2>/dev/null) || {
  echo "The enabled APIs could not be read." >&2
  exit 2
}

# has <api>: whether the API is enabled. A service whose API is off holds nothing.
has() {
  grep -qx "$1" <<< "${enabled}"
}

# row <billed|ending|free> <label> <gcloud arguments...>: one line for each thing found.
row() {
  local kind=$1 label=$2 out
  shift 2
  if ! out=$(gcloud "$@" 2>/dev/null); then
    echo "unread|${label}|" >> "${found}"
    return 0
  fi
  out=$(printf '%s\n' "${out}" | sed -E '/^[[:space:]]*$/d' | tr '\t' ' ' | scrub)
  [ -z "${out}" ] && return 0
  printf '%s\n' "${out}" | while IFS= read -r line; do echo "${kind}|${label}|${line}" >> "${found}"; done
}

if has compute.googleapis.com; then
  row billed "VM instance" compute instances list --format='value(name,machineType.basename(),status,zone.basename())'
  row billed "Disk" compute disks list --format='value(name,sizeGb,type.basename(),zone.basename())'
  row billed "Snapshot" compute snapshots list --format='value(name,diskSizeGb)'
  row billed "Image" compute images list --no-standard-images --format='value(name,diskSizeGb)'
  row billed "External address" compute addresses list --filter='addressType=EXTERNAL' --format='value(name,status,region.basename())'
  row billed "Cloud NAT gateway" compute routers list --filter='nats:*' --format='value(nats[].name.list(),name,region.basename())'
  row billed "Forwarding rule" compute forwarding-rules list --format='value(name,loadBalancingScheme,region.basename())'
  row billed "VPN tunnel" compute vpn-tunnels list --format='value(name,region.basename())'
  row free "Cloud Router without a gateway" compute routers list --filter='-nats:*' --format='value(name,region.basename())'
  row free "Internal address" compute addresses list --filter='addressType=INTERNAL' --format='value(name,status,region.basename())'
  row free "Network" compute networks list --format='value(name)'
  row free "Firewall rule" compute firewall-rules list --format='value(name,network.basename())'
fi

if has secretmanager.googleapis.com; then
  row billed "Secret" secrets list --format='value(name.basename())'
fi

if has storage.googleapis.com; then
  if ! buckets=$(gcloud storage buckets list --format='value(name)' 2>/dev/null); then
    echo "unread|Bucket|" >> "${found}"
  else
    for bucket in ${buckets}; do
      [ "${bucket}" = "${state_bucket}" ] && continue
      echo "billed|Bucket|$(printf '%s' "${bucket}" | scrub)" >> "${found}"
    done
  fi
fi

# A state file that still holds resources means a stack or a test was not destroyed. Only the name
# of the file and a count are printed: a state file can hold secrets, so it is parsed, never shown.
if [ -n "${state_bucket}" ]; then
  if ! states=$(gcloud storage ls "gs://${state_bucket}/**" 2>/dev/null | grep -E '\.tfstate$'); then
    states=""
  fi
  for state in ${states}; do
    count=$(gcloud storage cat "${state}" 2>/dev/null | python3 -I -c 'import json, sys; print(len(json.load(sys.stdin).get("resources", [])))' 2>/dev/null) || count="unread"
    if [ "${count}" = "unread" ]; then
      echo "unread|State file|" >> "${found}"
    elif [ "${count}" -gt 0 ]; then
      echo "free|State file that still holds resources|${state#"gs://${state_bucket}/"} ${count}" >> "${found}"
    fi
  done
fi

if has iam.googleapis.com; then
  if ! accounts=$(gcloud iam service-accounts list --format='value(email)' 2>/dev/null); then
    echo "unread|Service account|" >> "${found}"
  else
    for account in ${accounts}; do
      case "${account}" in
        "${caller}" | "${pipeline_account}") continue ;;
        *-compute@developer.gserviceaccount.com | *@appspot.gserviceaccount.com | *@cloudservices.gserviceaccount.com) continue ;;
      esac
      echo "free|Service account|${account%%@*}" >> "${found}"
    done
  fi
fi

# Cloud KMS: a key version is billed while it is enabled, disabled or waiting to be destroyed, and
# not once it is destroyed. One waiting to be destroyed ends by itself, so it is listed apart with
# its date. A key ring with nothing live in it costs nothing and can be deleted by hand.
sweep_kms_location() {
  local location=$1 file="${work}/kms-$1" rings ring keys key versions live
  : > "${file}"
  if ! rings=$(gcloud kms keyrings list --location "${location}" --format='value(name.basename())' 2>/dev/null); then
    echo "unread|KMS key ring in ${location}|" >> "${file}"
    return 0
  fi
  for ring in ${rings}; do
    live=0
    keys=$(gcloud kms keys list --location "${location}" --keyring "${ring}" --format='value(name.basename())' 2>/dev/null) || {
      echo "unread|KMS key in ${ring}|" >> "${file}"
      continue
    }
    for key in ${keys}; do
      versions=$(gcloud kms keys versions list --location "${location}" --keyring "${ring}" --key "${key}" \
        --format='value(name.basename(),state,destroyTime)' 2>/dev/null) || {
        echo "unread|KMS key version of ${key}|" >> "${file}"
        continue
      }
      while IFS=$'\t' read -r version state destroy_time; do
        [ -z "${version}" ] && continue
        case "${state}" in
          DESTROYED) ;;
          DESTROY_SCHEDULED)
            live=$((live + 1))
            echo "ending|KMS key version waiting to be destroyed|${ring} ${key} version ${version} ends ${destroy_time} ${location}" >> "${file}"
            ;;
          *)
            live=$((live + 1))
            echo "billed|KMS key version|${ring} ${key} version ${version} ${state} ${location}" >> "${file}"
            ;;
        esac
      done <<< "${versions}"
    done
    [ "${live}" -eq 0 ] && echo "free|KMS key ring with nothing live in it|${ring} ${location}" >> "${file}"
  done
}

if has cloudkms.googleapis.com; then
  if [ ${#locations[@]} -eq 0 ] || [ "${locations[0]}" = "all" ]; then
    mapfile -t locations < <(gcloud kms locations list --format='value(locationId)' 2>/dev/null | sort)
  fi
  if [ ${#locations[@]} -eq 0 ]; then
    echo "unread|KMS locations|" >> "${found}"
  else
    for location in "${locations[@]}"; do
      sweep_kms_location "${location}" &
      # Eight at a time: enough to be quick, few enough to stay inside the API's rate limit.
      while [ "$(jobs -rp | wc -l)" -ge 8 ]; do wait -n; done
    done
    wait
    cat "${work}"/kms-* 2>/dev/null | scrub >> "${found}"
  fi
fi

# print <kind> <heading>: the rows of one kind under a heading, and how many there were.
print() {
  local kind=$1 heading=$2 rows
  rows=$(grep "^${kind}|" "${found}" | cut -d'|' -f2- | sort | sed -e 's/|/: /' -e 's/: $//')
  [ -z "${rows}" ] && return 1
  printf '\n%s\n' "${heading}"
  printf '%s\n' "${rows}" | sed 's/^/  /'
  return 0
}

billed=0
unread=0
print billed "Billed while it exists:" && billed=1
print ending "Billed for now, and already set to end by itself:" || true
print free "No charge, but a destroyed stack should have taken it along:" || true
print unread "Could not be read:" && unread=1

if [ "${billed}" -eq 0 ]; then
  printf '\nNothing that is billed while it exists is left.\n'
fi
[ "${unread}" -eq 1 ] && exit 2
[ "${billed}" -eq 1 ] && exit 1
exit 0
