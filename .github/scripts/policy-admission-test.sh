#!/usr/bin/env bash
# Checks the Kyverno policy against a running cluster (kubectl's current
# context) with server-side dry runs, so no tested image is started:
#   - a mirrored image is admitted, by tag and by digest
#   - images under the same path are rejected, each by the rule it breaks:
#     one without any attestation, and one with Red Hat's but without a VSA
#   - an image outside the mirror is not affected by the policy
#   - a VSA signed by a run in another repository is rejected. We have no such
#     VSA, so a copy of the policy that expects another repository checks ours.
# The images are tested in a new pod and as a debug container (an ephemeral
# container, as `kubectl debug` adds it) in an existing one. The existing pod
# is created for real, but a scheduling gate keeps it from starting.
set -uo pipefail

POLICY="${POLICY:-verify-hummingbird-mirror}"
ADMIT_IMAGE="${ADMIT_IMAGE:-ghcr.io/curantes/hummingbird-mirror/core-runtime:latest}"
CONTROL_IMAGE="${CONTROL_IMAGE:-registry.k8s.io/pause:3.10}"

REPO="${ADMIT_IMAGE%:*}"
DIGEST="$(docker buildx imagetools inspect "$ADMIT_IMAGE" --format '{{json .Manifest}}' | jq -r '.digest')"
if [[ ! "$DIGEST" =~ ^sha256:[0-9a-f]{64}$ ]]; then
  echo "Cannot resolve the digest of $ADMIT_IMAGE"
  exit 1
fi
# Both rejected images come with the mirrored one. They are referenced by
# digest, because the policy also rejects a tag it can't resolve.
#
# The cosign signature artifact has no attestation of its own.
UNSIGNED_DIGEST="$(docker buildx imagetools inspect "$REPO:sha256-${DIGEST#sha256:}.sig" --format '{{json .Manifest}}' | jq -r '.digest')"
# Red Hat attests every platform image, but only the index gets a VSA.
UNAPPROVED_DIGEST="$(docker buildx imagetools inspect --raw "$REPO@$DIGEST" \
  | jq -r 'first(.manifests[] | select(.platform.architecture == "amd64")) | .digest')"
for digest in "$UNSIGNED_DIGEST" "$UNAPPROVED_DIGEST"; do
  if [[ ! "$digest" =~ ^sha256:[0-9a-f]{64}$ ]]; then
    echo "Cannot resolve the images for the rejection tests of $ADMIT_IMAGE"
    exit 1
  fi
done

FAILED=0
DEBUG_POD=policy-test-debug
# Name of the policy copy that expects another repository, and of the only
# namespace it applies to
OTHER_REPO=policy-test-other-repo
# The ways to use an image, as server-side dry runs
in_pod() { # in_pod <image>
  kubectl run policy-test --image="$1" --restart=Never --dry-run=server -o name
}
in_other_repo_namespace() { # in_other_repo_namespace <image>
  kubectl run policy-test --namespace "$OTHER_REPO" --image="$1" --restart=Never --dry-run=server -o name
}
in_debug_container() { # in_debug_container <image>
  # The request `kubectl debug` sends; that command has no dry run.
  local pod
  pod="$(kubectl get pod "$DEBUG_POD" -o json)" || return 1
  jq --arg image "$1" '.spec.ephemeralContainers = [{name: "debugger", image: $image}]' <<< "$pod" \
    | kubectl replace --raw "/api/v1/namespaces/$(jq -r '.metadata.namespace' <<< "$pod")/pods/$DEBUG_POD/ephemeralcontainers?dryRun=All" -f - \
    | jq -r '"\(.kind)/\(.metadata.name)"'
}

expect_admitted() { # expect_admitted <in_pod|in_debug_container> <description> <image>
  local use="$1"
  shift
  # The first verification fetches signatures and the Sigstore trust root
  # and can exceed the webhook timeout, so retry.
  for attempt in 1 2 3; do
    if OUT="$("$use" "$2" 2>&1)"; then
      echo "ok   - $1: admitted $2"
      return 0
    fi
    echo "       attempt $attempt: $OUT"
    sleep 10
  done
  echo "FAIL - $1: $2 was rejected"
  FAILED=$((FAILED + 1))
}

expect_rejected() { # expect_rejected <in_pod|in_debug_container> <description> <image> <message of the rule>
  local use="$1"
  shift
  # Retried like above: a timeout also rejects the image, but not by the rule.
  for attempt in 1 2 3; do
    if OUT="$("$use" "$2" 2>&1)"; then
      echo "FAIL - $1: $2 was admitted"
      FAILED=$((FAILED + 1))
      return 0
    fi
    if grep -qF "Policy $POLICY failed: $3" <<< "$OUT"; then
      echo "ok   - $1: $POLICY rejected $2: $3"
      return 0
    fi
    echo "       attempt $attempt: $OUT"
    sleep 10
  done
  echo "FAIL - $1: $2 was rejected, but not with '$3'"
  FAILED=$((FAILED + 1))
}

check_images() { # check_images <in_pod|in_debug_container>
  echo "== ${1//_/ }"
  expect_admitted "$1" "mirrored image by tag" "$ADMIT_IMAGE"
  expect_admitted "$1" "mirrored image by digest" "$REPO@$DIGEST"
  expect_rejected "$1" "image without Red Hat's SBOM attestation" "$REPO@$UNSIGNED_DIGEST" \
    "The image has no SBOM attestation signed with a trusted Red Hat release key."
  expect_rejected "$1" "image with Red Hat's SBOM attestation but no VSA" "$REPO@$UNAPPROVED_DIGEST" \
    "The image has no verification summary attestation signed by the verify-promote workflow on main."
  expect_admitted "$1" "image outside the mirror (policy does not apply)" "$CONTROL_IMAGE"
}

check_images in_pod

# Created after the first checks, when the policy webhook is known to answer
cleanup() {
  kubectl delete pod "$DEBUG_POD" --ignore-not-found --wait=false > /dev/null
  kubectl delete imagevalidatingpolicy "$OTHER_REPO" --ignore-not-found --wait=false > /dev/null
  kubectl delete namespace "$OTHER_REPO" --ignore-not-found --wait=false > /dev/null
}
trap cleanup EXIT
if ! kubectl create -f - << EOF
apiVersion: v1
kind: Pod
metadata:
  name: $DEBUG_POD
spec:
  schedulingGates:
    - name: policy-test/never-start
  containers:
    - name: main
      image: $CONTROL_IMAGE
EOF
then
  echo "Cannot create the pod for the debug container tests"
  exit 1
fi

check_images in_debug_container

echo "== signing repository"
# Fails if the policy has no repository to replace.
if ! kubectl create namespace "$OTHER_REPO" \
  || ! kubectl get imagevalidatingpolicy "$POLICY" -o json \
    | jq --arg name "$OTHER_REPO" '
        {apiVersion, kind, metadata: {name: $name}, spec}
        | .spec.matchConstraints.namespaceSelector = {matchLabels: {"kubernetes.io/metadata.name": $name}}
        | (.spec.attestors[] | select(.name == "mirrorWorkflow") | .cosign.keyless.additionalExtensions.githubWorkflowRepository)
          |= (if . then "example/other-repo" else error("the policy does not check the repository") end)' \
    | kubectl create -f - \
  || ! kubectl wait --for='jsonpath={.status.conditionStatus.ready}=true' --timeout=120s "imagevalidatingpolicy/$OTHER_REPO"
then
  echo "FAIL - cannot create the policy copy that expects another repository"
  FAILED=$((FAILED + 1))
else
  # The API server takes a moment to use a new webhook and admits the image
  # until then. Wait up to two minutes; if it is still admitted after that,
  # the check below fails.
  for _ in $(seq 1 24); do
    in_other_repo_namespace "$REPO@$DIGEST" > /dev/null 2>&1 || break
    sleep 5
  done
  POLICY="$OTHER_REPO" expect_rejected in_other_repo_namespace "VSA signed by a run in another repository" "$REPO@$DIGEST" \
    "The image has no verification summary attestation signed by the verify-promote workflow on main."
fi

if [ "$FAILED" -gt 0 ]; then
  echo "$FAILED admission check(s) failed"
  exit 1
fi
echo "All admission checks passed"
