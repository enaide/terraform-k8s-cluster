#!/usr/bin/env bash
# Hook PreToolUse (Edit|Write|NotebookEdit) de Claude Code.
# Impide que Claude edite archivos del repositorio si la rama actual es main:
# primero hay que crear una rama de trabajo.
# Recibe por stdin el JSON de la herramienta. Sale con 2 para bloquear
# (Claude Code muestra el mensaje de stderr) y con 0 para permitir.
set -euo pipefail

file="$(jq -r '.tool_input.file_path // .tool_input.notebook_path // empty')"
[ -z "$file" ] && exit 0

repo="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || true)}"
[ -z "$repo" ] && exit 0

# Solo archivos dentro del repositorio (la memoria de Claude, el scratchpad, etc. quedan fuera).
case "$file" in
  "$repo"/*) ;;
  *) exit 0 ;;
esac

branch="$(git -C "$repo" branch --show-current 2>/dev/null || true)"
if [ "$branch" = "main" ]; then
  echo "Bloqueado: estás en la rama main. Crea una rama de trabajo antes de editar (git switch -c <rama>)." >&2
  exit 2
fi
exit 0
