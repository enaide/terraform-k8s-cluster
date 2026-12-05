---
name: flujo-pr
description: Flujo completo de un cambio en este repositorio, desde la rama hasta el merge del PR y la etiqueta de versión, con paradas obligatorias para que el usuario apruebe. Solo lo lanza el usuario con /flujo-pr.
argument-hint: "<qué hay que cambiar>"
disable-model-invocation: true
---

# /flujo-pr

Cambio pedido: **$ARGUMENTS**

Si no hay cambio pedido (texto vacío), pregunta qué hay que cambiar y no hagas nada más.

Sigue estos pasos **en orden y sin saltarte ninguno**. Las reglas de `CLAUDE.md` siguen valiendo; este comando solo fija el orden.
En cada **🛑 PARADA** termina tu mensaje con la pregunta y espera la respuesta del usuario: no sigas aunque parezca obvio. Una aprobación vale solo para esa parada.
Si en cualquier paso algo falla o no cuadra con el plan, para, explica qué pasó con la salida real y propón cómo seguir.

## 1. Entender y planificar

1. Lee los archivos afectados. Busca con `grep -rn` todos los sitios donde se repite cada dato que vayas a cambiar (lista *Coherencia* de `CLAUDE.md`).
2. Comprueba el estado con `git status --short` y `git branch --show-current`. Si hay cambios sin guardar (aparte de `.vscode/`), para y pregunta qué hacer con ellos.
3. Presenta un **plan corto**:
   - **Objetivo:** una frase.
   - **Archivos que cambian:** uno por línea, con qué cambia.
   - **Datos repetidos que hay que actualizar:** o "ninguno".
   - **Validaciones:** las que harás en el paso 4.
   - **Qué no se podrá probar:** por ejemplo "sin clúster vivo".
   - **Riesgo o coste en AWS:** o "ninguno".
   - **Rama:** `<tipo>/<descripcion-corta>`, con tipo `feat`, `fix`, `docs`, `chore` o `refactor`.

   Si el cambio necesita levantar el clúster o tocar AWS, dilo en el plan: eso cuesta dinero y requiere una aprobación aparte.

🛑 **PARADA 1:** "¿Apruebas este plan?"

## 2. Crear la rama

```bash
git switch main && git pull --ff-only --prune
git switch -c <tipo>/<descripcion-corta>
```

## 3. Hacer los cambios

- Cambia solo lo que dice el plan. Si descubres algo más que habría que tocar, anótalo para el resumen final; no lo arregles por tu cuenta.
- Actualiza todos los datos repetidos que encontraste en el paso 1.
- Si el cambio crea algo fuera de Terraform (releases, PVC, discos, Gateway, HTTPRoute), comprueba que `scripts/k8s-teardown.sh` sepa borrarlo.

## 4. Validar

Ejecuta las validaciones de la sección *Validación antes de cada PR* de `CLAUDE.md` que apliquen:

- **Siempre:** `terraform fmt -check -recursive` y `terraform validate`.
- **Si tocas scripts:** ShellCheck. Compara con `main`: el cambio no debe añadir avisos nuevos.
- **Si tocas Helm:** `helm template` con el `custom-values.yaml` y la versión fijada del chart.

Después enseña `git status --short` y `git diff --stat`, y un resumen del `git diff` archivo por archivo. Guarda las salidas reales: van al *Plan de pruebas* del PR.

🛑 **PARADA 2:** "Validaciones: <resultado>. ¿Hago el commit con estos cambios?"

## 5. Commit

- Añade **solo** los archivos de la tarea, por nombre. Nunca `git add -A` ni `git add .`.
- No añadas nunca `.vscode/`, `terraform.tfvars`, `*.tfstate`, `tfplan` ni secretos.
- Mensaje en español:
  - el título igual que el del PR (ver [estilo-pr.md](estilo-pr.md));
  - una línea en blanco y, si hace falta, 1-3 líneas con el porqué;
  - termina con la línea `Co-Authored-By:` que indique Claude Code.

## 6. Preparar y publicar el PR

1. Escribe el título y el cuerpo siguiendo **[estilo-pr.md](estilo-pr.md)**. El cuerpo va en `.git/PR_BODY.md`.
2. Enseña al usuario el título y el cuerpo completos.

🛑 **PARADA 3:** "¿Hago push de la rama `<rama>` y creo el PR con este texto?"

```bash
git push -u origin <rama>
gh pr create --base main --title "<título>" --body-file .git/PR_BODY.md
```

Da el enlace del PR.

## 7. Revisión

- La revisión la hace el usuario. Si pide cambios, vuelve al paso 3 en la **misma rama**.
- Repite los pasos 4 y 5 con commits nuevos, sin reescribir los que ya están publicados.
- Después del push, actualiza el *Plan de pruebas* con `gh pr edit <n> --body-file .git/PR_BODY.md`.

## 8. Merge

Solo si el usuario te encarga fusionar **este** PR. Si no, el usuario lo fusiona y te avisa.

🛑 **PARADA 4:** "¿Fusiono el PR #<n> con rebase y borro la rama?"

```bash
gh pr merge <n> --rebase --delete-branch
```

Nunca uses squash ni merge commit.

## 9. Limpiar y cerrar

```bash
gh pr view <n> --json state -q .state          # debe decir MERGED
git switch main && git pull --ff-only --prune
git diff <rama> main --stat                     # vacío = el contenido ya está en main
git branch -D <rama>
rm -f .git/PR_BODY.md
```

El rebase cambia el identificador de los commits, así que `git branch -d` se niega. Usa `-D` **solo** si el `git diff` anterior sale vacío.

## 10. Etiqueta de versión

No toda fusión lleva etiqueta: la decide el usuario. Propón un número según la tabla *Etiquetas de versión* de `CLAUDE.md` (formato SemVer `vMAYOR.MENOR.PARCHE`):

- **Número propuesto:** `vMAYOR.MENOR.PARCHE`, partiendo de la última etiqueta (`git tag --sort=-creatordate | head -1`).
- **Por qué sube esa parte:** una frase.
- **Mensaje de la etiqueta:** qué cambia, en una línea.

🛑 **PARADA 5:** "¿Pongo la etiqueta `vMAYOR.MENOR.PARCHE` en `main` y la subo, o esperamos a juntar más PR?"

Si la aprueba:

```bash
git switch main && git pull --ff-only --prune
# Formato SemVer: vMAYOR.MENOR.PARCHE (ej. v2.1.0). Sin sufijo: la descripción va en -m.
git tag -a vMAYOR.MENOR.PARCHE -m "<qué cambia en esta versión>"
git tag -n1                                     # comprobar nombre y mensaje
git push origin vMAYOR.MENOR.PARCHE
git ls-remote --tags origin                     # la línea ^{} debe apuntar al último commit de main
```

Va directa a `main`, nunca en un PR: una etiqueta no cambia archivos, solo marca un commit.

## 11. Cerrar

- Resume qué quedó hecho y qué quedó pendiente: lo anotado en el paso 3 y las casillas `[ ]` del PR.
- Si aprendiste algo útil para futuras sesiones (una decisión del usuario o una trampa del proyecto), guárdalo en memoria.
