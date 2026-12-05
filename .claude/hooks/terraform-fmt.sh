#!/usr/bin/env bash
# Hook PostToolUse (Edit|Write) de Claude Code.
# Después de que Claude cambie un archivo .tf, le aplica terraform fmt.
# Nunca bloquea: si terraform no está o falla, solo avisa por stderr.
set -uo pipefail

file="$(jq -r '.tool_response.filePath // .tool_input.file_path // empty')"
case "$file" in
  *.tf) ;;
  *) exit 0 ;;
esac
[ -f "$file" ] || exit 0

if ! command -v terraform >/dev/null 2>&1; then
  echo "Aviso: terraform no está en el PATH; no se aplicó terraform fmt a $file" >&2
  exit 0
fi

terraform fmt "$file" >/dev/null || echo "Aviso: terraform fmt falló en $file (¿error de sintaxis?)" >&2
exit 0
