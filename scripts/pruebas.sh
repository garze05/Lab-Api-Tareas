#!/usr/bin/env bash
# Ejecuta las pruebas, genera JUnit y exige al menos 80 % de cobertura.
set -euo pipefail
mkdir -p reportes

python -m pytest \
  --junitxml=reportes/junit.xml \
  --cov=app \
  --cov-report=term-missing \
  --cov-fail-under=80 \
  "$@"