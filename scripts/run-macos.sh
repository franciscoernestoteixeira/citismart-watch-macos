#!/bin/bash
# Compila, substitui a instância em execução e abre o app.
# Uso: ./scripts/run-macos.sh [--icon-cache]
#   --icon-cache  reinicia o Finder para atualizar o ícone do .app
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != "Darwin" ]]; then echo 'Execute em um Mac.' >&2; exit 1; fi

RESET_ICON_CACHE=0
for arg in "$@"; do
  case "$arg" in
    --icon-cache) RESET_ICON_CACHE=1 ;;
    *) echo "Argumento desconhecido: $arg" >&2; exit 1 ;;
  esac
done

./scripts/build-macos.sh

APP="dist/CITSmart Watch.app"

# Sem isso fica mais de um ícone na barra de menus a cada execução.
if pkill -x CITSmartWatch 2>/dev/null; then
  echo "Instância anterior encerrada."
  sleep 1
fi

if [[ "$RESET_ICON_CACHE" -eq 1 ]]; then
  touch "$APP"
  killall Finder 2>/dev/null || true
  echo "Cache de ícone do Finder reiniciado."
fi

open "$APP"
echo "Aberto: $APP"
