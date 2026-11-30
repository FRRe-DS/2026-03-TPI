#!/usr/bin/env bash
# Ejecutar desde la raiz del repositorio en la instancia EC2.
set -euo pipefail
commit="${1:?Indicar el SHA completo del commit}"
[[ "$commit" =~ ^[0-9a-f]{40}$ ]]
test "$(git rev-parse HEAD)" = "$commit"
test -f deploy/.env
test -f deploy/compose.local.yml
export IMAGE_TAG="sha-${commit:0:7}"
compose=(docker compose -f deploy/compose.ambiente.yml -f deploy/compose.local.yml)
"${compose[@]}" config --quiet
"${compose[@]}" pull api m3-mock frontend
"${compose[@]}" up -d --wait --wait-timeout 240
curl --fail --silent --show-error http://127.0.0.1:8000/health/ready
"${compose[@]}" exec -T --interactive=false frontend wget -q -T 5 -O /dev/null http://127.0.0.1:8080/health/ready
printf '%s\n' "$IMAGE_TAG" > deploy/.deployed-image.tmp
mv deploy/.deployed-image.tmp deploy/.deployed-image
printf 'Despliegue completado: %s\n' "$IMAGE_TAG"
