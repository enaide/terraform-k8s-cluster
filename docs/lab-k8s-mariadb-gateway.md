# Laboratorio — Deployment, MariaDB 12.3 LTS con operador (StatefulSet + EBS), Gateway API y phpMyAdmin

| Campo | Valor |
|---|---|
| Clúster | `dev-k8s` (kubeadm sobre EC2) · `eu-south-2a` · 1 control plane + 2 workers `c7i-flex.large` |
| Stack | Gateway API (canal Standard) con NGINX Gateway Fabric · MariaDB LTS con mariadb-operator · phpMyAdmin · AWS EBS CSI driver. Versiones: [README, Versiones y compatibilidad](../README.md#versiones-y-compatibilidad) y la cabecera de cada archivo de `k8s/` |
| Validado | Pasos 1-3: el 2026-12-04 y repetidos el 2026-12-05 (Kubernetes `v1.36.7`, Calico `v3.33.1`, kernel 6.12). Pasos 4-8: el 2026-12-05 en un clúster vivo, con dos instalaciones completas (*failover*, recuperación automática de réplicas, *switchover*, login de phpMyAdmin por `curl` y en el navegador, y `scripts/destroy.sh` completo). Conexión desde VS Code por `port-forward` (7.6) y caída real de un worker Spot con su recuperación: el 2026-12-06 ([recuperacion-caida-worker.md](recuperacion-caida-worker.md)) |
| ⚠️ Sin probar | El reparto automático de MariaDB entre workers (`topologySpreadConstraints`, añadido el 2026-12-06 y aún sin aplicar en un clúster). El certificado firmado por la CA local en el navegador (paso 7.5): probado solo en local el 2026-12-06; los pasos 4.3 y 7.3 sí están validados en el clúster el 2026-12-06 ([certificados-https.md](certificados-https.md#4-qué-se-ha-validado-y-qué-no)) |
| Requisito | [Inicio rápido del README](../README.md#inicio-rápido), pasos 1-3 (repositorio, credenciales y `terraform.tfvars`), y `terraform init`. El clúster se crea en el paso 1 de esta guía. Para el HTTPS sin aviso: la CA local creada e instalada una vez ([certificados-https.md](certificados-https.md), 3.1-3.2) |

> **Regla de oro:** los discos de MariaDB los crea Kubernetes, **no Terraform**, y `terraform destroy` **no los borra**. Al terminar, **siempre** ejecuta `scripts/destroy.sh` (paso 8). Hace en orden `scripts/k8s-teardown.sh` → `terraform destroy` → `scripts/k8s-teardown.sh --sweep-only`, y se para si un paso falla.

---

## Índice

0. [Mapa y prerrequisitos](#0-mapa-y-prerrequisitos)
1. [Desplegar la infraestructura](#1-desplegar-la-infraestructura)
2. [Prueba 1 — Deployment](#2-prueba-1--deployment)
3. [Almacenamiento — AWS EBS CSI driver](#3-almacenamiento--aws-ebs-csi-driver)
4. [Gateway API con NGINX Gateway Fabric](#4-gateway-api-con-nginx-gateway-fabric)
5. [MariaDB 12.3 con mariadb-operator (3 réplicas)](#5-mariadb-123-con-mariadb-operator-3-réplicas)
6. [Replicación, persistencia y failover](#6-replicación-persistencia-y-failover)
7. [phpMyAdmin](#7-phpmyadmin)
8. [Destrucción sin huérfanos](#8-destrucción-sin-huérfanos)
9. [Resolución de problemas](#9-resolución-de-problemas)
10. [Archivos del laboratorio y fuentes](#10-archivos-del-laboratorio-y-fuentes)

---

## 0. Mapa y prerrequisitos

**Recorrido de una petición a phpMyAdmin:**

```mermaid
flowchart LR
    U["Tu PC<br/>navegador / curl"] -->|"https://phpmyadmin.lab.local<br/>(puerto 443)"| CLB["Classic LB público<br/>(Terraform, clb.tf)<br/>80 → 30080 · 443 → 30443"]
    CLB --> SG["Regla worker_nodeport<br/>(SG de los workers)<br/>TCP 30080/30443<br/>solo desde el CLB"]
    SG --> NP["NodePort 30443<br/>en cualquier worker<br/>(kube-proxy)"]
    NP --> GW["Pod nginx del Gateway<br/>lab-gateway<br/>(abre el TLS)"]
    GW -->|"HTTPRoute<br/>host phpmyadmin.lab.local"| PMA["Service + pod<br/>phpmyadmin"]
    PMA -->|"3306"| PRI["Service<br/>mariadb-primary"]
    PRI --> M0["mariadb-0<br/>(primario)"]
    M0 -.->|"replicación"| M1["mariadb-1"]
    M0 -.->|"replicación"| M2["mariadb-2"]
    M0 --> P0[("PVC → EBS gp3 1 GiB")]
    M1 --> P1[("PVC → EBS gp3 1 GiB")]
    M2 --> P2[("PVC → EBS gp3 1 GiB")]
```

| Pieza | Por qué así |
|---|---|
| **Classic Load Balancer creado por Terraform** | El clúster es kubeadm, sin *cloud provider* de AWS: un Service `LoadBalancer` se quedaría en `<pending>`. Por eso el balanceador lo crea Terraform (`clb.tf`) y `terraform destroy` lo borra, sin scripts ni huérfanos |
| **Classic, no NLB ni ALB** | Probado el 2026-12-04 con esta cuenta (plan Free): el NLB lo rechaza AWS (`OperationNotPermitted`); el ALB exige subredes en dos zonas y la VPC tiene una; el Classic se permite con una subred y trabaja en TCP. AWS lo llama *"previous generation"*: vale para el laboratorio, no para producción |
| **Gateway API en lugar de Ingress** | Es la API oficial de Kubernetes que sucede a Ingress. Reparte el trabajo en tres recursos: `GatewayClass` (qué programa atiende el tráfico), `Gateway` (puertos y certificados) y `HTTPRoute` (a qué app va cada nombre). ingress-nginx se retiró en marzo de 2026 |
| **Gateway API v1.6.3** | Es la que usa NGINX Gateway Fabric 2.8.1. Por qué la 1.6 y no la 1.7: [README, Versiones y compatibilidad](../README.md#versiones-y-compatibilidad) |
| **NGINX Gateway Fabric** | La implementación de Gateway API de NGINX: mismo motor que ingress-nginx, pero mantenida. Tiene dos partes: un **controlador** que lee los recursos y un **nginx por Gateway** que atiende el tráfico |
| **Un solo CLB para todas las apps** | En modo TCP el CLB solo pasa el tráfico. Quien lee el nombre (`Host` en HTTP, SNI en HTTPS) y reparte a cada app es el Gateway. Las apps usan `ClusterIP` |
| **El Gateway usa NodePort** | El CLB entrega en los puertos 30080/30443 de los dos workers. Cada NodePort corresponde a un *listener* del Gateway (80 y 443) |
| **Entrada solo por el CLB** | La regla `worker_nodeport` abre **solo** 30080 y 30443, y **solo** al security group del CLB. Un `curl` directo a `<IP_worker>:30080` no responde (validado el 2026-12-04) |
| **HTTPS con una CA local** | El Gateway abre el HTTPS con un certificado que firmas en el paso 4.3 con tu propia autoridad (CA), instalada en tus navegadores: sin aviso de seguridad y sin dominio. La CA solo puede firmar nombres `lab.local`. Ninguna clave se guarda en el repositorio. Detalles y opción futura con cert-manager: [certificados-https.md](certificados-https.md). phpMyAdmin solo se sirve por HTTPS: el HTTP redirige |
| **mariadb-operator** | Un programa dentro del clúster que hace de administrador de bases de datos: a partir de un recurso `MariaDB` crea el StatefulSet, configura la replicación y, si cae el primario, promueve una réplica. Usa la imagen **oficial** de MariaDB (con parches), no la de Bitnami |
| **MariaDB 12.3 LTS** | Versión con soporte largo: la primera del nuevo modelo en el que cada `.3` es LTS. Fechas de soporte: [README, Versiones y compatibilidad](../README.md#versiones-y-compatibilidad) |
| **MariaDB nunca se expone** | Solo tiene Services `ClusterIP`. Desde internet solo se llega a phpMyAdmin, por HTTPS y con login |
| **EBS CSI driver** | Sin *cloud provider*, Kubernetes no sabe crear discos en AWS. Este driver lo hace |

**Coste** (precios consultados el 2026-11-25 en `eu-south-2a`; el Spot cambia a diario):

| Concepto | USD/h |
|---|---|
| 3 × `c7i-flex.large` Spot (0,0311 c/u) | 0,0933 |
| 3 IPv4 públicas (0,005 c/u) | 0,0150 |
| 3 discos raíz gp3 de 12 GB (0,088 USD/GB-mes) | 0,0043 |
| 3 PVC gp3 de 1 GiB | 0,0004 |
| Classic Load Balancer (`aws pricing`, 2026-12-04) | 0,0280 + tráfico (0,008 por GB, casi nada en el laboratorio) |
| ⚠️ IPv4 públicas del CLB: `dig` devolvió **2** el 2026-12-04 (0,005 c/u; se supone que se cobran como las demás, sin comprobar) | 0,0100 |
| **Total aproximado** | **≈ 0,151** (sesión de 5 h ≈ 0,76) |

**Prerrequisitos** (en tu PC, dentro de `terraform-bootcamp/`):

```bash
helm version --short
```
```bash
ls ~/.local/share/lab-k8s-ca/
```
| Esperado | Si no |
|---|---|
| `v4.x` | Instala Helm 4 |
| `rootCA-key.pem  rootCA.pem` | La CA local no existe: créala e instálala una vez ([certificados-https.md](certificados-https.md), 3.1-3.2). Se hace sin clúster |

Repositorio de Helm del EBS CSI driver (una sola vez; `update` también arregla los índices viejos de otros repositorios):
```bash
helm repo add aws-ebs-csi-driver https://kubernetes-sigs.github.io/aws-ebs-csi-driver
```
```bash
helm repo update
```
> Los charts de NGINX Gateway Fabric (`oci://ghcr.io/nginx/charts/…`) y de mariadb-operator (`oci://ghcr.io/mariadb-operator/charts/…`) se descargan por OCI y no necesitan `repo add`.

---

## 1. Desplegar la infraestructura

Lo que el laboratorio necesita de AWS **ya está en el código** (tabla de abajo). En cada sesión solo hay que planificar y aplicar (1.1 y 1.2).

| Archivo | Cambio | Por qué |
|---|---|---|
| `iam.tf` | `aws_iam_role_policy_attachment.worker_ebs_csi` → `AmazonEBSCSIDriverPolicyV2`, **solo en el rol de los workers** | El controlador del driver crea, adjunta y borra discos. Corre solo en los workers porque no tolera el *taint* del control plane. La política V2 solo puede gestionar volúmenes con `ebs.csi.aws.com/cluster=true`, así que no puede borrar los discos raíz |
| `instances.tf` | `metadata_options` (IMDSv2 `required`, `http_put_response_hop_limit = 2`) en todas las instancias | Los pods del driver están a un salto de la máquina y necesitan el servicio de metadatos |
| `clb.tf`, `security_group.tf` y `security_group_rules.tf` | Classic Load Balancer público con listeners TCP 80 → 30080 y 443 → 30443 hacia los dos workers. La regla `worker_nodeport` solo abre 30080/30443 al security group del CLB | Una sola entrada para todas las apps, que Terraform crea y borra. Nadie puede saltarse el CLB entrando por la IP de un worker |
| `variables.tf` | `worker_instance_type = "c7i-flex.large"` (4 GB), valor por defecto | Con `t3.small` (2 GB) no caben con margen 3 réplicas de base de datos + Gateway + operador + driver. Medido el 2026-12-05 con todo el laboratorio: el worker más cargado (2 réplicas de MariaDB) pedía 1000 Mi de *requests* (26 %) y sumaba 3168 Mi de *limits* (85 %); el otro, 488 Mi (13 %) y 1344 Mi (36 %) |

> ⚠️ **Si cambias `env_prefix` o `aws_region`** en `terraform.tfvars`, cambia también `dev-k8s` y `eu-south-2` en `k8s/aws-ebs-csi-driver/custom-values.yaml` (`region` y la etiqueta `Project`) y pasa `ENV_PREFIX` / `AWS_REGION` a `scripts/k8s-teardown.sh`. Si no, el barrido del paso 8 no encuentra los discos y siguen cobrando. `scripts/destroy.sh` compara los dos ficheros y se para, sin destruir nada, si no coinciden.

**1.1 · Planificar** (con el clúster destruido)
```bash
terraform plan -out=tfplan
```
| Esperado | Si no |
|---|---|
| `Plan: 63 to add, 0 to change, 0 to destroy.` (53 de base + la política del EBS CSI + 2 reglas de Typha + 7 del CLB: el balanceador, su SG, 4 reglas y la regla `worker_nodeport`, que pasa de 1 a 2; comprobado con `terraform plan` el 2026-12-04) e `instance_type = "c7i-flex.large"` ×3 | `change`/`destroy` → quedaba estado de un despliegue anterior: `terraform destroy` y vuelve a planificar |

**1.2 · Aplicar y conectar kubectl**
```bash
terraform apply tfplan
```
```bash
source scripts/setup-kubeconfig.sh
```
```bash
kubectl config current-context
```
```bash
kubectl get nodes
```
| Esperado | Si no |
|---|---|
| `Apply complete! Resources: 63 added` y `✅ CLÚSTER LISTO` (validado el 2026-12-04) | — |
| `terraform output clb_dns_name` muestra `dev-k8s-clb-….eu-south-2.elb.amazonaws.com` | — |
| Contexto `dev-k8s` y 3 nodos `Ready` | Contexto distinto: repite `source scripts/setup-kubeconfig.sh` en esta terminal |

**1.3 · Comprobar IMDS** (opcional)
```bash
aws ec2 describe-instances --profile dev --region eu-south-2 \
  --filters "Name=tag:Name,Values=dev-k8s-*" "Name=instance-state-name,Values=running" \
  --query "Reservations[].Instances[].[Tags[?Key=='Name']|[0].Value,InstanceType,MetadataOptions.HttpTokens,MetadataOptions.HttpPutResponseHopLimit]" \
  --output table
```
| Esperado (validado) |
|---|
| Los 3 nodos con `c7i-flex.large · required · 2` |

---

## 2. Prueba 1 — Deployment

Manifiesto propio: `k8s/01-nginx-deployment/nginx.yaml` (Deployment de 3 réplicas con recursos y *probes*, más un Service ClusterIP).

**2.1 · Crear el namespace y aplicar**
```bash
kubectl create namespace lab
```
```bash
kubectl apply -f k8s/01-nginx-deployment/nginx.yaml
```
```bash
kubectl -n lab rollout status deploy/nginx --timeout=120s
```
```bash
kubectl -n lab get pods -o wide
```
| Esperado | Por qué |
|---|---|
| `successfully rolled out` y 3 pods `Running` repartidos entre `worker-1` y `worker-2` | El *scheduler* no usa el control plane (tiene *taint*) |

> El namespace no va dentro del manifiesto a propósito: así `kubectl delete -f` nunca puede borrar `lab`, donde luego vivirá MariaDB.

**2.2 · Escalar**
```bash
kubectl -n lab scale deploy/nginx --replicas=5
```
```bash
kubectl -n lab get deploy nginx
```
| Esperado |
|---|
| `READY 5/5` |

**2.3 · Actualización progresiva (*rolling update*)**
```bash
kubectl -n lab set image deploy/nginx nginx=nginx:1.28-alpine
```
```bash
kubectl -n lab rollout status deploy/nginx --timeout=180s
```
```bash
kubectl -n lab rollout history deploy/nginx
```
| Esperado | Por qué |
|---|---|
| Revisiones `1` y `2` | Con `maxUnavailable: 1` / `maxSurge: 1` los pods se sustituyen de uno en uno, sin cortar el servicio |

**2.4 · Volver atrás (*rollback*)**
```bash
kubectl -n lab rollout undo deploy/nginx
```
```bash
kubectl -n lab get deploy nginx -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
```
| Esperado | Nota |
|---|---|
| `nginx:1.27-alpine` | Aparece un *warning* sobre `last-applied-configuration`. Es normal: `undo` cambia el Deployment sin pasar por el archivo. En un proyecto real, el *rollback* se hace volviendo a aplicar la versión anterior del YAML desde git |

**2.5 · Autocuración**
Borra el primer pod de la lista:
```bash
POD=$(kubectl -n lab get pods -l app=nginx -o jsonpath='{.items[0].metadata.name}'); echo "$POD"
```
```bash
kubectl -n lab delete pod "$POD" --wait=false
```
```bash
kubectl -n lab get pods -l app=nginx
```
| Esperado |
|---|
| De nuevo 5 pods `Running`, uno con `AGE` de pocos segundos: el ReplicaSet repone el que falta |

**2.6 · Probar el Service por DNS interno**
```bash
kubectl -n lab run curl-test --rm -i --restart=Never --image=busybox:1.36 -- wget -qO- -T 5 http://nginx
```
| Esperado |
|---|
| HTML con `<title>Welcome to nginx!</title>` |

**2.7 · Limpiar la prueba** (el namespace `lab` se queda)
```bash
kubectl delete -f k8s/01-nginx-deployment/nginx.yaml
```

---

## 3. Almacenamiento — AWS EBS CSI driver

Valores: `k8s/aws-ebs-csi-driver/custom-values.yaml`.

| Valor | Qué hace |
|---|---|
| `controller.region: eu-south-2` | Región fija |
| `controller.replicaCount: 1` | Ahorra memoria (de serie son 2) |
| `controller.extraVolumeTags` | Etiqueta **cada disco** con `Project=dev-k8s` y `ManagedBy=aws-ebs-csi-driver`. El script de destrucción busca los huérfanos por estas etiquetas |
| `storageClasses` → `gp3` | StorageClass **por defecto**: gp3, cifrada, `WaitForFirstConsumer` (el disco se crea en la AZ del pod), `reclaimPolicy: Delete` (al borrar el PVC se borra el disco) y ampliable |

**3.1 · Instalar**
```bash
helm upgrade --install aws-ebs-csi-driver aws-ebs-csi-driver/aws-ebs-csi-driver \
  --kube-context dev-k8s --namespace kube-system --version 2.68.1 \
  -f k8s/aws-ebs-csi-driver/custom-values.yaml --wait
```
El chart muestra notas sobre las políticas V2 y las imágenes `-fips`. Son informativas: ya usamos la V2.

**3.2 · Comprobar**
```bash
kubectl -n kube-system get pods -l app.kubernetes.io/name=aws-ebs-csi-driver -o wide
```
```bash
kubectl get storageclass
```
| Esperado (validado) | Por qué |
|---|---|
| 1 `ebs-csi-controller-…` `5/5` en un **worker** y 3 `ebs-csi-node-…` `3/3`, uno por nodo | El agente de nodo tolera todos los *taints* y lee los metadatos por IMDS (log: `Retrieved metadata from IMDS`) |
| `gp3 (default)   ebs.csi.aws.com   Delete   WaitForFirstConsumer   true` | StorageClass creada por el chart |

**3.3 · Prueba rápida de disco** (opcional, ~1 min)
```bash
kubectl -n lab create -f - <<'EOF'
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: pvc-test}
spec: {accessModes: [ReadWriteOnce], resources: {requests: {storage: 1Gi}}}
---
apiVersion: v1
kind: Pod
metadata: {name: pvc-test}
spec:
  containers:
  - name: app
    image: busybox:1.36
    command: ["sh", "-c", "echo hola > /data/f && cat /data/f && sleep 3600"]
    volumeMounts: [{name: d, mountPath: /data}]
  volumes: [{name: d, persistentVolumeClaim: {claimName: pvc-test}}]
EOF
```
```bash
kubectl -n lab wait pod/pvc-test --for=condition=Ready --timeout=180s
```
```bash
kubectl -n lab get pvc pvc-test
```
```bash
aws ec2 describe-volumes --profile dev --region eu-south-2 \
  --filters Name=tag:Project,Values=dev-k8s Name=tag:ManagedBy,Values=aws-ebs-csi-driver \
  --query "Volumes[].[VolumeId,Size,VolumeType,Encrypted,State]" --output table
```
| Esperado (validado) |
|---|
| PVC `Bound` de `1Gi` en `gp3` y, en AWS, un volumen `1 · gp3 · True · in-use` con las etiquetas `Project`, `ManagedBy` y `ebs.csi.aws.com/cluster=true` |

Borrar la prueba y comprobar que el disco desaparece de AWS:
```bash
kubectl -n lab delete pod pvc-test
```
```bash
kubectl -n lab delete pvc pvc-test
```
```bash
kubectl get pv
```
| Esperado (validado) |
|---|
| `No resources found` y, en AWS, el volumen ya no existe (`InvalidVolume.NotFound`) |

> El driver tarda unos segundos en borrar el disco (validado: 20-30 s). Si `kubectl get pv` todavía muestra el PV, espera y repítelo.

---

## 4. Gateway API con NGINX Gateway Fabric

Archivos: `k8s/nginx-gateway-fabric/custom-values.yaml` (chart) y `k8s/nginx-gateway-fabric/gateway.yaml` (el Gateway).

| Valor | Qué hace |
|---|---|
| `nginx.service.type: NodePort` | El CLB de Terraform (`clb.tf`) envía a estos puertos. No es `LoadBalancer` (el de serie) porque el clúster no tiene *cloud provider* |
| `nginx.service.nodePorts`: `30080 → listener 80` y `30443 → listener 443` | Puertos fijos: `locals.tf` (`local.clb_ports`, que usan `clb.tf`) y la regla `worker_nodeport` usan los mismos números. **Cada NodePort debe corresponder a un listener del Gateway**: si no, el chart lo ignora |
| `nginx.service.externalTrafficPolicy: Cluster` | De serie es `Local`: el worker sin pod nginx no respondería y el CLB lo marcaría `OutOfService`. Con `Cluster`, kube-proxy reenvía desde cualquier worker |
| `nginxGateway.gatewayClassName: nginx` | Nombre de la GatewayClass que crea el chart |
| `resources` (controlador y nginx) | Mínimo acotado |

**Los tres recursos de Gateway API en este laboratorio:**

| Recurso | Nombre | Quién lo crea | Qué dice |
|---|---|---|---|
| `GatewayClass` | `nginx` | El chart (4.2) | "Los Gateways de esta clase los atiende NGINX Gateway Fabric" |
| `Gateway` | `lab-gateway` (namespace `nginx-gateway`) | Tú, con `gateway.yaml` (4.4) | Escucha en el 80 (HTTP) y en el 443 (HTTPS con el certificado `lab-gateway-tls`). Solo acepta rutas del namespace `lab` |
| `HTTPRoute` | `phpmyadmin` y `phpmyadmin-redirect` (namespace `lab`) | Tú, con `k8s/phpmyadmin/httproute.yaml` (7.2) | "Las peticiones a `phpmyadmin.lab.local` por HTTPS van al Service `phpmyadmin`; por HTTP, se redirigen a HTTPS" |

**4.1 · Instalar los CRD de Gateway API** (canal Standard, v1.6.3)

Gateway API no viene con Kubernetes: sus tipos (`Gateway`, `HTTPRoute`…) se instalan como CRD. El chart de NGINX Gateway Fabric no los instala.
```bash
kubectl --context dev-k8s apply --server-side \
  -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.6.3/standard-install.yaml
```
```bash
kubectl get crd -o name | grep gateway.networking.k8s.io
```
| Esperado |
|---|
| `10` CRD, entre ellos `gatewayclasses`, `gateways`, `httproutes` y `referencegrants`. El `apply` crea además una `ValidatingAdmissionPolicy` y su *binding*, `safe-upgrades.gateway.networking.k8s.io`. Según sus reglas, rechaza instalar encima los CRD del canal *experimental* y los de versiones antiguas (mensaje: `Installing CRDs with version before v1.5.0 is prohibited by default`) (validado el 2026-12-05) |

**4.2 · Instalar NGINX Gateway Fabric**
```bash
helm upgrade --install ngf oci://ghcr.io/nginx/charts/nginx-gateway-fabric \
  --kube-context dev-k8s --namespace nginx-gateway --create-namespace \
  --version 2.8.1 -f k8s/nginx-gateway-fabric/custom-values.yaml --wait
```
```bash
kubectl -n nginx-gateway get pods
```
```bash
kubectl get gatewayclass
```
| Esperado |
|---|
| Pod `ngf-nginx-gateway-fabric-…` `1/1 Running` (es el controlador; todavía no hay nginx), un pod `ngf-nginx-gateway-fabric-cert-generator-…` `Completed` (un Job del chart que genera los certificados internos entre el controlador y sus nginx) y GatewayClass `nginx` con `ACCEPTED True` (validado el 2026-12-05) |

**4.3 · Crear el certificado TLS del Gateway** (firmado por tu CA local, válido 7 días)

El listener HTTPS necesita un certificado y su clave privada. Lo firma tu CA local, la que creaste una vez siguiendo [certificados-https.md](certificados-https.md) (3.1-3.2). La clave del certificado no va al repositorio: se crea en una carpeta temporal, se guarda en un Secret y se borra. La de la CA no sale nunca de tu PC.
```bash
LAB_CA="$HOME/.local/share/lab-k8s-ca"
```
```bash
TLS_DIR=$(mktemp -d)
```
```bash
openssl req -x509 -newkey rsa:2048 -nodes -days 7 \
  -CA "$LAB_CA/rootCA.pem" -CAkey "$LAB_CA/rootCA-key.pem" \
  -subj "/CN=*.lab.local" \
  -addext "subjectAltName=DNS:*.lab.local" \
  -addext "basicConstraints=critical,CA:FALSE" \
  -addext "keyUsage=critical,digitalSignature,keyEncipherment" \
  -addext "extendedKeyUsage=serverAuth" \
  -keyout "$TLS_DIR/tls.key" -out "$TLS_DIR/tls.crt"
```
```bash
openssl verify -CAfile "$LAB_CA/rootCA.pem" "$TLS_DIR/tls.crt"
```
```bash
kubectl -n nginx-gateway create secret tls lab-gateway-tls \
  --cert="$TLS_DIR/tls.crt" --key="$TLS_DIR/tls.key"
```
```bash
rm -rf "$TLS_DIR"
```
| Esperado |
|---|
| `…/tls.crt: OK` (probado en local el 2026-12-06) y `secret/lab-gateway-tls created` |

| Parte del comando | Para qué |
|---|---|
| `-CA` / `-CAkey` | Lo firma tu CA local. Sin estas dos opciones, el certificado se firmaría a sí mismo (*autofirmado*) y el navegador avisaría |
| `-subj "/CN=*.lab.local"` | Sin datos personales: este certificado lo ve cualquiera que entre al CLB |
| `subjectAltName=DNS:*.lab.local` | El nombre que comprueban los navegadores. El `*` cubre un solo nivel: `phpmyadmin.lab.local` sí, `a.b.lab.local` no |
| `basicConstraints`, `keyUsage`, `extendedKeyUsage` | Dicen "soy un certificado de servidor web, no una CA". Sin ellas, `openssl` lo marcaría como CA (`CA:TRUE`, comprobado el 2026-12-06). Es mínimo privilegio: cada certificado solo puede hacer su trabajo |
| `-days 7` | Vida corta: si la clave del Secret se filtra, caduca pronto. Si el clúster vive más de 7 días, repite este paso: borra antes el Secret con `kubectl -n nginx-gateway delete secret lab-gateway-tls`. ⚠️ Sin comprobar que el Gateway recoge el nuevo sin reiniciarse |

> Si `openssl` dice `Could not open file or uri for loading issuer private key from -CAkey arg`, la CA local no existe o `LAB_CA` no está definida en esta terminal (la ruta del mensaje empieza por `/rootCA-key.pem`). Antes de repetir, borra la carpeta temporal, que puede haberse quedado con una clave: `rm -rf "$TLS_DIR"`. Para seguir sin CA (con aviso en el navegador), quita la línea `-CA … -CAkey …`: el certificado queda autofirmado, como antes del 2026-12-06. En ese caso, en 7.3 usa `-k` en lugar de `--cacert …`.

**4.4 · Crear el Gateway**
```bash
kubectl --context dev-k8s apply -f k8s/nginx-gateway-fabric/gateway.yaml
```
```bash
kubectl -n nginx-gateway get gateway lab-gateway
```
```bash
kubectl -n nginx-gateway get pods,svc
```
| Esperado | Por qué |
|---|---|
| Gateway `lab-gateway` · `CLASS nginx` · `PROGRAMMED True` | El controlador lo ha aceptado y ha configurado su nginx |
| Un pod nuevo `lab-gateway-nginx-…` `Running` y el Service `lab-gateway-nginx` `NodePort` con `80:30080/TCP,443:30443/TCP` | Al aplicar el Gateway, el controlador crea su nginx (nombre `<gateway>-<gatewayclass>`, según el código de NGINX Gateway Fabric 2.8.1) |

Si `PROGRAMMED` no es `True`, mira el motivo por listener:
```bash
kubectl -n nginx-gateway describe gateway lab-gateway
```

**4.5 · Probar desde tu PC a través del CLB**

Comprueba que el CLB ve sanos a los dos workers. Hasta que creas el Gateway (4.4) nadie escucha en el 30080, así que antes salen `OutOfService`: es normal. El Classic usa la API antigua (`aws elb`, no `aws elbv2`).
```bash
aws elb describe-instance-health --profile dev --region eu-south-2 \
  --load-balancer-name dev-k8s-clb \
  --query "InstanceStates[].[InstanceId,State]" --output table
```
```bash
terraform output -raw clb_dns_name; echo
```
Copia ese nombre en `<CLB_DNS>`:
```bash
curl -s -o /dev/null -w "%{http_code}\n" http://<CLB_DNS>/
```
```bash
terraform output worker_public_ips
```
Copia cualquiera de las dos IP en `<IP_worker>`:
```bash
curl -s -o /dev/null -w "%{http_code}\n" --max-time 5 http://<IP_worker>:30080/
```
| Esperado | Por qué |
|---|---|
| Los dos workers `InService` | Con `externalTrafficPolicy: Cluster` responde también el worker que no tiene el pod nginx. Medido el 2026-12-05: entre 45 s y algo más de 1 min después de crear el Gateway (el CLB exige varias comprobaciones seguidas). Si salen `OutOfService`, espera y repite |
| `404` por el nombre del CLB, **sin** `:30080` | Todavía no hay ninguna HTTPRoute: el servidor por defecto del Gateway responde `404` (validado el 2026-12-05) |
| Directo a un worker por `:30080`: `000` (*timeout*) | La regla `worker_nodeport` solo acepta tráfico del CLB. Es correcto (validado el 2026-12-05) |

> Por HTTPS con un nombre que no tiene ruta (`curl -k https://<CLB_DNS>/`) también sale `404`, y el certificado que presenta el Gateway es el `*.lab.local` del paso 4.3 (validado el 2026-12-05 con el certificado autofirmado). Aquí `-k` sigue haciendo falta: el nombre del CLB no es `*.lab.local`. Mientras los workers estén `OutOfService`, `curl` devuelve `000`: el CLB todavía no tiene a quién enviar.

---

## 5. MariaDB 12.3 con mariadb-operator (3 réplicas)

Archivos: `k8s/mariadb-operator/custom-values.yaml` (el operador) y `k8s/mariadb/custom-values.yaml` (la base de datos).

**Cómo encajan las piezas:**

| Release de Helm | Chart | Namespace | Qué instala |
|---|---|---|---|
| `mariadb-operator-crds` | `mariadb-operator-crds` | `mariadb-operator` | Los tipos nuevos: `MariaDB`, `Database`, `User`, `Backup`… |
| `mariadb-operator` | `mariadb-operator` | `mariadb-operator` | El operador, su *webhook* (valida los recursos antes de guardarlos) y su *cert-controller* (le genera el certificado; no hace falta cert-manager) |
| `mariadb` | `mariadb-cluster` | `lab` | Dos recursos: el `MariaDB` y la plantilla de copia `PhysicalBackup` `mariadb-replica-bootstrap`. Todo lo demás lo crea el operador |

| Valor (`k8s/mariadb/custom-values.yaml`) | De serie | Laboratorio | Por qué |
|---|---|---|---|
| `fullnameOverride` | — | `mariadb` | Nombre fijo: pods `mariadb-0/1/2`, Services `mariadb-primary` / `mariadb-secondary`, PVC `storage-mariadb-N`. Sin él, el recurso se llamaría `mariadb-mariadb-cluster` |
| `mariadb.image` | `mariadb:12.3.3` (la del operador) | `docker.io/library/mariadb:12.3.4` | Imagen oficial, último parche de la 12.3 LTS (etiqueta comprobada en Docker Hub el 2026-12-05) |
| `mariadb.replicas` | `3` | `3` | Un primario y dos réplicas |
| `mariadb.galera.enabled` | `true` | `false` | Galera es multi-primario y más complejo. Aquí, replicación clásica primario → réplicas |
| `mariadb.replication` | — | `enabled: true`, `primary.autoFailover: true` | Replicación semisíncrona (de serie en el operador) y cambio de primario automático si cae |
| `mariadb.replication.replica` | Recuperación desactivada | `bootstrapFrom` → plantilla `mariadb-replica-bootstrap` y `recovery.enabled: true` | **Recuperación automática de réplicas.** Tras un *failover*, el antiguo primario puede volver con el error 1236 (pide al nuevo primario transacciones que su binlog no tiene) y se reinicia en bucle. Visto en el clúster el 2026-12-05 sin esta opción. Con ella, el operador hace una copia física de una réplica sana y rehace con ella la réplica rota (sección *Replica recovery* de la documentación del operador; validado el 2026-12-05, paso 6.6) |
| `physicalBackups` | — | Plantilla `replica-bootstrap`: PVC `gp3` de `2Gi`, `schedule.suspend: true`, `target: PreferReplica` | La copia que usa la recuperación. No hace copias programadas: el operador la usa solo para rehacer una réplica. Mientras dura, crea un disco temporal de 2 GiB y lo borra al terminar |
| `mariadb.rootPasswordSecretKeyRef` | `generate: true` | Secret `mariadb-root`, clave `password`, `generate: true` | El operador genera la contraseña de root |
| `mariadb.database` / `username` / `passwordSecretKeyRef` | — | Base de datos `lab`, usuario `lab`, Secret `mariadb-lab` (`generate: true`) | Usuario con permisos **solo** sobre `lab`. Es el que entra por phpMyAdmin: root nunca entra por la web |
| `mariadb.storage` | `1Gi` | `1Gi` en `gp3` | Mínimo de gp3: menos coste |
| `mariadb.topologySpreadConstraints` | — | `maxSkew: 1` por nodo, `ScheduleAnyway` | Reparte los 3 pods entre los workers (2 + 1). Es una preferencia: con un solo worker vivo, arrancan todos en él. Solo actúa al crear un pod (⚠️ sin probar en un clúster) |
| `mariadb.resources` | — | 250m/256Mi → 500m/512Mi | Acotado y conocido |

**Contraseñas:** no van en ningún archivo. El operador las genera y las guarda en los Secrets `mariadb-root` y `mariadb-lab` (clave `password`).

**5.1 · Instalar el operador** (primero los CRD, después el operador)
```bash
helm upgrade --install mariadb-operator-crds \
  oci://ghcr.io/mariadb-operator/charts/mariadb-operator-crds \
  --kube-context dev-k8s --namespace mariadb-operator --create-namespace \
  --version 26.10.2 --wait
```
```bash
helm upgrade --install mariadb-operator \
  oci://ghcr.io/mariadb-operator/charts/mariadb-operator \
  --kube-context dev-k8s --namespace mariadb-operator \
  --version 26.10.2 -f k8s/mariadb-operator/custom-values.yaml --wait
```
```bash
kubectl -n mariadb-operator get pods
```
| Esperado |
|---|
| 3 pods `Running`: `mariadb-operator-…`, `mariadb-operator-webhook-…` y `mariadb-operator-cert-controller-…` |

**5.2 · Crear la base de datos** (unos 40 s el 2026-12-05: los 3 pods arrancan a la vez y después el operador configura la replicación)
```bash
helm upgrade --install mariadb oci://ghcr.io/mariadb-operator/charts/mariadb-cluster \
  --kube-context dev-k8s --namespace lab --create-namespace \
  --version 26.10.2 -f k8s/mariadb/custom-values.yaml
```
Sigue el progreso hasta que `READY` sea `True` (Ctrl+C para salir):
```bash
kubectl -n lab get mariadb -w
```
| Esperado | Por qué |
|---|---|
| `mariadb   True   Running   mariadb-0   ReplicasFirstPrimaryLast` | Columnas `READY`, `STATUS`, `PRIMARY`, `UPDATES`. El operador elige `mariadb-0` como primario al crearla. Mientras arranca es normal ver `Readiness probe failed … 5566 … connection refused` en los eventos: el *agent* todavía no escucha |

> El `helm` no lleva `--wait`: el chart solo crea los recursos `MariaDB` y `PhysicalBackup`, que Helm da por listos al instante. Quien sabe cuándo está lista la base de datos es el operador, y lo dice en `READY`.

**5.3 · Comprobar**
```bash
kubectl -n lab get sts,pods,pvc,svc -o wide
```
| Esperado | Por qué |
|---|---|
| `statefulset.apps/mariadb 3/3` · pods `mariadb-0`, `mariadb-1`, `mariadb-2` `Running` con `2/2` contenedores | Nombres estables y ordenados (StatefulSet). Cada pod lleva MariaDB y un *agent* del operador |
| PVC `storage-mariadb-0/1/2` `Bound`, `1Gi`, `gp3` | Un disco por réplica (`volumeClaimTemplates`) |
| Services `mariadb-primary` y `mariadb-secondary`, más `mariadb` y `mariadb-internal` (del operador) | `-primary` apunta solo al primario (escrituras); `-secondary`, a las réplicas (lecturas) |
| Con 2 workers, uno aloja 2 de los 3 pods | Lo pide `topologySpreadConstraints`. La anti-afinidad estricta del operador (`affinity.antiAffinityEnabled`) no se activa: con ella, el tercer pod se quedaría `Pending`. Si cae un worker entero: [recuperacion-caida-worker.md](recuperacion-caida-worker.md) (validado el 2026-12-06) |

Además, el operador crea por su cuenta (validado el 2026-12-05):

| Objeto | Para qué |
|---|---|
| `User`, `Grant` y `Database` en `lab` (`kubectl -n lab get users,grants,databases`) | El usuario `lab`, sus permisos y la base de datos `lab`, como recursos de Kubernetes. Llevan un *finalizer* que solo quita el operador: por eso el teardown espera a que desaparezcan antes de desinstalarlo |
| Secrets `mariadb-repl-password`, `mariadb-ca`, `mariadb-server-cert`… | Contraseña del usuario de replicación `repl` y certificados TLS entre réplicas (TLS activado de serie) |
| ClusterRoleBinding `mariadb-lab-<id>:auth-delegator` | Permiso para que el *agent* compruebe quién le llama (crea `TokenReview`, según la descripción del CRD). Kubernetes no lo borra al borrar la base de datos: lo borra `scripts/k8s-teardown.sh` |

Los 3 discos en AWS:
```bash
aws ec2 describe-volumes --profile dev --region eu-south-2 \
  --filters Name=tag:Project,Values=dev-k8s Name=tag:ManagedBy,Values=aws-ebs-csi-driver \
  --query "Volumes[].[VolumeId,Size,State,Tags[?Key=='kubernetes.io/created-for/pvc/name']|[0].Value]" \
  --output table
```
| Esperado |
|---|
| 3 volúmenes de `1` GiB `in-use`, uno por cada `storage-mariadb-N` |

---

## 6. Replicación, persistencia y failover

> Los comandos SQL se ejecutan con el cliente `mariadb` dentro del contenedor `mariadb` de cada pod.

**6.1 · Leer la contraseña de root** (queda solo en esta terminal)
```bash
export MARIADB_ROOT_PASSWORD=$(kubectl -n lab get secret mariadb-root -o jsonpath='{.data.password}' | base64 -d)
```

**6.2 · Quién es el primario**
```bash
kubectl -n lab get mariadb mariadb -o jsonpath='{.status.replication.roles}{"\n"}'
```
| Esperado |
|---|
| `{"mariadb-0":"Primary","mariadb-1":"Replica","mariadb-2":"Replica"}` |

> Los pasos 6.4 a 6.7 suponen este reparto, que es el normal tras 5.2. Si el primario es otro pod, en 6.4 lee de una réplica y en 6.5-6.7 usa el nombre del primario en lugar de `mariadb-0` (y su PVC `storage-mariadb-N`).

**6.3 · Escribir un dato en el primario**

Se escribe a través del Service `mariadb-primary`, así que funciona sea cual sea el pod primario:
```bash
kubectl -n lab exec mariadb-0 -c mariadb -- \
  mariadb -uroot -p"$MARIADB_ROOT_PASSWORD" -h mariadb-primary -e "
    CREATE TABLE IF NOT EXISTS lab.pruebas (id INT AUTO_INCREMENT PRIMARY KEY, msg VARCHAR(100));
    INSERT INTO lab.pruebas (msg) VALUES ('hola persistencia');
    SELECT COUNT(*) AS filas FROM lab.pruebas;"
```
| Esperado |
|---|
| `filas` `1` |

**6.4 · Leerlo en una réplica** (la replicación funciona)
```bash
kubectl -n lab exec mariadb-1 -c mariadb -- mariadb -uroot -p"$MARIADB_ROOT_PASSWORD" -e "SELECT msg FROM lab.pruebas;"
```
| Esperado | Por qué |
|---|---|
| `hola persistencia` | `mariadb-1` no recibió el `INSERT`: lo copió del primario |

**6.5 · Anotar el disco del primario**
```bash
kubectl get pv $(kubectl -n lab get pvc storage-mariadb-0 -o jsonpath='{.spec.volumeName}') \
  -o jsonpath='{.spec.csi.volumeHandle}{"\n"}'
```
Apunta el `vol-…`.

**6.6 · Provocar un failover: borrar el pod primario**
```bash
kubectl -n lab delete pod mariadb-0 --wait=false
```
```bash
kubectl -n lab get mariadb -w
```
| Esperado (validado el 2026-12-05) | Por qué |
|---|---|
| En menos de 1 s, `STATUS` pasa por `Switching primary to 'mariadb-1'` y `PRIMARY` cambia a `mariadb-1`. Puede salir `mariadb-2`: entonces cambia los papeles en 6.7 | `autoFailover: true`: el operador promueve la réplica más al día y la otra se conecta a ella. El Service `mariadb-primary` pasa a apuntar al nuevo primario |
| A veces aparece después `Recovering replicas` | El antiguo primario volvió con el error 1236 y el operador lo está rehaciendo con una copia física (Jobs `mariadb-pb-recovery-…` y `mariadb-0-pb-init`). En las dos pruebas del 2026-12-05 pasó una vez (tardó ~1 min) y la otra no hizo falta |
| Vuelve a `True   Running` con `PRIMARY mariadb-1` | Entre 30 s y ~1,5 min después |

**6.7 · El pod vuelve con su mismo disco y su dato**

Espera a que la base de datos entera esté lista (incluida la recuperación, si la hubo):
```bash
kubectl -n lab wait mariadb/mariadb --for=condition=Ready --timeout=600s
```
```bash
kubectl get pv $(kubectl -n lab get pvc storage-mariadb-0 -o jsonpath='{.spec.volumeName}') \
  -o jsonpath='{.spec.csi.volumeHandle}{"\n"}'
```
```bash
kubectl -n lab exec mariadb-0 -c mariadb -- mariadb -uroot -p"$MARIADB_ROOT_PASSWORD" -e "SELECT msg FROM lab.pruebas;"
```
```bash
kubectl -n lab get mariadb mariadb -o jsonpath='{.status.replication.roles}{"\n"}'
```
| Esperado | Por qué |
|---|---|
| **El mismo `vol-…`** que en 6.5 y `hola persistencia` | El StatefulSet vuelve a crear `mariadb-0` y lo enlaza con **su** PVC `storage-mariadb-0`: el dato vive en el disco EBS, no en el pod. Si hubo recuperación, el disco es el mismo pero su contenido se rehízo desde la copia de otra réplica |
| `{"mariadb-0":"Replica","mariadb-1":"Primary","mariadb-2":"Replica"}` | El operador no devuelve el primario a `mariadb-0` por su cuenta: se hace en 6.8 |

**6.8 · Devolver el primario a `mariadb-0` (*switchover*)**
```bash
kubectl -n lab patch mariadb mariadb --type=merge -p '{"spec":{"replication":{"primary":{"podIndex":0}}}}'
```
```bash
kubectl -n lab wait mariadb/mariadb --for=condition=Ready --timeout=180s
```
```bash
kubectl -n lab get mariadb mariadb -o jsonpath='{.status.replication.roles}{"\n"}'
```
| Esperado (validado el 2026-12-05) | Por qué |
|---|---|
| `{"mariadb-0":"Primary",…}` en unos 30 s, sin reinicios | Cambio planificado: el operador sincroniza las réplicas antes de cambiar. Un `INSERT` por `-h mariadb-primary` cae ya en `mariadb-0` |

---

## 7. phpMyAdmin

Archivos: `k8s/phpmyadmin/phpmyadmin.yaml` (Deployment + Service) y `k8s/phpmyadmin/httproute.yaml` (rutas). Imagen oficial `phpmyadmin` (versión fijada en `phpmyadmin.yaml`).

> ⚠️ Como el CLB es público, **cualquiera con su nombre DNS llega a la pantalla de login**. Por eso: solo HTTPS (el HTTP redirige con `301`), usuario `lab` sin permisos fuera de su base de datos, contraseña aleatoria y clúster destruido al acabar la sesión.

| Dato | Valor | Por qué |
|---|---|---|
| `PMA_HOST` | `mariadb-primary.lab.svc.cluster.local` | Tras un failover, el operador apunta este Service al nuevo primario: phpMyAdmin sigue funcionando sin cambiar nada |
| `PMA_ABSOLUTE_URI` | `https://phpmyadmin.lab.local/` | El Gateway abre el HTTPS y habla HTTP con el pod: sin esto, phpMyAdmin podría generar enlaces `http://` |
| HTTPRoute `phpmyadmin-redirect` | Listener `http` (80) → `301` a `https://` | La contraseña nunca viaja sin cifrar |
| HTTPRoute `phpmyadmin` | Listener `https` (443), host `phpmyadmin.lab.local` → Service `phpmyadmin:80` | La ruta de la app |

**7.1 · Desplegar phpMyAdmin**
```bash
kubectl --context dev-k8s apply -f k8s/phpmyadmin/phpmyadmin.yaml
```
```bash
kubectl -n lab rollout status deploy/phpmyadmin --timeout=180s
```

**7.2 · Crear las rutas** (después del Gateway del paso 4.4)
```bash
kubectl --context dev-k8s apply -f k8s/phpmyadmin/httproute.yaml
```
```bash
kubectl -n lab get httproute
```
```bash
kubectl -n lab get httproute phpmyadmin \
  -o jsonpath='{.status.parents[0].conditions[?(@.type=="Accepted")].status}{"\n"}'
```
| Esperado | Si no |
|---|---|
| `phpmyadmin` y `phpmyadmin-redirect` con `HOSTNAMES ["phpmyadmin.lab.local"]`, y `True` | `kubectl -n lab describe httproute phpmyadmin`: el motivo sale en `Status.Parents` (por ejemplo, `NotAllowedByListeners` si la ruta no está en el namespace `lab`) |

**7.3 · Probar con curl**

En HTTPS el nombre viaja en la conexión TLS (SNI), no solo en la cabecera `Host`. Por eso se usa `--resolve`: hace que `curl` llame a `phpmyadmin.lab.local` pero conecte a la IP del CLB, sin tocar `/etc/hosts`.
```bash
dig +short $(terraform output -raw clb_dns_name)
```
Usa una de las IP en `<IP_CLB>`:
```bash
curl -s -o /dev/null -w "%{http_code} %{redirect_url}\n" \
  --resolve phpmyadmin.lab.local:80:<IP_CLB> http://phpmyadmin.lab.local/
```
```bash
curl -s -o /dev/null -w "%{http_code}\n" \
  --cacert ~/.local/share/lab-k8s-ca/rootCA.pem \
  --resolve phpmyadmin.lab.local:443:<IP_CLB> https://phpmyadmin.lab.local/
```
| Esperado | Por qué |
|---|---|
| `301 https://phpmyadmin.lab.local/` | La ruta `phpmyadmin-redirect` manda al HTTPS |
| `200` | La ruta `phpmyadmin` lleva a la pantalla de login. `--cacert` hace que `curl` compruebe el certificado con tu CA local, sin tocar el sistema (antes se usaba `-k`, que no comprueba nada). Validado con la CA local el 2026-12-06 |

**7.4 · Contraseña del usuario `lab`**
```bash
kubectl -n lab get secret mariadb-lab -o jsonpath='{.data.password}' | base64 -d; echo
```

**7.5 · Abrir en el navegador**

El navegador no deja elegir la IP: apunta el nombre a una IP del CLB en tu `/etc/hosts` (vale cualquiera de las que dio `dig`). ⚠️ AWS no dice si esas IP son fijas, y cada despliegue crea un CLB nuevo con otras IP. Si deja de cargar, repite `dig` y corrige la línea.
```bash
echo "<IP_CLB> phpmyadmin.lab.local" | sudo tee -a /etc/hosts
```
Abre `https://phpmyadmin.lab.local` en Chrome o Firefox: debe cargar **sin aviso** y con el candado (⚠️ sin probar en un clúster vivo; probado en local el 2026-12-06). Entra con `lab` / la contraseña de 7.4. Verás la base de datos `lab` con la tabla `pruebas` del paso 6.

**7.6 · Conectar desde VS Code (puerto 3306)**

MariaDB no sale por el CLB: el puerto 3306 no está abierto a Internet. Para usar un cliente SQL en tu PC, por ejemplo una extensión de MySQL de VS Code, `kubectl port-forward` crea un túnel de tu puerto local 3306 al primario a través de la API de Kubernetes. Deja esta terminal abierta mientras uses la conexión y ciérrala con `Ctrl+C`:
```bash
kubectl --context dev-k8s -n lab port-forward svc/mariadb-primary 3306:3306
```
Configura la conexión en la extensión:

| Campo | Valor |
|---|---|
| Host | `127.0.0.1` |
| Puerto | `3306` |
| Usuario | `lab` |
| Contraseña | la de 7.4 |
| Base de datos | `lab` |
| SSL | desactivado (el túnel ya va cifrado hasta el clúster) |

| Esperado | Si no |
|---|---|
| `Forwarding from 127.0.0.1:3306 -> 3306` y la extensión muestra la base de datos `lab` (validado el 2026-12-06) | `address already in use`: tienes otro MySQL/MariaDB local en el 3306. Usa otro puerto local (`3307:3306`) y ponlo en la extensión. `dial tcp <IP>:10250: … no route to host`: el nodo del pod no responde, ver la sección 9 |

> Tras un failover el túnel sigue conectado al pod antiguo: vuelve a lanzar el `port-forward` para llegar al nuevo primario.

---

## 8. Destrucción sin huérfanos

Script: `scripts/destroy.sh`. Encadena los pasos y **solo avanza si el anterior salió bien**. `kubectl` y `helm` trabajan **siempre** contra el contexto `dev-k8s`; minikube solo se toca al final, para dejarlo como contexto activo (⑥). Es seguro repetirlo: si se para, corrige lo que indique y vuelve a lanzarlo.

**8.1 · Destruir todo**
```bash
scripts/destroy.sh
```
Sin `--yes` pide confirmación en `terraform destroy` y antes de borrar cada disco o snapshot huérfano (en ③ y en ⑤). Con `--yes` no pregunta. Sin terminal interactiva y sin `--yes`, no puede confirmar nada: usa `--yes`.

| Paso | Qué hace | Se para si… |
|---|---|---|
| ① Configuración | Lee la etiqueta `Project` y la `region` de `k8s/aws-ebs-csi-driver/custom-values.yaml` (son las que llevan los discos) y las compara con `env_prefix` y `aws_region` de `terraform.tfvars` | No coinciden (el barrido buscaría otra etiqueta y los discos seguirían cobrando) o no puede leer alguno de los dos ficheros |
| ② Acceso | Si Terraform tiene el control plane, comprueba que el contexto `dev-k8s` apunta a `https://<control_plane_public_ip>:6443` y responde. Con el estado vacío salta ③ y el `destroy`, y pasa a comprobar las instancias (④) | `kubectl` apunta a una IP antigua o no responde: el paso ③ no podría borrar los PVC |
| ③ Teardown | `scripts/k8s-teardown.sh` (tabla de abajo) | Termina con un código distinto de `0`: **no se ejecuta** `terraform destroy` |
| ④ Destroy | `terraform destroy` (si el estado tiene recursos). Después exige `terraform state list` vacío. Siempre comprueba que no hay ninguna instancia `dev-k8s-*` en `pending`/`running`/`stopping`/`stopped` y ningún balanceador `dev-k8s-*` (Classic ni ELBv2) | Falla, lo cancelas o queda algo |
| ⑤ Barrido | `scripts/k8s-teardown.sh --sweep-only` | — (si queda algo o no pudo comprobarlo, el resumen lo marca ❌ y el código es distinto de `0`) |
| ⑥ Local | Quita `phpmyadmin.lab.local` de `/etc/hosts` (pide `sudo`), borra `tfplan` y activa el contexto `minikube` si existe | — (si falla `/etc/hosts`, ⚠️ en el resumen; el código no cambia) |

Qué hace `scripts/k8s-teardown.sh` (pasos ③ y ⑤):

| Fase | Qué hace |
|---|---|
| 1 · Kubernetes (si el clúster responde) | Borra las HTTPRoute y phpMyAdmin (`kubectl delete -f`). `helm uninstall` de `mariadb`, espera a que el operador retire los `User`, `Grant` y `Database` (llevan un *finalizer* que solo quita él) y borra los ClusterRoleBinding `mariadb-lab-<id>:auth-delegator`; después, `mariadb-operator` y `mariadb-operator-crds`. Borra el Gateway **antes** de `helm uninstall ngf`, para que el controlador retire su nginx y su Service. Borra el Deployment de prueba. **Borra los PVC** (ni Helm ni el operador los borran). Espera a que el driver borre los discos (máx. 5 min). Desinstala el driver el último y borra los namespaces `lab`, `nginx-gateway` y `mariadb-operator`. Avisa si hay algún Service `LoadBalancer`. Los CRD de Gateway API y los de NGINX Gateway Fabric (`*.gateway.nginx.org`; Helm no borra los CRD de un chart) se quedan: no crean nada en AWS y desaparecen con el clúster |
| 2 · AWS (siempre) | Busca discos y snapshots con `Project=dev-k8s` + `ManagedBy=aws-ebs-csi-driver`. Borra los discos `available` y los snapshots (pide confirmación o usa `--yes`). Los discos raíz de Terraform no llevan esas etiquetas |
| Resultado | Código `0` si no queda nada; `1` si queda algo o no se pudo comprobar (fallo al consultar Kubernetes o AWS). Si una orden falla antes (o pulsas Ctrl+C), se corta con el código de esa orden y el aviso `❌ El script se cortó antes de terminar`. Con Ctrl+C también avisa y termina por la señal, así que `destroy.sh` se para. Si no puede consultar los PVs, **no** desinstala el driver |

| Esperado | Si no |
|---|---|
| `Destroy complete! Resources: 63 destroyed.` (el CLB lo borra `terraform destroy`, sin script), resumen con todas las líneas en ✅ y código `0` (el código `0` significa que no queda nada en Terraform ni en AWS) | El resumen marca con ❌ el paso donde se paró y el mensaje dice qué hacer. Ver [Resolución de problemas](#9-resolución-de-problemas) |

**8.2 · Plan B: los pasos a mano** (si el script falla y necesitas avanzar paso a paso)
```bash
scripts/k8s-teardown.sh
```
```bash
terraform destroy
```
```bash
scripts/k8s-teardown.sh --sweep-only
```
```bash
sudo sed -i '/phpmyadmin.lab.local/d' /etc/hosts
```
```bash
kubectl config use-context minikube
```
| Esperado | Si no |
|---|---|
| `✅ Nada pendiente en AWS fuera de Terraform` tras el primer y el tercer comando, y `Destroy complete! Resources: 63 destroyed.` | Si el primero termina con un código distinto de `0`, **no** ejecutes `terraform destroy`: resuelve antes lo que indique. El barrido, sin terminal interactiva, no borra y devuelve `1`: repite con `--yes` |

> **¿Y si ejecuté `terraform destroy` a mano, sin el script?** Los discos de MariaDB se quedan `available` y cobrando. Ejecuta `scripts/destroy.sh --yes`: ve el estado vacío, salta ③ y el `destroy`, comprueba que no quedan instancias ni balanceadores y el barrido encuentra los discos por sus etiquetas y los borra.

---

## 9. Resolución de problemas

| Síntoma | Causa probable | Solución |
|---|---|---|
| PVC en `Pending` con `waiting for first consumer` | Normal con `WaitForFirstConsumer` hasta que un pod lo usa | Crea el pod o espera a que arranque |
| PVC en `Pending` con errores de `CreateVolume` / `UnauthorizedOperation` | Falta la política en el rol de los workers | `terraform plan` debe incluir `worker_ebs_csi`; `kubectl -n kube-system logs deploy/ebs-csi-controller -c ebs-plugin` |
| Logs del driver con `context deadline exceeded` al leer metadatos | IMDS inaccesible desde el pod (salto 1) | Comprueba 1.3: debe salir `required · 2` |
| `helm upgrade` con `no cached repo found … index.yaml` | Índice de un repositorio de Helm no descargado | `helm repo update` |
| `no matches for kind "Gateway"` (o `HTTPRoute`) | No se instalaron los CRD de Gateway API | Paso 4.1 |
| GatewayClass `nginx` con `ACCEPTED False` o sin aparecer | El controlador no arrancó o los CRD no son de la versión que espera | `kubectl -n nginx-gateway logs deploy/ngf-nginx-gateway-fabric` y repite 4.1 con v1.6.3 |
| Gateway con `PROGRAMMED False` y listener `https` con `InvalidCertificateRef` | Falta el Secret `lab-gateway-tls` en `nginx-gateway` | Paso 4.3. Después, el controlador lo detecta solo |
| Paso 4.3: `Could not open file or uri for loading issuer private key from -CAkey arg` | La CA local no existe, o `LAB_CA` no está definida en esta terminal | Primer bloque de 4.3. Si no existe: [certificados-https.md](certificados-https.md), 3.1-3.2 |
| Aviso `NET::ERR_CERT_AUTHORITY_INVALID` (Chrome) o `SEC_ERROR_UNKNOWN_ISSUER` (Firefox) | La CA no está instalada en ese navegador, el navegador no se reinició tras instalarla, o el Secret se creó con un certificado autofirmado | [certificados-https.md](certificados-https.md), 3.2 (comprobación). Reinicia el navegador |
| Aviso de certificado caducado (`ERR_CERT_DATE_INVALID` / `SEC_ERROR_EXPIRED_CERTIFICATE`) | El certificado de 4.3 dura 7 días (o caducó la CA, 365) | Repite 4.3 (nota `-days 7`). CA: [certificados-https.md](certificados-https.md), 3.4 |
| `curl: (60) SSL certificate problem` en 7.3 | El certificado del Secret no está firmado por la CA de `--cacert` | Repite 4.3 con tu CA local |
| No aparece el Service `lab-gateway-nginx`, o sin `30080`/`30443` | El Gateway no se creó, o los NodePort de `custom-values.yaml` no coinciden con los puertos de sus listeners | `kubectl -n nginx-gateway get gateway,svc`; revisa `nginx.service.nodePorts` (`listenerPort` 80 y 443) |
| `curl` a `<IP_worker>:30080` sin respuesta (`000`) | Es lo esperado: el NodePort solo acepta tráfico del CLB | Entra por el CLB: `terraform output -raw clb_dns_name` (puerto 80) |
| `curl` al CLB: `Could not resolve host` | El nombre DNS de un balanceador recién creado puede tardar unos minutos en existir | Espera y repite |
| `curl` al CLB devuelve `000`, o workers `OutOfService` en 4.5 | Justo después de crear el Gateway es normal: el CLB tarda ~1 min en darlos por sanos. Si sigue, el Gateway no existe, su pod nginx no está listo o los NodePort no coinciden con `local.clb_ports` (`locals.tf`) | Espera ~1 min y repite (4.5). Si sigue: `kubectl -n nginx-gateway get pods,svc` debe mostrar `80:30080/TCP,443:30443/TCP` |
| `404` en phpMyAdmin | Falta el nombre (`--resolve` o `/etc/hosts`), la línea de `/etc/hosts` no apunta a una IP actual del CLB, o las HTTPRoute no están aceptadas | 7.2 / 7.3 / 7.5 |
| HTTPRoute con `Accepted False` y `NotAllowedByListeners` | La ruta no está en el namespace `lab` (el Gateway solo acepta rutas de `lab`) | Aplica `k8s/phpmyadmin/httproute.yaml` sin cambiar su namespace |
| `ImagePullBackOff` en MariaDB | Etiqueta de imagen mal escrita | `kubectl -n lab describe pod mariadb-0`; debe ser `docker.io/library/mariadb:12.3.4` |
| `kubectl -n lab get mariadb` se queda en `READY False` | El operador sigue configurando la replicación, o hay un error | Espera unos minutos; `kubectl -n lab describe mariadb mariadb` y `kubectl -n mariadb-operator logs deploy/mariadb-operator` |
| Tras un *failover*, una réplica `1/2` que se reinicia; en su log, `Got fatal error 1236` o `error code: 1950` | La réplica no puede seguir el binlog del nuevo primario | Es lo que arregla la recuperación automática (5, `replica.recovery`). Con 1236 empieza enseguida; con otros errores, a los 5 min (`errorDurationThreshold`). Mira `kubectl -n lab get mariadb -w` (`Recovering replicas`) y `kubectl -n lab get jobs` |
| `helm upgrade … mariadb-cluster` con un error del *webhook* (`failed calling webhook`) | El operador todavía no estaba listo | Espera a que los 3 pods de 5.1 estén `Running` y repite 5.2 |
| AWS terminó un worker Spot: nodo `NotReady`, pods de MariaDB en `Terminating` que no desaparecen, `dial tcp <IP>:10250: … no route to host` | AWS recuperó la instancia por falta de capacidad Spot. Kubernetes no mueve los pods de un StatefulSet mientras el nodo exista | [recuperacion-caida-worker.md](recuperacion-caida-worker.md): borrar el nodo, `terraform apply` y repartir la carga (validado el 2026-12-06, sin pérdida de datos) |
| Pods de MariaDB en `Pending` por `Insufficient memory` | Workers de 2 GB | `worker_instance_type = "c7i-flex.large"` (paso 1) |
| `Access denied for user` en phpMyAdmin | Contraseña mal copiada, o usuario `root` (no se usa en la web) | Usuario `lab` y la contraseña de 7.4 |
| phpMyAdmin: `mysqli::real_connect(): (HY000/2002)` | MariaDB no está lista o el Service `mariadb-primary` no tiene primario | `kubectl -n lab get mariadb` debe estar `True`; `kubectl -n lab get endpoints mariadb-primary` |
| El barrido dice que un disco está `in-use` | El clúster sigue vivo con ese PVC | Ejecuta `scripts/destroy.sh` (o `scripts/k8s-teardown.sh` sin `--sweep-only`) |
| `k8s-teardown.sh` se corta con `timed out waiting for the condition` tras `helm uninstall mariadb` | El operador no está corriendo y nadie quita el *finalizer* de los `User`, `Grant` o `Database` | Comprueba `kubectl -n mariadb-operator get pods`. Si el operador no puede volver: `kubectl -n lab get users,grants,databases` y, para cada uno, `kubectl -n lab patch <tipo>/<nombre> --type=merge -p '{"metadata":{"finalizers":[]}}'`. Repite el script |
| `destroy.sh` se para en ① con `No coinciden custom-values.yaml … y terraform.tfvars` | `env_prefix` o `aws_region` distintos en los dos ficheros | Corrige el que esté mal (paso 1) y repite |
| `destroy.sh` se para en ① con `No se pudieron leer env_prefix / aws_region` | Falta `terraform init` o `terraform.tfvars` | `terraform init` y repite |
| `destroy.sh` se para en ② con `El contexto 'dev-k8s' apunta a …` | kubeconfig de un despliegue anterior | `source scripts/setup-kubeconfig.sh` y repite. No se ha destruido nada |
| `destroy.sh` se para en ② con `El API server … no responde` | El contexto es correcto pero el clúster no contesta | Revisa el clúster (red, puerto 6443, nodos). No se ha destruido nada |
| `destroy.sh` se para en ③ | `k8s-teardown.sh` devolvió `1`: quedan PVs de EBS, o discos o snapshots del driver sin borrar (por ejemplo, sin terminal interactiva y sin `--yes`) | Revisa los mensajes del teardown; `kubectl -n kube-system logs deploy/ebs-csi-controller -c ebs-plugin`. Si solo faltaba confirmar, repite con `--yes`. No se ha destruido nada |
| `destroy.sh` se para en ④ con `Siguen vivos balanceadores dev-k8s-*` | Un balanceador que Terraform ya no conoce (creado a mano o de un despliegue anterior) sigue cobrando | Bórralo en la consola (EC2 → Load Balancers) o con `aws elb delete-load-balancer --load-balancer-name <nombre>` (Classic) y repite |

---

## 10. Archivos del laboratorio y fuentes

| Archivo | Contenido |
|---|---|
| `k8s/01-nginx-deployment/nginx.yaml` | Deployment + Service de prueba |
| `k8s/aws-ebs-csi-driver/custom-values.yaml` | Driver EBS: región, etiquetas y StorageClass `gp3` |
| `k8s/nginx-gateway-fabric/custom-values.yaml` | NGINX Gateway Fabric: NodePort 30080/30443 → listeners 80/443 |
| `k8s/nginx-gateway-fabric/gateway.yaml` | Gateway `lab-gateway`: listeners HTTP 80 y HTTPS 443 (Secret `lab-gateway-tls`), solo rutas del namespace `lab` |
| `docs/certificados-https.md` | CA local del HTTPS: por qué, seguridad, crear, instalar, renovar y quitar. Diseño de la opción con cert-manager |
| `docs/recuperacion-caida-worker.md` | Qué hacer si AWS termina un worker Spot: pasos y salidas del incidente real del 2026-12-06 |
| `k8s/mariadb-operator/custom-values.yaml` | mariadb-operator: operador, webhook y cert-controller (CRD en su propio chart) |
| `k8s/mariadb/custom-values.yaml` | MariaDB (chart `mariadb-cluster`): 3 réplicas, replicación con failover automático y recuperación de réplicas (copia física en un PVC gp3 de 2 GiB), gp3 1 GiB, usuario `lab` |
| `k8s/phpmyadmin/phpmyadmin.yaml` | phpMyAdmin: Deployment + Service hacia `mariadb-primary` |
| `k8s/phpmyadmin/httproute.yaml` | HTTPRoute de phpMyAdmin (HTTPS) y redirección de HTTP a HTTPS |
| `scripts/destroy.sh` | Destrucción completa con controles entre pasos (paso 8) |
| `scripts/k8s-teardown.sh` | Destrucción de lo que Terraform no controla (lo usa `destroy.sh`) |
| `iam.tf`, `instances.tf`, `variables.tf` | Política EBS CSI, IMDS y tipo de worker |
| `clb.tf`, `security_group.tf`, `security_group_rules.tf`, `outputs.tf` | Classic Load Balancer público delante del Gateway, su SG, sus reglas, la regla `worker_nodeport` solo desde el CLB y salidas `clb_dns_name` / `clb_hosts_hint` |

Cada `custom-values.yaml` lleva en su cabecera la versión fijada del chart y el comando de instalación; cada manifiesto, el comando para aplicarlo.

**Fuentes:**
- [AWS EBS CSI driver](https://github.com/kubernetes-sigs/aws-ebs-csi-driver) · [Política `AmazonEBSCSIDriverPolicyV2`](https://docs.aws.amazon.com/aws-managed-policy/latest/reference/AmazonEBSCSIDriverPolicyV2.md)
- [Gateway API: versiones publicadas](https://github.com/kubernetes-sigs/gateway-api/releases) · [Gateway API v1.6 (blog de Kubernetes)](https://kubernetes.io/blog/2026/08/03/gateway-api-v1-6-release/) · [Retirada de ingress-nginx (blog de Kubernetes)](https://kubernetes.io/blog/2025/11/11/ingress-nginx-retirement/)
- [NGINX Gateway Fabric (tabla de compatibilidad en el README)](https://github.com/nginx/nginx-gateway-fabric)
- [mariadb-operator](https://github.com/mariadb-operator/mariadb-operator) · [Replicación y failover](https://github.com/mariadb-operator/mariadb-operator/blob/main/docs/replication.md) · [Services de alta disponibilidad](https://github.com/mariadb-operator/mariadb-operator/blob/main/docs/high_availability.md)
- [MariaDB: ciclo de vida (endoflife.date)](https://endoflife.date/mariadb) · [Imagen oficial `mariadb` en Docker Hub](https://hub.docker.com/_/mariadb) · [Imagen oficial `phpmyadmin` en Docker Hub](https://hub.docker.com/_/phpmyadmin)
- [Classic Load Balancer: introducción ("previous generation")](https://docs.aws.amazon.com/elasticloadbalancing/latest/classic/introduction.html) · [Health checks del Classic](https://docs.aws.amazon.com/elasticloadbalancing/latest/classic/elb-healthchecks.html)
