#!/usr/bin/env bash
set -euo pipefail

environment=${1:?environment required}
image_name=${2:?image name required}
digest=${3:?image digest required}

case "$environment" in
  staging) namespace=collector-stg ;;
  prod) namespace=collector-prod ;;
  *) echo "Unsupported environment: $environment" >&2; exit 1 ;;
esac

case "$image_name" in
  collector-catalog-api) service=catalog-api ;;
  collector-frontend) service=frontend ;;
  collector-moderation-worker) service=moderation-worker ;;
  *) echo "Unsupported image: $image_name" >&2; exit 1 ;;
esac

if [[ ! "$digest" =~ ^sha256:[a-f0-9]{64}$ ]]; then
  echo "Invalid image digest" >&2
  exit 1
fi

values=(-f "charts/values-$service.yaml")
if [ "$environment" = prod ]; then
  values+=(-f "charts/environments/prod/$service.yaml")
fi

helm upgrade --install "$service" charts/collector-service \
  --namespace "$namespace" "${values[@]}" \
  --set-string "image.digest=$digest" --history-max 10

expected="europe-west1-docker.pkg.dev/collector-project-stg/collector/$image_name@$digest"
actual=$(kubectl -n "$namespace" get deployment "$image_name" \
  -o "jsonpath={.spec.template.spec.containers[?(@.name=='$image_name')].image}")
if [ "$actual" != "$expected" ]; then
  echo "Deployment image does not match the promoted digest" >&2
  exit 1
fi

echo "::notice::Desired deployment submitted; readiness is not verified here because the cluster can be scaled to zero outside working hours."
