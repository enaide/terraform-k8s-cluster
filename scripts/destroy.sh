#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# destroy.sh — Destruye el laboratorio completo, paso a paso y con controles.
#
# Es el paso 8 de docs/lab-k8s-mongodb-helm.md. Cada paso solo empieza si el
# anterior terminó bien:
#   ① Configuración: prefijo y región de las etiquetas de los discos
#      (k8s/aws-ebs-csi-driver/custom-values.yaml), comparados con Terraform
#   ② ¿Hay clúster?: si Terraform tiene el control plane, kubectl DEBE
#      apuntar a su IP actual y responder
#   ③ scripts/k8s-teardown.sh           (Helm, PVC y discos EBS)
#   ④ terraform destroy                 (+ estado vacío, 0 instancias y 0 balanceadores)
#   ⑤ scripts/k8s-teardown.sh --sweep-only  (barrido final de AWS)
#   ⑥ Limpieza local: /etc/hosts, tfplan y contexto minikube
#
# Es seguro repetirlo: si se para a mitad, corrige lo que indique y vuelve a
# ejecutarlo. Con el estado de Terraform vacío se saltan ③ y el destroy: solo
# comprueba que no quedan instancias y hace el barrido.
#
# Opciones:
#   --yes   no pide confirmaciones (terraform destroy -auto-approve y
#           k8s-teardown.sh --yes)
#
# Variables opcionales (por defecto):
#   K8S_CONTEXT (dev-k8s) · AWS_PROFILE (dev, el default de aws_profile)
#
# Código de salida: 0 si no queda nada en Terraform ni en AWS; 1 si algún
# paso falló o se paró. Si solo falla la limpieza local (⑥), sale ⚠️ en el
# resumen y el código sigue siendo 0.
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail

K8S_CONTEXT="${K8S_CONTEXT:-dev-k8s}"
AWS_PROFILE="${AWS_PROFILE:-dev}"
LAB_HOST="mongo-express.lab.local"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
TEARDOWN="$SCRIPT_DIR/k8s-teardown.sh"
EBS_VALUES="$REPO_ROOT/k8s/aws-ebs-csi-driver/custom-values.yaml"

ASSUME_YES=0
for arg in "$@"; do
  case "$arg" in
    --yes) ASSUME_YES=1 ;;
    -h | --help) sed -n '2,30p' "$0"; exit 0 ;;
    *) echo "❌ Opción desconocida: $arg (usa --help)" >&2; exit 2 ;;
  esac
done

for tool in terraform aws kubectl helm; do
  command -v "$tool" >/dev/null 2>&1 || { echo "❌ Falta '$tool' en el PATH" >&2; exit 2; }
done

# ── Utilidades ───────────────────────────────────────────────────────────────

tf() { terraform -chdir="$REPO_ROOT" "$@"; }
k() { kubectl --context "$K8S_CONTEXT" --request-timeout=20s "$@"; }

# Resumen final: una línea por paso
STEPS=()
record() { STEPS+=("$1  $2"); }

summary_and_exit() {
  local code="$1"
  echo
  echo "════════════════════════════════════════"
  echo "  Resumen"
  echo "════════════════════════════════════════"
  local s
  for s in "${STEPS[@]}"; do echo "  $s"; done
  echo "════════════════════════════════════════"
  exit "$code"
}

# Para el script con un mensaje y el resumen de lo hecho hasta ahora
stop() {
  record "❌" "$1"
  shift
  local line
  for line in "$@"; do echo "  ❌ $line" >&2; done
  summary_and_exit 1
}

# Lee una clave "  clave: valor" de custom-values.yaml. Exige una sola línea.
values_key() {
  local key="$1" matches
  matches=$(grep -E "^[[:space:]]+$key:[[:space:]]" "$EBS_VALUES" || true)
  if [[ $(grep -c . <<<"$matches") -ne 1 ]]; then
    return 1
  fi
  sed -E "s/^[[:space:]]+$key:[[:space:]]*//; s/[[:space:]]*(#.*)?$//; s/^\"(.*)\"$/\1/" <<<"$matches"
}

# Valor de una variable de Terraform (terraform.tfvars + defaults)
tf_var() { echo "var.$1" | tf console 2>/dev/null | tr -d '"'; }

YES_FLAG=()
((ASSUME_YES)) && YES_FLAG=(--yes)

echo "════════════════════════════════════════"
echo "  Destrucción del laboratorio"
echo "════════════════════════════════════════"

# ── ① Configuración ──────────────────────────────────────────────────────────
# Los discos llevan la etiqueta Project que pone el driver con
# custom-values.yaml: el barrido debe buscar ESE valor. Si no coincide con
# Terraform, alguno de los dos está mal y el barrido no encontraría los discos.
echo "▶ ① Configuración"

[[ -r "$EBS_VALUES" ]] || stop "① Configuración" "No se puede leer $EBS_VALUES"
PREFIX=$(values_key Project) ||
  stop "① Configuración" "No hay exactamente una línea 'Project:' en $EBS_VALUES"
REGION=$(values_key region) ||
  stop "① Configuración" "No hay exactamente una línea 'region:' en $EBS_VALUES"

TF_PREFIX=$(tf_var env_prefix)
TF_REGION=$(tf_var aws_region)
[[ -n "$TF_PREFIX" && -n "$TF_REGION" ]] ||
  stop "① Configuración" "No se pudieron leer env_prefix / aws_region con 'terraform console'" \
    "¿Falta 'terraform init' o terraform.tfvars?"

if [[ "$PREFIX" != "$TF_PREFIX" || "$REGION" != "$TF_REGION" ]]; then
  stop "① Configuración" \
    "No coinciden custom-values.yaml (Project=$PREFIX, region=$REGION)" \
    "y terraform.tfvars (env_prefix=$TF_PREFIX, aws_region=$TF_REGION)." \
    "Los discos llevan la etiqueta de custom-values.yaml: corrige el que esté mal."
fi
echo "  ✅ Prefijo $PREFIX · región $REGION · perfil $AWS_PROFILE"
record "✅" "① Configuración ($PREFIX · $REGION · $AWS_PROFILE)"

# Mismos valores para todas las llamadas a k8s-teardown.sh
export ENV_PREFIX="$PREFIX" AWS_REGION="$REGION" AWS_PROFILE K8S_CONTEXT

# ── ② ¿Hay clúster según Terraform? ──────────────────────────────────────────
echo
echo "▶ ② Estado de Terraform y acceso al clúster"

STATE=$(tf state list) || stop "② Estado" "No se pudo leer el estado de Terraform (credenciales o backend)"
STATE_COUNT=$(grep -c . <<<"$STATE" || true)

if ((STATE_COUNT == 0)); then
  echo "  ✅ Estado vacío: no hay nada que destruir con Terraform"
  record "⏭" "② Sin recursos en Terraform: se saltan ③ y el destroy"
  CLUSTER=0
elif grep -qx 'aws_instance.control_plane' <<<"$STATE"; then
  CLUSTER=1
  # setup-kubeconfig.sh deja el contexto en ~/.kube/<contexto>.conf y exporta
  # KUBECONFIG solo en la shell. Sin él, kubectl no ve el contexto.
  if [[ -z "${KUBECONFIG:-}" && -f "$HOME/.kube/$K8S_CONTEXT.conf" ]]; then
    export KUBECONFIG="$HOME/.kube/config:$HOME/.kube/$K8S_CONTEXT.conf"
    echo "  · KUBECONFIG no estaba definido: se usa $KUBECONFIG"
  fi

  CP_IP=$(tf output -raw control_plane_public_ip 2>/dev/null || true)
  [[ -n "$CP_IP" ]] || stop "② Acceso" "Terraform tiene el control plane pero no el output control_plane_public_ip"

  CLUSTER_NAME=$(kubectl config view -o jsonpath="{.contexts[?(@.name==\"$K8S_CONTEXT\")].context.cluster}" 2>/dev/null || true)
  SERVER=$(kubectl config view -o jsonpath="{.clusters[?(@.name==\"$CLUSTER_NAME\")].cluster.server}" 2>/dev/null || true)
  if [[ "$SERVER" != "https://$CP_IP:6443" ]]; then
    stop "② Acceso" \
      "El contexto '$K8S_CONTEXT' apunta a '${SERVER:-<no existe>}', pero el control plane actual es https://$CP_IP:6443." \
      "Sin esto, el paso ③ no borraría los PVC. Ejecuta: source scripts/setup-kubeconfig.sh" \
      "y vuelve a lanzar este script. No se ha destruido nada."
  fi
  if ! k get --raw /readyz >/dev/null 2>&1; then
    stop "② Acceso" \
      "El API server https://$CP_IP:6443 no responde." \
      "Revisa el clúster antes de destruir (los discos de los PVC solo se borran con él vivo). No se ha destruido nada."
  fi
  echo "  ✅ $STATE_COUNT recursos en Terraform y el contexto '$K8S_CONTEXT' responde en $CP_IP"
  record "✅" "② Clúster vivo y kubectl apuntando a $CP_IP"
else
  CLUSTER=0
  echo "  ⚠️  $STATE_COUNT recursos en Terraform, pero sin control plane: no hay clúster que limpiar"
  record "⏭" "② Sin control plane: se salta ③"
fi

# ── ③ Limpiar lo que Terraform no controla ───────────────────────────────
if ((CLUSTER)); then
  echo
  echo "▶ ③ — scripts/k8s-teardown.sh"
  if "$TEARDOWN" "${YES_FLAG[@]}"; then
    record "✅" "③ Teardown de Kubernetes y AWS"
  else
    stop "③ Teardown" \
      "k8s-teardown.sh terminó con error: queda algo por limpiar (ver arriba)." \
      "NO se ejecuta terraform destroy. Corrige el problema y repite este script."
  fi
fi

# ── ④ terraform destroy ──────────────────────────────────────────────────
if ((STATE_COUNT > 0)); then
  echo
  echo "▶ ④ — terraform destroy"
  DESTROY_ARGS=()
  ((ASSUME_YES)) && DESTROY_ARGS=(-auto-approve)
  if ! tf destroy "${DESTROY_ARGS[@]}"; then
    stop "④ terraform destroy" "terraform destroy falló o se canceló. Repite este script."
  fi

  # Si no se puede leer el estado, parar: un fallo no equivale a "vacío".
  STATE_AFTER=$(tf state list) ||
    stop "④ Verificación" "No se pudo leer el estado de Terraform tras el destroy (credenciales o backend). Repite este script."
  LEFT=$(grep -c . <<<"$STATE_AFTER" || true)
  ((LEFT == 0)) || stop "④ Verificación" "Quedan $LEFT recursos en el estado de Terraform (terraform state list)"
  record "✅" "④ terraform destroy (estado vacío)"
fi

# Instancias del laboratorio vivas (etiqueta Name, como en la guía, paso 1.3). Se
# comprueba siempre: también detecta instancias que Terraform ya no conoce.
INSTANCES=$(aws ec2 describe-instances --profile "$AWS_PROFILE" --region "$REGION" \
  --filters "Name=tag:Name,Values=$PREFIX-*" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
  --query "Reservations[].Instances[].InstanceId" --output text) ||
  stop "④ Instancias" "No se pudo consultar EC2"
if [[ -n "$INSTANCES" ]]; then
  stop "④ Instancias" "Siguen vivas instancias $PREFIX-*: $INSTANCES"
fi
echo "  ✅ Ninguna instancia $PREFIX-* viva"
record "✅" "④ 0 instancias $PREFIX-*"

# Balanceadores del laboratorio (Classic y ELBv2): cobran por hora. El CLB lo
# borra terraform destroy; esto detecta uno que Terraform ya no conoce.
LBS=$(
  aws elb describe-load-balancers --profile "$AWS_PROFILE" --region "$REGION" \
    --query "LoadBalancerDescriptions[?starts_with(LoadBalancerName, '$PREFIX-')].LoadBalancerName" --output text &&
    aws elbv2 describe-load-balancers --profile "$AWS_PROFILE" --region "$REGION" \
      --query "LoadBalancers[?starts_with(LoadBalancerName, '$PREFIX-')].LoadBalancerName" --output text
) || stop "④ Balanceadores" "No se pudo consultar Elastic Load Balancing"
LBS=$(xargs <<<"$LBS")
if [[ -n "$LBS" ]]; then
  stop "④ Balanceadores" "Siguen vivos balanceadores $PREFIX-*: $LBS"
fi
echo "  ✅ Ningún balanceador $PREFIX-* vivo"
record "✅" "④ 0 balanceadores $PREFIX-*"

# ── ⑤ Barrido final de AWS ───────────────────────────────────────────────
echo
echo "▶ ⑤ — scripts/k8s-teardown.sh --sweep-only"
SWEEP_OK=1
if "$TEARDOWN" --sweep-only "${YES_FLAG[@]}"; then
  record "✅" "⑤ Barrido: nada pendiente en AWS"
else
  SWEEP_OK=0
  record "❌" "⑤ Barrido: quedan discos o snapshots (repite con --yes)"
fi

# ── ⑥ Limpieza local ─────────────────────────────────────────────────────
echo
echo "▶ ⑥ — Limpieza local"
LOCAL_OK=1

if grep -q "$LAB_HOST" /etc/hosts 2>/dev/null; then
  if sudo sed -i "/$LAB_HOST/d" /etc/hosts; then
    echo "  ✅ $LAB_HOST quitado de /etc/hosts"
  else
    LOCAL_OK=0
    echo "  ⚠️  No se pudo editar /etc/hosts: sudo sed -i '/$LAB_HOST/d' /etc/hosts"
  fi
fi

if [[ -f "$REPO_ROOT/tfplan" ]]; then
  rm -f "$REPO_ROOT/tfplan"
  echo "  ✅ tfplan borrado (plan de un clúster que ya no existe)"
fi

if kubectl config get-contexts minikube >/dev/null 2>&1; then
  kubectl config use-context minikube >/dev/null && echo "  ✅ Contexto activo: minikube"
fi

if ((LOCAL_OK)); then
  record "✅" "⑥ Limpieza local"
else
  record "⚠️ " "⑥ Limpieza local incompleta (/etc/hosts)"
fi

((SWEEP_OK)) && summary_and_exit 0
summary_and_exit 1
