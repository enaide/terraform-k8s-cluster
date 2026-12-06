# CLAUDE.md

Instrucciones para Claude Code en este repositorio. Se cargan al empezar cada sesión.
El detalle técnico (versiones, variables, arquitectura) está en `README.md`: **ese es la fuente de verdad**. Aquí solo van las reglas de trabajo y lo que no se debe romper.

## Qué es el proyecto

Laboratorio de aprendizaje (nivel inicial-medio) de un clúster Kubernetes con kubeadm en AWS, hecho con Terraform:

- **3 nodos EC2 Spot:** 1 control-plane y 2 workers.
- **Arranque de los nodos:** scripts en S3 y coordinación entre nodos por SSM Parameter Store.
- **Red del clúster:** Calico con VXLAN.
- **Entrada:** un Classic Load Balancer delante de un Gateway (Gateway API v1.6.3 con NGINX Gateway Fabric).
- **Laboratorio con Helm:** MariaDB 12.3 LTS (mariadb-operator), phpMyAdmin y el EBS CSI driver.

Por ser un laboratorio, las explicaciones y los cambios deben ser sencillos. Nada avanzado salvo que haga falta.

## Datos fijos del entorno

- **Región y perfil:** `eu-south-2`, perfil de AWS CLI `dev`.
- **Estado de Terraform:** backend S3 `devops-myapp-bucket`, con `use_lockfile`. Ese bucket no lo crea ni lo destruye este proyecto.
- **Contexto de kubectl:** `dev-k8s`. Lo configura `scripts/setup-kubeconfig.sh` y convive con minikube.
- **Cuenta AWS en plan Free:** no permite NLB y un ALB exige dos subredes. Por eso se usa un **Classic LB** (`clb.tf`). No propongas NLB ni ALB sin avisar de esto.
- **Firewall de los workers:**
  - el NodePort del Gateway (30080/30443) solo acepta tráfico del SG del CLB (regla `worker_nodeport`);
  - el rango 30000-32767 está cerrado.
- **Cluster apagado:** el clúster normalmente está destruido. Crearlo cuesta dinero (Spot + CLB): no lo levantes sin pedirlo.

## Mapa rápido

| Qué | Dónde |
|---|---|
| Infraestructura | `*.tf` en la raíz (`main.tf` red, `instances.tf`, `iam.tf`, `security_group*.tf`, `clb.tf`, `s3_scripts.tf`, `locals.tf`, `wait.tf`, `outputs.tf`) |
| Arranque de nodos | `scripts/bootstrap.sh.tpl` → `scripts/init.sh` → `scripts/common/0[1-5]-*.sh` y `scripts/{control-plane,worker}/06-*.sh` |
| Plantillas con variables de Terraform | `05-kubernetes.sh` y los dos `06-*.sh` (usan `${var}` de `templatefile()`) |
| Scripts locales | `wait-for-cluster.sh`, `setup-kubeconfig.sh`, `k8s-teardown.sh`, `destroy.sh` |
| Valores de Helm | `k8s/<chart>/custom-values.yaml`. La cabecera de cada uno lleva el chart, la versión fijada y el comando de instalación |
| Guía del laboratorio | `docs/lab-k8s-mariadb-gateway.md` |
| Diagramas | `docs/arquitectura-infraestructura.drawio`. **Antes de dibujar, lee `docs/guia-estilos-diagramas.md` y `docs/paleta-estilos.drawio`** |

## Reglas de trabajo (obligatorias)

1. **Nunca edites en `main`.** Crea una rama antes (`git switch -c <tipo>/<descripcion>`). Un hook lo bloquea.
2. **Commits y PR en español.**
3. **Los PR se fusionan con rebase:** `gh pr merge <n> --rebase --delete-branch`, nunca squash.
   - Solo fusiona Claude cuando el usuario le encarga el flujo completo de ese PR.
   - Después: `git switch main && git pull --ff-only --prune` y borrar la rama local. El rebase cambia los identificadores de los commits: usa `git branch -D` solo si `git diff <rama> main` sale vacío.
4. **No subas** `.vscode/`, `terraform.tfvars`, `*.tfstate`, `tfplan`, `RUNBOOK-k8s-lab.md` ni `docs/guia-flujo-git-pr-roles.md` (están en `.gitignore`; son locales).
5. **Contraseñas y claves:** nunca en archivos. mariadb-operator genera las de MariaDB en Secrets (`generate: true`), phpMyAdmin las pide en su login y la clave TLS del Gateway se crea con `openssl` + `kubectl` (paso 4.3 de la guía), firmada por una CA local cuya clave vive solo en `~/.local/share/lab-k8s-ca/` del PC (`docs/certificados-https.md`).
6. **No inventes:**
   - todo dato sale de los archivos o de la salida real de un comando;
   - lo no comprobado se marca con ⚠️;
   - lo probado en un despliegue real se marca como *validado* con su fecha (formato `AAAA-MM-DD`).
7. **Acciones irreversibles o hacia fuera**: `terraform apply/destroy`, `scripts/destroy.sh`, `git push` (también el de una etiqueta), `gh pr merge`, `helm install/uninstall`, `kubectl apply/delete` y cambios en AWS. Para todas ellas, confirma antes con el usuario salvo que te haya encargado ese flujo. `.claude/settings.json` las deja en modo "preguntar".

## Etiquetas de versión

Formato **SemVer**: `vMAYOR.MENOR.PARCHE` (ej. `v2.1.0`). Sirve para cualquier cambio, no solo de stack.

| Sube… | Cuándo | Desde `v2.0.0` |
|---|---|---|
| MAYOR | Cambia cómo se usa el laboratorio y lo anterior deja de valer (stack nuevo, pasos de la guía que cambian de raíz, variables de Terraform renombradas o quitadas) | `v3.0.0` |
| MENOR | Se añade algo y lo anterior sigue igual (una aplicación, un script, un paso de la guía, una variable con valor por defecto) | `v2.1.0` |
| PARCHE | Se arregla algo sin añadir nada (fallo en un script, versión de parche de una imagen, correcciones en la guía) | `v2.0.1` |

- **Cuándo:** después del merge y solo si el usuario la aprueba; no toda fusión lleva etiqueta. Va directa sobre el último commit de `main`, nunca en un PR.
- **Sin sufijo en el nombre** (en SemVer un guion significa versión preliminar): la descripción va en el mensaje.
- **Siempre se sube:** una etiqueta solo local no sirve. Comprobar con `git ls-remote --tags origin`.
- **Etiquetas antiguas:** `v1.0-mongodb-ingress` y `v2.0-mariadb-gateway` usan el formato anterior. No se renombran (ya están publicadas). La siguiente parte de `v2.0.0`.

```bash
# Formato SemVer: vMAYOR.MENOR.PARCHE (ej. v2.1.0). Sin sufijo: la descripción va en -m.
git switch main && git pull --ff-only --prune
git tag -a vMAYOR.MENOR.PARCHE -m "<qué cambia en esta versión>"
git push origin vMAYOR.MENOR.PARCHE
git ls-remote --tags origin        # la línea ^{} debe apuntar al último commit de main
```

## Coherencia: qué revisar cuando cambias algo

**Cada dato tiene una sola fuente; el resto de documentos enlaza a ella.** No copies versiones, fechas de validación ni explicaciones largas en otra sección: pon un enlace. Si cambias un dato, busca dónde aparece (`grep -rn`) y actualiza las pocas copias que quedan a propósito:

- **Número de recursos de Terraform:** el README (*Inicio rápido*, `Plan: 63 to add`) y la guía (pasos 1.1, 1.2 y 8: `63 to add`, `63 added`, `63 destroyed`). El paso 1.1 lleva además el desglose (53 de base + …). Si añades o quitas recursos, actualiza el número y el desglose.
- **`env_prefix` y `aws_region`:** también aparecen como valores fijos en `k8s/aws-ebs-csi-driver/custom-values.yaml` (`region` y la etiqueta `Project`). `destroy.sh` se para si no coinciden con `terraform.tfvars`.
- **Versiones:** fuente única, la tabla *Versiones y compatibilidad* del README. Copias necesarias: las insignias de la cabecera del README, la cabecera del archivo de `k8s/` correspondiente y los comandos de la guía que llevan la versión (`--version`, URL de los CRD, nombre de imagen).
- **Estructura del repositorio:** el árbol del README, si añades o mueves archivos.
- **Estado de validación:** fuente única, la columna *Estado* y la nota *Stack actual* de *Versiones y compatibilidad* del README, más la fila *Validado* de la cabecera de la guía. En los pasos de la guía solo se marca `(validado)` en la salida esperada concreta.
- **Por qué Classic y no NLB/ALB:** fuente única, la cabecera de `clb.tf` (resumen en la guía, paso 0).
- **Cómo se destruye todo:** fuente única, la guía (paso 8). El README solo enlaza.
- **Scripts de destrucción:** si un cambio crea algo fuera de Terraform (releases, PVC, discos, Gateway, HTTPRoute), `scripts/k8s-teardown.sh` debe saber borrarlo.

## Validación antes de cada PR

```bash
terraform fmt -check -recursive          # debe salir sin errores
terraform validate                       # "Success! The configuration is valid."
# ShellCheck no está en el PATH: se usa el binario de la extensión de VS Code
SC=$(ls ~/.vscode/extensions/timonwong.shellcheck-*/binaries/linux/x64/shellcheck | head -1)
"$SC" -x -f gcc scripts/*.sh scripts/*/*.sh .claude/hooks/*.sh
```

- **ShellCheck:** compara el resultado con el de `main`. El cambio no debe añadir avisos nuevos.
  - **Avisos conocidos que no son fallos:**
    - SC2154 en las plantillas (variables de `templatefile()`);
    - SC2329 (funciones de `trap`);
    - SC2317, SC2029, SC2001 y SC2269.
  - **Pendiente de decidir:** SC2034 (`line` sin usar en `k8s-teardown.sh`): se quita solo si se toca ese script por otro motivo.
- **Si el cambio toca Helm:** `helm template` con el `custom-values.yaml` y la versión fijada del chart.
- **En la descripción del PR:**
  - qué se probó y con qué salida;
  - qué **no** se probó, por ejemplo "sin probar en un clúster vivo".

## Automatismos de Claude Code en este repo

- **Comando `/flujo-pr <cambio>`** (`.claude/skills/flujo-pr/SKILL.md`): el flujo completo de un cambio, de la rama al merge y la etiqueta, con 5 paradas para que el usuario apruebe (plan, commit, push y PR, merge, etiqueta). Solo lo lanza el usuario.
- **Estilo de los PR:** `.claude/skills/flujo-pr/estilo-pr.md` (manifiesto) y `.github/pull_request_template.md` (esqueleto). Se aplica también a los PR fuera de `/flujo-pr`.

`.claude/settings.json` define:

- **Hook `bloquear-edicion-en-main.sh`:** impide que Claude edite archivos del repo estando en `main`.
- **Hook `terraform-fmt.sh`:** aplica `terraform fmt` a cada `.tf` que Claude cambia.
- **Permisos:**
  - los comandos de solo lectura (`git status/diff/log`, `terraform validate`, `kubectl get`, `helm template`...) no piden confirmación;
  - los destructivos o que publican, sí.

Ajustes personales que no deben subirse: `.claude/settings.local.json` (ignorado por git).
