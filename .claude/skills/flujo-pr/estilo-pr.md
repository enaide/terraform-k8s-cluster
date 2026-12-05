# Estilo de los PR de este repositorio

Manifiesto de cómo se escribe un PR aquí. Lo aplica el comando `/flujo-pr` y sirve igual para un PR abierto a mano.
El esqueleto vacío está en `.github/pull_request_template.md`. Modelo de referencia: el PR #22.

## Título

- En español, empieza con un verbo en presente: *Añade*, *Corrige*, *Separa*, *Mueve*, *Quita*, *Actualiza*.
- Dice **qué cambia**, no cómo se hizo: "Añade un Classic Load Balancer delante de ingress-nginx".
- Sin punto final, sin prefijos (`feat:`, `fix:`) y sin el número del PR.
- El primer commit lleva el mismo título.

## Secciones, en este orden

### `## Resumen` (siempre)

- Una viñeta por archivo o grupo de archivos: "`archivo`: qué cambia".
- Si cambia un comportamiento, di el **antes** y el **después**: "Antes abría 30000-32767 a `0.0.0.0/0`".
- La documentación va en una sola viñeta al final: "Documentación: README, guía del laboratorio, …".

### `## Por qué …` (solo si hubo una decisión)

- El título dice la decisión: "## Por qué Classic y no NLB ni ALB".
- Cada alternativa, en una viñeta con el motivo real. Si se probó, va la fecha y el error o la salida exacta entre comillas invertidas.
- Si la solución tiene un límite (sirve para el laboratorio, no para producción), se dice aquí.

### `## Coste` (solo si cambia lo que se paga en AWS)

- Cada precio con su fuente y su fecha: "(`aws pricing`, eu-south-2, 2026-12-04)".
- Lo que no se comprobó lleva ⚠️ y dice qué falta: "⚠️ … precio sin comprobar".

### `## Plan de pruebas` (siempre)

- Una checklist:
  - `- [x]` = probado. Lleva la salida real (`63 to add`, `404`, `Success!`) y, si fue un despliegue, la fecha.
  - `- [ ]` = **no** probado. Se queda en la lista para que se vea qué falta; nunca se borra.
- Orden: primero las comprobaciones locales (fmt, validate, ShellCheck, helm template), después las de AWS o el clúster.
- Si el cambio solo toca documentación o configuración de Claude Code, dilo: "Sin cambios en la infraestructura: no aplica `terraform plan`".

### Firma (siempre, última línea)

```
🤖 Generated with [Claude Code](https://claude.com/claude-code)
```

## Reglas de redacción

- Frases cortas y directas. Sin relleno ni adjetivos de venta ("robusto", "mejorado", "potente").
- **Ningún dato sin fuente:** cifras, versiones, precios y salidas salen de un comando o de un archivo. Lo no comprobado lleva ⚠️.
- Nombres de archivos, recursos, comandos y valores, entre comillas invertidas.
- Las fechas en formato `AAAA-MM-DD`.
- Nada de secretos: ni contraseñas, ni IP privadas, ni datos personales.
- Si el PR deja algo pendiente a propósito, dilo en el *Resumen* o como `[ ]` en las pruebas.

## Cómo se publica

Escribe el cuerpo en un archivo UTF-8 y pásalo con `--body-file`, nunca con `--body "$(cat <<EOF…)"`: así no se rompen las tildes ni los símbolos (→, ⚠️).

```bash
gh pr create --base main --title "<título>" --body-file .git/PR_BODY.md
gh pr edit <n> --body-file .git/PR_BODY.md     # para actualizarlo después
```

`.git/PR_BODY.md` está dentro de `.git/`, así que git nunca lo sube.
