#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# k8s-teardown.sh — Destruye lo que Terraform NO controla, sin dejar huérfanos.
#
# Los discos EBS de los PVC los crea el EBS CSI driver desde Kubernetes, no
# Terraform: `terraform destroy` no los conoce y quedarían cobrando.
#
# Orden obligatorio al terminar una sesión:
#   1. scripts/k8s-teardown.sh               (clúster vivo: limpia Kubernetes + barrido AWS)
#   2. terraform destroy
#   3. scripts/k8s-teardown.sh --sweep-only  (clúster destruido: barrido AWS final)
#
# Fases:
#   1. Kubernetes (si el contexto responde): borra phpMyAdmin, sus rutas y el
#      Gateway, desinstala las releases de Helm (MariaDB antes que su operador),
#      borra los PVC de discos EBS, espera a que el driver borre los discos y
#      desinstala el driver al final. Los CRD de Gateway API y los de NGINX
#      Gateway Fabric (*.gateway.nginx.org; Helm no borra los CRD de un chart)
#      se quedan: no crean nada en AWS y desaparecen con el clúster.
#   2. AWS (siempre): busca discos y snapshots con las etiquetas propias del
#      driver (Project=<ENV_PREFIX>, ManagedBy=aws-ebs-csi-driver) y borra los
#      que estén libres. Los discos raíz de Terraform no llevan esas etiquetas.
#
# Opciones:
#   --yes         no pide confirmación antes de borrar en AWS
#   --sweep-only  solo la fase 2 (para después de terraform destroy)
#
# Variables opcionales (por defecto):
#   K8S_CONTEXT (dev-k8s) · ENV_PREFIX (dev-k8s) · AWS_PROFILE (dev)
#   AWS_REGION (eu-south-2) · PV_WAIT_SECONDS (300)
#   ⚠️ ENV_PREFIX y AWS_REGION deben coincidir con terraform.tfvars y con
#   k8s/aws-ebs-csi-driver/custom-values.yaml; si los cambiaste, pásalos.
#
# Código de salida: 0 si no queda nada; 1 si queda algo por limpiar o no se
# pudo comprobar. Si una orden falla antes de terminar (kubectl, helm o aws),
# el script se corta con el código de esa orden y avisa con ❌. Con Ctrl+C
# también avisa y termina por la señal (130 en la terminal).
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail

K8S_CONTEXT="${K8S_CONTEXT:-dev-k8s}"
ENV_PREFIX="${ENV_PREFIX:-dev-k8s}"
export AWS_PROFILE="${AWS_PROFILE:-dev}"
export AWS_REGION="${AWS_REGION:-eu-south-2}"
PV_WAIT_SECONDS="${PV_WAIT_SECONDS:-300}"

LAB_NS="lab"
GATEWAY_NS="nginx-gateway"
OPERATOR_NS="mariadb-operator"
CSI_NS="kube-system"
CSI_DRIVER="ebs.csi.aws.com"
TAG_MANAGED_BY="aws-ebs-csi-driver"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

ASSUME_YES=0
SWEEP_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --yes) ASSUME_YES=1 ;;
    --sweep-only) SWEEP_ONLY=1 ;;
    -h | --help) sed -n '2,35p' "$0"; exit 0 ;;
    *) echo "❌ Opción desconocida: $arg (usa --help)" >&2; exit 2 ;;
  esac
done

# ── Utilidades ───────────────────────────────────────────────────────────────

# kubectl y helm SIEMPRE contra el contexto del laboratorio (nunca minikube).
k() { kubectl --context "$K8S_CONTEXT" --request-timeout=20s "$@"; }
h() { helm --kube-context "$K8S_CONTEXT" "$@"; }

confirm() {
  ((ASSUME_YES)) && return 0
  [[ -t 0 ]] || { echo "  (sin terminal interactiva: usa --yes para borrar)"; return 1; }
  local answer
  read -r -p "  $1 [s/N] " answer
  [[ "$answer" == [sS] ]]
}

for tool in aws kubectl helm; do
  command -v "$tool" >/dev/null 2>&1 || { echo "❌ Falta '$tool' en el PATH" >&2; exit 2; }
done

# PVs del driver EBS: "pv namespace/pvc reclaimPolicy" por línea
ebs_pvs() {
  k get pv -o jsonpath="{range .items[?(@.spec.csi.driver==\"$CSI_DRIVER\")]}{.metadata.name}{\" \"}{.spec.claimRef.namespace}{\"/\"}{.spec.claimRef.name}{\" \"}{.spec.persistentVolumeReclaimPolicy}{\"\\n\"}{end}"
}

# Número de PVs de EBS. Si kubectl falla, devuelve error: un fallo NO es "0".
count_ebs_pvs() {
  local out
  out=$(ebs_pvs) || return 1
  grep -c . <<<"$out" || true
}

helm_uninstall() {
  local ns="$1" release="$2"
  if h status "$release" -n "$ns" >/dev/null 2>&1; then
    h uninstall "$release" -n "$ns" --wait --timeout 5m >/dev/null
    echo "  ✅ helm uninstall $release ($ns)"
  else
    echo "  · $release no está instalado"
  fi
}

# Borra los objetos de un manifiesto de Gateway API solo si su tipo (CRD)
# existe: si no, `kubectl delete -f` falla con "no matches for kind" y set -e
# cortaría el script.
delete_gateway_manifest() {
  local file="$1" crd="$2" label="$3"
  if ! k get crd "$crd" >/dev/null 2>&1; then
    echo "  · $label: Gateway API no está instalado"
    return 0
  fi
  k delete -f "$REPO_ROOT/$file" --ignore-not-found --timeout=120s >/dev/null
  echo "  ✅ $label eliminado (si existía)"
}

# ── Fase 1: Kubernetes ───────────────────────────────────────────────────────

phase_kubernetes() {
  echo "▶ Fase 1/2 — Kubernetes (contexto $K8S_CONTEXT)"

  if ! kubectl config get-contexts "$K8S_CONTEXT" >/dev/null 2>&1 || ! k get --raw /readyz >/dev/null 2>&1; then
    echo "  ⚠️  El contexto '$K8S_CONTEXT' no responde."
    echo "     Si el clúster ya se destruyó es normal: se pasa al barrido de AWS."
    echo "     Si sigue vivo, ejecuta antes: source scripts/setup-kubeconfig.sh"
    return 0
  fi

  # 1. Aplicaciones (en orden inverso a la instalación)
  delete_gateway_manifest k8s/phpmyadmin/httproute.yaml httproutes.gateway.networking.k8s.io "Rutas HTTPRoute de phpMyAdmin"
  if k get namespace "$LAB_NS" >/dev/null 2>&1; then
    k delete -f "$REPO_ROOT/k8s/phpmyadmin/phpmyadmin.yaml" --ignore-not-found >/dev/null
    echo "  ✅ phpMyAdmin eliminado (si existía)"
  fi
  # MariaDB antes que su operador. Al borrar el recurso "MariaDB", Kubernetes
  # borra lo que cuelga de él (StatefulSet, Services, User, Grant, Database).
  # User, Grant y Database llevan un finalizer que solo quita el operador: hay
  # que esperar a que desaparezcan ANTES de desinstalarlo, o se quedan
  # atascados y bloquean el borrado de los CRD y del namespace.
  helm_uninstall "$LAB_NS" mariadb
  if k get crd users.k8s.mariadb.com >/dev/null 2>&1; then
    k wait --for=delete -n "$LAB_NS" --all --timeout=120s \
      users.k8s.mariadb.com grants.k8s.mariadb.com databases.k8s.mariadb.com >/dev/null
    echo "  ✅ Usuarios, permisos y bases de datos de MariaDB retirados por el operador"
  fi
  # El operador crea un ClusterRoleBinding "mariadb-lab-<id>:auth-delegator"
  # por cada MariaDB. Es de todo el clúster y su dueño vive en un namespace,
  # así que Kubernetes no lo borra en cascada: se borra aquí, por nombre.
  local crb
  while read -r crb; do
    [[ -z "$crb" ]] && continue
    k delete "$crb" --ignore-not-found >/dev/null
    echo "  ✅ ${crb#*/} eliminado"
  done < <(k get clusterrolebinding -o name | grep -E "^clusterrolebinding.rbac.authorization.k8s.io/mariadb-${LAB_NS}-[0-9a-f]+:auth-delegator$" || true)
  helm_uninstall "$OPERATOR_NS" mariadb-operator
  helm_uninstall "$OPERATOR_NS" mariadb-operator-crds
  # El Gateway antes que NGINX Gateway Fabric: así el controlador retira el
  # nginx y el Service NodePort que creó para él.
  delete_gateway_manifest k8s/nginx-gateway-fabric/gateway.yaml gateways.gateway.networking.k8s.io "Gateway lab-gateway"
  helm_uninstall "$GATEWAY_NS" ngf
  if k get namespace "$LAB_NS" >/dev/null 2>&1; then
    k delete -f "$REPO_ROOT/k8s/01-nginx-deployment/nginx.yaml" --ignore-not-found >/dev/null
    echo "  ✅ Deployment de prueba (nginx) eliminado"
  fi

  # 2. Services LoadBalancer: aquí no crean nada en AWS (no hay cloud
  #    provider), pero no deberían existir.
  local lbs
  lbs=$(k get svc -A -o jsonpath='{range .items[?(@.spec.type=="LoadBalancer")]}{.metadata.namespace}/{.metadata.name}{"\n"}{end}')
  if [[ -n "$lbs" ]]; then
    echo "  ⚠️  Services de tipo LoadBalancer (bórralos tú si no los esperabas):"
    echo "$lbs" | sed 's/^/     - /'
  fi

  # 3. PVC: helm uninstall NO borra los PVC de un StatefulSet. Se borran todos
  #    los PVC ligados a discos EBS (en cualquier namespace) y los de "lab".
  local pv claim policy
  while read -r pv claim policy; do
    [[ -z "$pv" ]] && continue
    k delete pvc -n "${claim%%/*}" "${claim##*/}" --ignore-not-found --wait=false >/dev/null
    echo "  ✅ PVC $claim borrado (PV $pv, reclaimPolicy $policy)"
  done < <(ebs_pvs)
  if k get namespace "$LAB_NS" >/dev/null 2>&1; then
    k delete pvc --all -n "$LAB_NS" --ignore-not-found --wait=false >/dev/null
  fi

  # 4. Esperar a que el driver borre los discos (necesita seguir instalado)
  #    Si la consulta falla ("?"), se sigue esperando y se vuelve a preguntar.
  local waited=0 remaining
  remaining=$(count_ebs_pvs) || remaining="?"
  while [[ "$remaining" == "?" ]] || ((remaining > 0)); do
    ((waited < PV_WAIT_SECONDS)) || break
    echo "  ⏳ PVs de EBS pendientes: $remaining (esperando ${waited}s/${PV_WAIT_SECONDS}s)"
    sleep 10
    waited=$((waited + 10))
    remaining=$(count_ebs_pvs) || remaining="?"
  done

  # PVs con reclaimPolicy Retain: el driver no borra su disco. Se elimina el
  # objeto PV y el disco lo borra el barrido de AWS (fase 2).
  while read -r pv claim policy; do
    [[ -z "$pv" ]] && continue
    if [[ "$policy" == "Retain" ]]; then
      k delete pv "$pv" --ignore-not-found >/dev/null
      echo "  ⚠️  PV $pv (Retain) eliminado; su disco se borra en la fase 2"
    fi
  done < <(ebs_pvs)

  # 5. El driver se desinstala el último, solo si ya no quedan discos suyos.
  #    Si no se puede comprobar, NO se desinstala: sin él, los PVC que queden
  #    ya no podrían borrar sus discos.
  if ! remaining=$(count_ebs_pvs); then
    K8S_INCOMPLETE=1
    echo "  ❌ No se pudieron consultar los PVs de EBS: NO se desinstala el driver." >&2
    echo "     Repite el script cuando el clúster responda." >&2
  elif ((remaining == 0)); then
    echo "  ✅ Sin PVs de EBS"
    helm_uninstall "$CSI_NS" aws-ebs-csi-driver
  else
    K8S_INCOMPLETE=1
    echo "  ❌ Quedan $remaining PVs de EBS: NO se desinstala el driver." >&2
    ebs_pvs | sed 's/^/     - /' >&2
  fi

  # 6. Namespaces del laboratorio
  for ns in "$LAB_NS" "$GATEWAY_NS" "$OPERATOR_NS"; do
    if k get namespace "$ns" >/dev/null 2>&1; then
      k delete namespace "$ns" --ignore-not-found --timeout=120s >/dev/null && echo "  ✅ Namespace $ns eliminado"
    fi
  done
}

# ── Fase 2: barrido de AWS ───────────────────────────────────────────────────

TAG_FILTERS=(
  "Name=tag:Project,Values=$ENV_PREFIX"
  "Name=tag:ManagedBy,Values=$TAG_MANAGED_BY"
)

list_volumes() {
  aws ec2 describe-volumes --filters "${TAG_FILTERS[@]}" \
    --query 'Volumes[].[VolumeId,State,Size]' --output text
}

list_snapshots() {
  aws ec2 describe-snapshots --owner-ids self --filters "${TAG_FILTERS[@]}" \
    --query 'Snapshots[].[SnapshotId,State]' --output text
}

phase_aws() {
  echo "▶ Fase 2/2 — Barrido de AWS ($AWS_PROFILE · $AWS_REGION · Project=$ENV_PREFIX)"

  local id state size vols snaps
  vols=$(list_volumes)
  if [[ -z "$vols" ]]; then
    echo "  ✅ Ningún disco EBS del driver"
  else
    # La lista entra por el fd 4: la entrada (fd 0) sigue siendo la terminal
    # y confirm puede preguntar.
    while read -r id state size <&4; do
      if [[ "$state" == "available" ]]; then
        echo "  · Disco huérfano $id (${size} GiB, $state)"
        if confirm "¿Borrar $id?"; then
          aws ec2 delete-volume --volume-id "$id"
          echo "  ✅ $id borrado"
        fi
      else
        echo "  ⚠️  Disco $id (${size} GiB) en estado '$state': sigue en uso."
        echo "     Repite el script con el clúster vivo (fase 1) o espera a que se libere."
      fi
    done 4<<<"$vols"
  fi

  snaps=$(list_snapshots)
  if [[ -z "$snaps" ]]; then
    echo "  ✅ Ningún snapshot del driver"
  else
    while read -r id state <&4; do
      echo "  · Snapshot $id ($state)"
      if confirm "¿Borrar $id?"; then
        aws ec2 delete-snapshot --snapshot-id "$id"
        echo "  ✅ $id borrado"
      fi
    done 4<<<"$snaps"
  fi
}

# ── Ejecución ────────────────────────────────────────────────────────────────

# Aviso si el script se corta antes del resumen final (set -e, Ctrl+C...).
# FINISHED=1 marca que el propio script ya ha dado su resultado. Se mantiene
# el código de salida de la orden que falló.
FINISHED=0
# El aviso va a una copia de la salida de errores original (fd 3): si el corte
# llega durante una orden con 2>/dev/null, el aviso no se pierde.
exec 3>&2
abort_message() {
  {
    echo
    echo "════════════════════════════════════════"
    echo "  ❌ El script se cortó antes de terminar ($1)."
    echo "     Lee el error de arriba, corrígelo y repite el script."
    echo "     No se puede afirmar que no quede nada en AWS."
    echo "════════════════════════════════════════"
  } >&3
}
on_exit() {
  local rc=$?
  ((rc == 0 || FINISHED)) && exit "$rc"
  # 130/143: una orden murió por Ctrl+C / kill y set -e cortó el script antes
  # de que se ejecutara on_signal (pasa dentro de $(...)). Se trata igual.
  case "$rc" in
    130) on_signal INT ;;
    143) on_signal TERM ;;
  esac
  abort_message "código $rc"
  exit "$rc"
}
# Ctrl+C y kill: se avisa y se vuelve a enviar la misma señal para morir por
# ella. Así quien lo llamó (destroy.sh) también se para, en vez de seguir
# como si fuera un error normal.
on_signal() {
  FINISHED=1
  abort_message "señal $1"
  trap - INT TERM EXIT
  kill -s "$1" "$$"
}
trap on_exit EXIT
trap 'on_signal INT' INT
trap 'on_signal TERM' TERM

echo "════════════════════════════════════════"
echo "  Limpieza fuera de Terraform — $ENV_PREFIX"
echo "════════════════════════════════════════"

# Se pone a 1 si la fase de Kubernetes no pudo terminar (PVs pendientes o sin
# poder consultarlos): el script acaba entonces con código 1 aunque AWS esté limpio.
K8S_INCOMPLETE=0

if ((SWEEP_ONLY)); then
  echo "▶ Fase 1/2 — omitida (--sweep-only)"
else
  phase_kubernetes
fi
echo
phase_aws

# Comprobación final (deleted / deleting ya no cuentan). Si la consulta a AWS
# falla, no se puede afirmar que no queda nada: código 1.
final_check_failed() {
  FINISHED=1
  echo
  echo "════════════════════════════════════════"
  echo "  ❌ No se pudo consultar AWS para la comprobación final: repite el script"
  echo "════════════════════════════════════════"
  exit 1
}
vols_out=$(list_volumes) || final_check_failed
snaps_out=$(list_snapshots) || final_check_failed
FINISHED=1
left_vols=$(awk '$2 != "deleted" && $2 != "deleting"' <<<"$vols_out" | grep -c . || true)
left_snaps=$(grep -c . <<<"$snaps_out" || true)
echo
echo "════════════════════════════════════════"
if ((left_vols == 0 && left_snaps == 0)); then
  if ((K8S_INCOMPLETE)); then
    echo "  ❌ AWS sin discos del driver, pero la fase de Kubernetes quedó incompleta (ver arriba)"
    echo "════════════════════════════════════════"
    exit 1
  fi
  echo "  ✅ Nada pendiente en AWS fuera de Terraform"
  echo "════════════════════════════════════════"
  exit 0
fi
echo "  ❌ Quedan $left_vols discos y $left_snaps snapshots"
echo "════════════════════════════════════════"
exit 1
