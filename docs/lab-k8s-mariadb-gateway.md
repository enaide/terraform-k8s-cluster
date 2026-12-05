# Laboratorio — Deployment, MariaDB 12.3 LTS con operador (StatefulSet + EBS), Gateway API y phpMyAdmin

| Campo | Valor |
|---|---|
| Clúster | `dev-k8s` (kubeadm sobre EC2) · `eu-south-2a` · 1 control plane + 2 workers `c7i-flex.large` |
| Stack | Gateway API **v1.6.3** (canal Standard) con **NGINX Gateway Fabric 2.8.1** · **MariaDB 12.3.4** (LTS) con **mariadb-operator 26.10.2** · **phpMyAdmin 5.2.3** · AWS EBS CSI driver 2.68.1. Sustituye desde el 2026-12-05 a ingress-nginx, MongoDB y mongo-express |
| Validado | Pasos 1-3 (infraestructura, Deployment y EBS CSI): sin cambios respecto al stack anterior, validados el 2026-12-04 con Kubernetes `v1.36.7`, Calico `v3.33.1` y kernel 6.12. ⚠️ **Pasos 4-8 sin validar en un clúster vivo**: los manifiestos y valores se comprobaron el 2026-12-05 con `helm template` sobre los charts fijados y contra el esquema de los CRD (Gateway API v1.6.3 y mariadb-operator 26.10.2), y los nombres de objetos se sacaron del código fuente de cada proyecto. Las salidas "Esperado" de esos pasos salen de la documentación oficial, no de una ejecución real |
| Requisito | [Inicio rápido del README](../README.md#inicio-rápido) (pasos 1-5) completado y `kubectl` apuntando a `dev-k8s` |

> **Regla de oro:** los discos de MariaDB los crea Kubernetes, **no Terraform**, y `terraform destroy` **no los borra**. Al terminar, **siempre** ejecuta `scripts/destroy.sh` (paso 8). Hace en orden `scripts/k8s-teardown.sh` → `terraform destroy` → `scripts/k8s-teardown.sh --sweep-only`, y se para si un paso falla.

---

## Índice

0. [Mapa y prerrequisitos](#0-mapa-y-prerrequisitos)
1. [Preparar la infraestructura](#1-preparar-la-infraestructura-una-vez)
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
    CLB --> SG["SG worker_nodeport<br/>TCP 30080/30443<br/>solo desde el CLB"]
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
| **Gateway API v1.6.3** | Gateway API no tiene versiones LTS: elegimos la última de la rama 1.6 (3 parches, el último del 2026-10-06), más madura que la 1.7.0 (2026-10-29, sin parches). Es la que usa NGINX Gateway Fabric 2.8.1 |
| **NGINX Gateway Fabric** | La implementación de Gateway API de NGINX: mismo motor que ingress-nginx, pero mantenida. Tiene dos partes: un **controlador** que lee los recursos y un **nginx por Gateway** que atiende el tráfico |
| **Un solo CLB para todas las apps** | En modo TCP el CLB solo pasa el tráfico. Quien lee el nombre (`Host` en HTTP, SNI en HTTPS) y reparte a cada app es el Gateway. Las apps usan `ClusterIP` |
| **El Gateway sigue en NodePort** | El CLB entrega en los puertos 30080/30443 de los dos workers. Cada NodePort corresponde a un *listener* del Gateway (80 y 443) |
| **Entrada solo por el CLB** | La regla `worker_nodeport` abre **solo** 30080 y 30443, y **solo** al security group del CLB. Un `curl` directo a `<IP_worker>:30080` no responde (validado el 2026-12-04) |
| **HTTPS con certificado autofirmado** | El Gateway abre el HTTPS con un certificado que creas tú en el paso 4.3 (nunca se guarda en el repositorio). phpMyAdmin solo se sirve por HTTPS: el HTTP redirige |
| **mariadb-operator** | Un programa dentro del clúster que hace de administrador de bases de datos: a partir de un recurso `MariaDB` crea el StatefulSet, configura la replicación y, si cae el primario, promueve una réplica. Usa la imagen **oficial** de MariaDB (con parches), no la de Bitnami |
| **MariaDB 12.3 LTS** | GA el 2026-05-28, soporte de la comunidad hasta el 2029-06-12 (según endoflife.date). Es la primera versión del nuevo modelo en el que cada `.3` es LTS |
| **MariaDB nunca se expone** | Solo tiene Services `ClusterIP`. Desde internet solo se llega a phpMyAdmin, por HTTPS y con login |
| **EBS CSI driver** | Sin *cloud provider*, Kubernetes no sabe crear discos en AWS. Este driver lo hace |

**Coste** (precios consultados el 2026-11-25 en `eu-south-2a`; el Spot cambia a diario). El stack nuevo usa los mismos recursos de AWS que el anterior:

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
kubectl config current-context
```
```bash
kubectl get nodes
```
| Esperado | Si no |
|---|---|
| `v4.x` · `dev-k8s` · 3 nodos `Ready` | Contexto distinto: `source scripts/setup-kubeconfig.sh`. Clúster no desplegado: paso 1 |

Repositorio de Helm del EBS CSI driver (una sola vez; `update` también arregla los índices viejos de otros repositorios):
```bash
helm repo add aws-ebs-csi-driver https://kubernetes-sigs.github.io/aws-ebs-csi-driver
```
```bash
helm repo update
```
> Los charts de NGINX Gateway Fabric (`oci://ghcr.io/nginx/charts/…`) y de mariadb-operator (`oci://ghcr.io/mariadb-operator/charts/…`) se descargan por OCI y no necesitan `repo add`.

---

## 1. Preparar la infraestructura (una vez)

Estos cambios **ya están en el repositorio**. Aquí se explica qué hacen y cómo comprobarlos.

| Archivo | Cambio | Por qué |
|---|---|---|
| `iam.tf` | `aws_iam_role_policy_attachment.worker_ebs_csi` → `AmazonEBSCSIDriverPolicyV2`, **solo en el rol de los workers** | El controlador del driver crea, adjunta y borra discos. Corre solo en los workers porque no tolera el *taint* del control plane. La política V2 solo puede gestionar volúmenes con `ebs.csi.aws.com/cluster=true`, así que no puede borrar los discos raíz |
| `instances.tf` | `metadata_options` (IMDSv2 `required`, `http_put_response_hop_limit = 2`) en todas las instancias | Los pods del driver están a un salto de la máquina y necesitan el servicio de metadatos |
| `clb.tf` y `security_group_rules.tf` | Classic Load Balancer público con listeners TCP 80 → 30080 y 443 → 30443 hacia los dos workers. La regla `worker_nodeport` solo abre 30080/30443 al security group del CLB | Una sola entrada para todas las apps, que Terraform crea y borra. Nadie puede saltarse el CLB entrando por la IP de un worker |
| `variables.tf` / `terraform.tfvars` | `worker_instance_type = "c7i-flex.large"` (4 GB) | Con `t3.small` (2 GB) no caben con margen 3 réplicas de base de datos + Gateway + operador + driver. ⚠️ El consumo con el stack nuevo no se ha medido: la suma de *requests* de los valores del repositorio es parecida a la del stack anterior (validado con 4 GB: el worker más cargado pedía 898 Mi) |

> `c7i-flex.large` ya es el valor por defecto de `worker_instance_type` en `variables.tf`: no hace falta ponerlo en `terraform.tfvars`.
>
> ⚠️ **Si cambias `env_prefix` o `aws_region`** en `terraform.tfvars`, cambia también `dev-k8s` y `eu-south-2` en `k8s/aws-ebs-csi-driver/custom-values.yaml` (`region` y la etiqueta `Project`) y pasa `ENV_PREFIX` / `AWS_REGION` a `scripts/k8s-teardown.sh`. Si no, el barrido del paso 8 no encuentra los discos y siguen cobrando. `scripts/destroy.sh` compara los dos ficheros y se para, sin destruir nada, si no coinciden.

**1.1 · Planificar** (con el clúster destruido)
```bash
terraform plan -out=tfplan
```
| Esperado | Si no |
|---|---|
| `Plan: 63 to add, 0 to change, 0 to destroy.` (53 de base + la política del EBS CSI + 2 reglas de Typha + 7 del CLB: el balanceador, su SG, 4 reglas y la regla `worker_nodeport`, que pasa de 1 a 2; comprobado con `terraform plan` el 2026-12-04; el cambio de stack no añade recursos) e `instance_type = "c7i-flex.large"` ×3 | `change`/`destroy` → quedaba estado de un despliegue anterior: `terraform destroy` y vuelve a planificar |

**1.2 · Aplicar y conectar kubectl**
```bash
terraform apply tfplan
```
```bash
source scripts/setup-kubeconfig.sh
```
| Esperado |
|---|
| `Apply complete! Resources: 63 added` y `✅ CLÚSTER LISTO` (validado el 2026-12-04) |
| `terraform output clb_dns_name` muestra `dev-k8s-clb-….eu-south-2.elb.amazonaws.com` |
| 3 nodos `Ready` y contexto `* dev-k8s` |

**1.3 · Comprobar IMDS** (opcional)
```bash
aws ec2 describe-instances --profile dev --region eu-south-2 --filters "Name=tag:Name,Values=dev-k8s-*" "Name=instance-state-name,Values=running" --query "Reservations[].Instances[].[Tags[?Key=='Name']|[0].Value,InstanceType,MetadataOptions.HttpTokens,MetadataOptions.HttpPutResponseHopLimit]" --output table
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
helm upgrade --install aws-ebs-csi-driver aws-ebs-csi-driver/aws-ebs-csi-driver --kube-context dev-k8s --namespace kube-system --version 2.68.1 -f k8s/aws-ebs-csi-driver/custom-values.yaml --wait --timeout 5m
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
aws ec2 describe-volumes --profile dev --region eu-south-2 --filters Name=tag:Project,Values=dev-k8s Name=tag:ManagedBy,Values=aws-ebs-csi-driver --query "Volumes[].[VolumeId,Size,VolumeType,Encrypted,State]" --output table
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

> ⚠️ **Paso sin validar en un clúster vivo.** Valores y manifiestos comprobados con `helm template` (chart 2.8.1) y contra el esquema de Gateway API v1.6.3. NGINX Gateway Fabric 2.8.1 declara soporte para Kubernetes 1.32+ (el clúster usa 1.36).

Archivos: `k8s/nginx-gateway-fabric/custom-values.yaml` (chart) y `k8s/nginx-gateway-fabric/gateway.yaml` (el Gateway).

| Valor | Qué hace |
|---|---|
| `nginx.service.type: NodePort` | El CLB de Terraform (`clb.tf`) envía a estos puertos. No es `LoadBalancer` (el de serie) porque el clúster no tiene *cloud provider* |
| `nginx.service.nodePorts`: `30080 → listener 80` y `30443 → listener 443` | Puertos fijos: `clb.tf` (`local.clb_ports`) y la regla `worker_nodeport` usan los mismos números. **Cada NodePort debe corresponder a un listener del Gateway**: si no, el chart lo ignora |
| `nginx.service.externalTrafficPolicy: Cluster` | De serie es `Local`: el worker sin pod nginx no respondería y el CLB lo marcaría `OutOfService`. Con `Cluster`, kube-proxy reenvía desde cualquier worker |
| `nginxGateway.gatewayClassName: nginx` | Nombre de la GatewayClass que crea el chart |
| `resources` (controlador y nginx) | Mínimo acotado |

**Los tres recursos de Gateway API en este laboratorio:**

| Recurso | Nombre | Quién lo crea | Qué dice |
|---|---|---|---|
| `GatewayClass` | `nginx` | El chart (4.2) | "Los Gateways de esta clase los atiende NGINX Gateway Fabric" |
| `Gateway` | `lab-gateway` (namespace `nginx-gateway`) | Tú, con `gateway.yaml` (4.4) | Escucha en el 80 (HTTP) y en el 443 (HTTPS con el certificado `lab-gateway-tls`). Solo acepta rutas del namespace `lab` |
| `HTTPRoute` | `phpmyadmin` y `phpmyadmin-redirect` (namespace `lab`) | Tú, con `k8s/phpmyadmin/httproute.yaml` (7.2) | "Las peticiones a `phpmyadmin.lab.local` van al Service `phpmyadmin`" |

**4.1 · Instalar los CRD de Gateway API** (canal Standard, v1.6.3)

Gateway API no viene con Kubernetes: sus tipos (`Gateway`, `HTTPRoute`…) se instalan como CRD. El chart de NGINX Gateway Fabric no los instala.
```bash
kubectl --context dev-k8s apply --server-side -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.6.3/standard-install.yaml
```
```bash
kubectl get crd -o name | grep gateway.networking.k8s.io
```
| Esperado |
|---|
| 10 CRD, entre ellos `gatewayclasses`, `gateways`, `httproutes` y `referencegrants` (el fichero v1.6.3 contiene 10, comprobado el 2026-12-05) |

**4.2 · Instalar NGINX Gateway Fabric**
```bash
helm upgrade --install ngf oci://ghcr.io/nginx/charts/nginx-gateway-fabric --kube-context dev-k8s --namespace nginx-gateway --create-namespace --version 2.8.1 -f k8s/nginx-gateway-fabric/custom-values.yaml --wait --timeout 5m
```
```bash
kubectl -n nginx-gateway get pods
```
```bash
kubectl get gatewayclass
```
| Esperado |
|---|
| Pod `ngf-nginx-gateway-fabric-…` `Running` (es el controlador; todavía no hay nginx) y GatewayClass `nginx` con `ACCEPTED True` |

**4.3 · Crear el certificado TLS del Gateway** (autofirmado, válido 7 días)

El listener HTTPS necesita un certificado y su clave privada. La clave no va al repositorio: se crea en una carpeta temporal, se guarda en un Secret y se borra.
```bash
TLS_DIR=$(mktemp -d)
```
```bash
openssl req -x509 -newkey rsa:2048 -nodes -days 7 -subj "/CN=*.lab.local" -addext "subjectAltName=DNS:*.lab.local" -keyout "$TLS_DIR/tls.key" -out "$TLS_DIR/tls.crt"
```
```bash
kubectl -n nginx-gateway create secret tls lab-gateway-tls --cert="$TLS_DIR/tls.crt" --key="$TLS_DIR/tls.key"
```
```bash
rm -rf "$TLS_DIR"
```
| Esperado |
|---|
| `secret/lab-gateway-tls created` |

> El navegador avisará de que el certificado no es de confianza (lo firmas tú, no una autoridad). Es lo esperado en el laboratorio. En producción se usaría cert-manager con Let's Encrypt y un dominio real.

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
aws elb describe-instance-health --profile dev --region eu-south-2 --load-balancer-name dev-k8s-clb --query "InstanceStates[].[InstanceId,State]" --output table
```
```bash
terraform output -raw clb_dns_name; echo
```
```bash
curl -s -o /dev/null -w "%{http_code}\n" http://<CLB_DNS>/
```
```bash
terraform output worker_public_ips
```
```bash
curl -s -o /dev/null -w "%{http_code}\n" --max-time 5 http://<IP_worker_1>:30080/
```
| Esperado | Por qué |
|---|---|
| Los dos workers `InService` (unos 30 s después de crear el Gateway: 3 comprobaciones seguidas cada 10 s) | Con `externalTrafficPolicy: Cluster` responde también el worker que no tiene el pod nginx |
| `404` por el nombre del CLB, **sin** `:30080` | Todavía no hay ninguna HTTPRoute: el servidor por defecto del Gateway responde `404` |
| Directo a un worker por `:30080`: `000` (*timeout*) | La regla `worker_nodeport` solo acepta tráfico del CLB. Es correcto (validado el 2026-12-04) |

> Por HTTPS sin un nombre conocido (`curl -k https://<CLB_DNS>/`) el Gateway **corta la conexión TLS** (`curl` devuelve `000` y un error de *handshake*) en lugar de dar `404`: su servidor HTTPS por defecto usa `ssl_reject_handshake on` (código de NGINX Gateway Fabric 2.8.1). Por HTTPS hay que llamar siempre por el nombre de la app (paso 7.3).

---

## 5. MariaDB 12.3 con mariadb-operator (3 réplicas)

> ⚠️ **Paso sin validar en un clúster vivo.** Valores comprobados con `helm template` (charts 26.10.2) y el recurso `MariaDB` contra el esquema de su CRD.

Archivos: `k8s/mariadb-operator/custom-values.yaml` (el operador) y `k8s/mariadb/custom-values.yaml` (la base de datos).

**Cómo encajan las piezas:**

| Release de Helm | Chart (26.10.2) | Namespace | Qué instala |
|---|---|---|---|
| `mariadb-operator-crds` | `mariadb-operator-crds` | `mariadb-operator` | Los tipos nuevos: `MariaDB`, `Database`, `User`, `Backup`… |
| `mariadb-operator` | `mariadb-operator` | `mariadb-operator` | El operador, su *webhook* (valida los recursos antes de guardarlos) y su *cert-controller* (le genera el certificado; no hace falta cert-manager) |
| `mariadb` | `mariadb-cluster` | `lab` | **Un solo** recurso `MariaDB`. Todo lo demás lo crea el operador |

| Valor (`k8s/mariadb/custom-values.yaml`) | De serie | Laboratorio | Por qué |
|---|---|---|---|
| `fullnameOverride` | — | `mariadb` | Nombre fijo: pods `mariadb-0/1/2`, Services `mariadb-primary` / `mariadb-secondary`, PVC `storage-mariadb-N`. Sin él, el recurso se llamaría `mariadb-mariadb-cluster` |
| `mariadb.image` | `mariadb:12.3.3` (la del operador) | `docker.io/library/mariadb:12.3.4` | Imagen oficial, último parche de la 12.3 LTS (etiqueta comprobada en Docker Hub el 2026-12-05) |
| `mariadb.replicas` | `3` | `3` | Un primario y dos réplicas |
| `mariadb.galera.enabled` | `true` | `false` | Galera es multi-primario y más complejo. Aquí, replicación clásica primario → réplicas |
| `mariadb.replication` | — | `enabled: true`, `primary.autoFailover: true` | Replicación semisíncrona (de serie en el operador) y cambio de primario automático si cae |
| `mariadb.rootPasswordSecretKeyRef` | `generate: true` | Secret `mariadb-root`, clave `password`, `generate: true` | El operador genera la contraseña de root |
| `mariadb.database` / `username` / `passwordSecretKeyRef` | — | Base de datos `lab`, usuario `lab`, Secret `mariadb-lab` (`generate: true`) | Usuario con permisos **solo** sobre `lab`. Es el que entra por phpMyAdmin: root nunca entra por la web |
| `mariadb.storage` | `1Gi` | `1Gi` en `gp3` | Mínimo de gp3: menos coste |
| `mariadb.resources` | — | 250m/256Mi → 500m/512Mi | Acotado y conocido |

**Contraseñas:** no van en ningún archivo. El operador las genera y las guarda en los Secrets `mariadb-root` y `mariadb-lab` (clave `password`).

**5.1 · Instalar el operador** (primero los CRD, después el operador)
```bash
helm upgrade --install mariadb-operator-crds oci://ghcr.io/mariadb-operator/charts/mariadb-operator-crds --kube-context dev-k8s --namespace mariadb-operator --create-namespace --version 26.10.2 --wait --timeout 5m
```
```bash
helm upgrade --install mariadb-operator oci://ghcr.io/mariadb-operator/charts/mariadb-operator --kube-context dev-k8s --namespace mariadb-operator --version 26.10.2 -f k8s/mariadb-operator/custom-values.yaml --wait --timeout 5m
```
```bash
kubectl -n mariadb-operator get pods
```
| Esperado |
|---|
| 3 pods `Running`: `mariadb-operator-…`, `mariadb-operator-webhook-…` y `mariadb-operator-cert-controller-…` |

**5.2 · Crear la base de datos** (tarda unos minutos: los miembros arrancan de uno en uno y el operador configura la replicación)
```bash
helm upgrade --install mariadb oci://ghcr.io/mariadb-operator/charts/mariadb-cluster --kube-context dev-k8s --namespace lab --create-namespace --version 26.10.2 -f k8s/mariadb/custom-values.yaml
```
Sigue el progreso hasta que `READY` sea `True` (Ctrl+C para salir):
```bash
kubectl -n lab get mariadb -w
```
| Esperado | Por qué |
|---|---|
| `mariadb   True   Running   mariadb-0   ReplicasFirstPrimaryLast` | Columnas `READY`, `STATUS`, `PRIMARY`, `UPDATES`. El operador elige `mariadb-0` como primario al crearla |

> El `helm` no lleva `--wait`: el chart solo crea el recurso `MariaDB`, que Helm da por listo al instante. Quien sabe cuándo está lista la base de datos es el operador, y lo dice en `READY`.

**5.3 · Comprobar**
```bash
kubectl -n lab get sts,pods,pvc,svc -o wide
```
| Esperado | Por qué |
|---|---|
| `statefulset.apps/mariadb 3/3` · pods `mariadb-0`, `mariadb-1`, `mariadb-2` `Running` con `2/2` contenedores | Nombres estables y ordenados (StatefulSet). Cada pod lleva MariaDB y un *agent* del operador |
| PVC `storage-mariadb-0/1/2` `Bound`, `1Gi`, `gp3` | Un disco por réplica (`volumeClaimTemplates`) |
| Services `mariadb-primary` y `mariadb-secondary` (y otros internos del operador) | `-primary` apunta solo al primario (escrituras); `-secondary`, a las réplicas (lecturas) |
| Con 2 workers, uno aloja 2 réplicas | La anti-afinidad estricta del operador (`affinity.antiAffinityEnabled`) es opcional y no se activa: con ella, la tercera réplica se quedaría `Pending`. Si cae el worker con 2 réplicas, no queda ninguna réplica sana para el failover hasta que vuelvan |

Los 3 discos en AWS:
```bash
aws ec2 describe-volumes --profile dev --region eu-south-2 --filters Name=tag:Project,Values=dev-k8s Name=tag:ManagedBy,Values=aws-ebs-csi-driver --query "Volumes[].[VolumeId,Size,State,Tags[?Key=='kubernetes.io/created-for/pvc/name']|[0].Value]" --output table
```
| Esperado |
|---|
| 3 volúmenes de `1` GiB `in-use`, uno por cada `storage-mariadb-N` |

---

## 6. Replicación, persistencia y failover

> ⚠️ **Paso sin validar en un clúster vivo.** Los comandos SQL se ejecutan con el cliente `mariadb` dentro del contenedor `mariadb` de cada pod (nombre sacado del código del operador).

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

**6.3 · Escribir un dato en el primario**

Se escribe a través del Service `mariadb-primary`, así que funciona sea cual sea el pod primario:
```bash
kubectl -n lab exec mariadb-0 -c mariadb -- mariadb -uroot -p"$MARIADB_ROOT_PASSWORD" -h mariadb-primary -e "CREATE TABLE IF NOT EXISTS lab.pruebas (id INT AUTO_INCREMENT PRIMARY KEY, msg VARCHAR(100)); INSERT INTO lab.pruebas (msg) VALUES ('hola persistencia'); SELECT COUNT(*) AS filas FROM lab.pruebas;"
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
kubectl get pv $(kubectl -n lab get pvc storage-mariadb-0 -o jsonpath='{.spec.volumeName}') -o jsonpath='{.spec.csi.volumeHandle}{"\n"}'
```
Apunta el `vol-…`.

**6.6 · Provocar un failover: borrar el pod primario** (si en 6.2 el primario no era `mariadb-0`, cambia el nombre aquí y en 6.5)
```bash
kubectl -n lab delete pod mariadb-0 --wait=false
```
```bash
kubectl -n lab get mariadb -w
```
| Esperado (según la documentación del operador) | Por qué |
|---|---|
| `STATUS` pasa por `Switching primary to 'mariadb-1'` (o `mariadb-2`) y vuelve a `Running` con otro `PRIMARY` | `autoFailover: true`: el operador promueve la réplica sana más al día y la otra se conecta a ella. El Service `mariadb-primary` pasa a apuntar al nuevo primario |

**6.7 · El pod vuelve con su mismo disco y su dato**
```bash
kubectl -n lab wait pod/mariadb-0 --for=condition=Ready --timeout=300s
```
```bash
kubectl get pv $(kubectl -n lab get pvc storage-mariadb-0 -o jsonpath='{.spec.volumeName}') -o jsonpath='{.spec.csi.volumeHandle}{"\n"}'
```
```bash
kubectl -n lab exec mariadb-0 -c mariadb -- mariadb -uroot -p"$MARIADB_ROOT_PASSWORD" -e "SELECT msg FROM lab.pruebas;"
```
```bash
kubectl -n lab get mariadb mariadb -o jsonpath='{.status.replication.roles}{"\n"}'
```
| Esperado | Por qué |
|---|---|
| **El mismo `vol-…`** que en 6.5 y `hola persistencia` | El StatefulSet vuelve a crear `mariadb-0` y lo enlaza con **su** PVC `storage-mariadb-0`. El dato vive en el disco EBS, no en el pod |
| `mariadb-0` vuelve como `Replica` | ⚠️ El operador no devuelve el primario solo. Para elegirlo a mano: `kubectl -n lab patch mariadb mariadb --type=merge -p '{"spec":{"replication":{"primary":{"podIndex":0}}}}'` (*switchover*, documentado por el operador) |

---

## 7. phpMyAdmin

> ⚠️ **Paso sin validar en un clúster vivo.** HTTPRoutes comprobadas contra el esquema de Gateway API v1.6.3.

Archivos: `k8s/phpmyadmin/phpmyadmin.yaml` (Deployment + Service) y `k8s/phpmyadmin/httproute.yaml` (rutas). Imagen oficial `phpmyadmin:5.2.3`.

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
kubectl -n lab get httproute phpmyadmin -o jsonpath='{.status.parents[0].conditions[?(@.type=="Accepted")].status}{"\n"}'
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
curl -s -o /dev/null -w "%{http_code} %{redirect_url}\n" --resolve phpmyadmin.lab.local:80:<IP_CLB> http://phpmyadmin.lab.local/
```
```bash
curl -sk -o /dev/null -w "%{http_code}\n" --resolve phpmyadmin.lab.local:443:<IP_CLB> https://phpmyadmin.lab.local/
```
| Esperado | Por qué |
|---|---|
| `301 https://phpmyadmin.lab.local/` | La ruta `phpmyadmin-redirect` manda al HTTPS |
| `200` | La ruta `phpmyadmin` lleva a la pantalla de login (`-k`: el certificado es autofirmado) |

**7.4 · Contraseña del usuario `lab`**
```bash
kubectl -n lab get secret mariadb-lab -o jsonpath='{.data.password}' | base64 -d; echo
```

**7.5 · Abrir en el navegador**

El navegador no deja elegir la IP: apunta el nombre a una IP del CLB en tu `/etc/hosts` (vale cualquiera de las que dio `dig`). ⚠️ AWS no dice si esas IP son fijas, y cada despliegue crea un CLB nuevo con otras IP. Si deja de cargar, repite `dig` y corrige la línea.
```bash
echo "<IP_CLB> phpmyadmin.lab.local" | sudo tee -a /etc/hosts
```
Abre `https://phpmyadmin.lab.local`, acepta el aviso del certificado autofirmado y entra con `lab` / la contraseña de 7.4. Verás la base de datos `lab` con la tabla `pruebas` del paso 6.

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
| 1 · Kubernetes (si el clúster responde) | Borra las HTTPRoute y phpMyAdmin (`kubectl delete -f`). `helm uninstall` de `mariadb` **antes** que `mariadb-operator` y `mariadb-operator-crds` (sin operador, el borrado del recurso `MariaDB` se quedaría atascado). Borra el Gateway **antes** de `helm uninstall ngf`, para que el controlador retire su nginx y su Service. Borra el Deployment de prueba. **Borra los PVC** (ni Helm ni el operador los borran). Espera a que el driver borre los discos (máx. 5 min). Desinstala el driver el último y borra los namespaces `lab`, `nginx-gateway` y `mariadb-operator`. Avisa si hay algún Service `LoadBalancer`. Los CRD de Gateway API se quedan: no crean nada en AWS y desaparecen con el clúster |
| 2 · AWS (siempre) | Busca discos y snapshots con `Project=dev-k8s` + `ManagedBy=aws-ebs-csi-driver`. Borra los discos `available` y los snapshots (pide confirmación o usa `--yes`). Los discos raíz de Terraform no llevan esas etiquetas |
| Resultado | Código `0` si no queda nada; `1` si queda algo o no se pudo comprobar (fallo al consultar Kubernetes o AWS). Si una orden falla antes (o pulsas Ctrl+C), se corta con el código de esa orden y el aviso `❌ El script se cortó antes de terminar`. Con Ctrl+C también avisa y termina por la señal, así que `destroy.sh` se para. Si no puede consultar los PVs, **no** desinstala el driver |

| Esperado | Si no |
|---|---|
| `Destroy complete! Resources: 63 destroyed.` (validado el 2026-12-04; el CLB lo borra `terraform destroy`, sin script), resumen con todas las líneas en ✅ y código `0` (el código `0` significa que no queda nada en Terraform ni en AWS) | El resumen marca con ❌ el paso donde se paró y el mensaje dice qué hacer. Ver [Resolución de problemas](#9-resolución-de-problemas) |

> ⚠️ **Estado de la validación**: `destroy.sh` se validó con un clúster vivo el 2026-12-04 (solo ingress-nginx) y la fase de Kubernetes de `k8s-teardown.sh` el 2026-12-05 con el stack anterior (MongoDB y sus 3 PVC). **Sin validar con el stack nuevo**: el orden Gateway → NGINX Gateway Fabric y MariaDB → operador → CRD, y el borrado de los PVC `storage-mariadb-N`. La parte de AWS (barrido y comprobación de instancias y balanceadores) no cambia.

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
| No aparece el Service `lab-gateway-nginx`, o sin `30080`/`30443` | El Gateway no se creó, o los NodePort de `custom-values.yaml` no coinciden con los puertos de sus listeners | `kubectl -n nginx-gateway get gateway,svc`; revisa `nginx.service.nodePorts` (`listenerPort` 80 y 443) |
| `curl` a `<IP_worker>:30080` sin respuesta (`000`) | Es lo esperado: el NodePort solo acepta tráfico del CLB | Entra por el CLB: `terraform output -raw clb_dns_name` (puerto 80) |
| `curl` al CLB: `Could not resolve host` | El nombre DNS de un balanceador recién creado puede tardar unos minutos en existir | Espera y repite |
| `curl` al CLB sin respuesta, o workers `OutOfService` en 4.5 | El Gateway no existe o su pod nginx no está listo, o los NodePort no coinciden con `clb.tf` | `kubectl -n nginx-gateway get pods,svc`: debe salir `80:30080/TCP,443:30443/TCP` |
| `curl -k https://<CLB_DNS>/` corta la conexión (`000`) | El Gateway rechaza el TLS de nombres que no conoce | Llama por el nombre con `--resolve` (7.3) |
| `404` en phpMyAdmin | Falta el nombre (`--resolve` o `/etc/hosts`), la línea de `/etc/hosts` no apunta a una IP actual del CLB, o las HTTPRoute no están aceptadas | 7.2 / 7.3 / 7.5 |
| HTTPRoute con `Accepted False` y `NotAllowedByListeners` | La ruta no está en el namespace `lab` (el Gateway solo acepta rutas de `lab`) | Aplica `k8s/phpmyadmin/httproute.yaml` sin cambiar su namespace |
| `ImagePullBackOff` en MariaDB | Etiqueta de imagen mal escrita | `kubectl -n lab describe pod mariadb-0`; debe ser `docker.io/library/mariadb:12.3.4` |
| `kubectl -n lab get mariadb` se queda en `READY False` | El operador sigue configurando la replicación, o hay un error | Espera unos minutos; `kubectl -n lab describe mariadb mariadb` y `kubectl -n mariadb-operator logs deploy/mariadb-operator` |
| `helm upgrade … mariadb-cluster` con un error del *webhook* (`failed calling webhook`) | El operador todavía no estaba listo | Espera a que los 3 pods de 5.1 estén `Running` y repite 5.2 |
| Pods de MariaDB en `Pending` por `Insufficient memory` | Workers de 2 GB | `worker_instance_type = "c7i-flex.large"` (paso 1) |
| `Access denied for user` en phpMyAdmin | Contraseña mal copiada, o usuario `root` (no se usa en la web) | Usuario `lab` y la contraseña de 7.4 |
| phpMyAdmin: `mysqli::real_connect(): (HY000/2002)` | MariaDB no está lista o el Service `mariadb-primary` no tiene primario | `kubectl -n lab get mariadb` debe estar `True`; `kubectl -n lab get endpoints mariadb-primary` |
| Sin primario tras caer un worker | Ese worker tenía 2 de las 3 réplicas: no queda ninguna réplica sana a la que promover | Espera a que vuelvan los pods: `kubectl -n lab get pods -w` |
| El barrido dice que un disco está `in-use` | El clúster sigue vivo con ese PVC | Ejecuta `scripts/destroy.sh` (o `scripts/k8s-teardown.sh` sin `--sweep-only`) |
| `k8s-teardown.sh` se queda en `helm uninstall mariadb` | El operador no está corriendo y nadie quita el *finalizer* del recurso `MariaDB` | Comprueba `kubectl -n mariadb-operator get pods`. Si el operador no puede volver: `kubectl -n lab patch mariadb mariadb --type=merge -p '{"metadata":{"finalizers":[]}}'` y repite |
| `destroy.sh` se para en ① con `No coinciden custom-values.yaml … y terraform.tfvars` | `env_prefix` o `aws_region` distintos en los dos ficheros | Corrige el que esté mal (paso 1) y repite |
| `destroy.sh` se para en ① con `No se pudieron leer env_prefix / aws_region` | Falta `terraform init` o `terraform.tfvars` | `terraform init` y repite |
| `destroy.sh` se para en ② con `El contexto 'dev-k8s' apunta a …` | kubeconfig de un despliegue anterior | `source scripts/setup-kubeconfig.sh` y repite. No se ha destruido nada |
| `destroy.sh` se para en ② con `El API server … no responde` | El contexto es correcto pero el clúster no contesta | Revisa el clúster (red, puerto 6443, nodos). No se ha destruido nada |
| `destroy.sh` se para en ④ con `Siguen vivos balanceadores dev-k8s-*` | Un balanceador que Terraform ya no conoce (creado a mano o de un despliegue anterior) sigue cobrando | Bórralo en la consola (EC2 → Load Balancers) o con `aws elb delete-load-balancer --load-balancer-name <nombre>` (Classic) y repite |
| `destroy.sh` se para en ③ | `k8s-teardown.sh` devolvió `1`: quedan PVs de EBS, o discos o snapshots del driver sin borrar (por ejemplo, sin terminal interactiva y sin `--yes`) | Revisa los mensajes del teardown; `kubectl -n kube-system logs deploy/ebs-csi-controller -c ebs-plugin`. Si solo faltaba confirmar, repite con `--yes`. No se ha destruido nada |

---

## 10. Archivos del laboratorio y fuentes

| Archivo | Contenido |
|---|---|
| `k8s/01-nginx-deployment/nginx.yaml` | Deployment + Service de prueba |
| `k8s/aws-ebs-csi-driver/custom-values.yaml` | Driver EBS 2.68.1: región, etiquetas y StorageClass `gp3` |
| `k8s/nginx-gateway-fabric/custom-values.yaml` | NGINX Gateway Fabric 2.8.1: NodePort 30080/30443 → listeners 80/443 |
| `k8s/nginx-gateway-fabric/gateway.yaml` | Gateway `lab-gateway`: listeners HTTP 80 y HTTPS 443 (Secret `lab-gateway-tls`), solo rutas del namespace `lab` |
| `k8s/mariadb-operator/custom-values.yaml` | mariadb-operator 26.10.2: operador, webhook y cert-controller (CRD en su propio chart) |
| `k8s/mariadb/custom-values.yaml` | MariaDB 12.3.4 (chart `mariadb-cluster` 26.10.2): 3 réplicas, replicación con failover automático, gp3 1 GiB, usuario `lab` |
| `k8s/phpmyadmin/phpmyadmin.yaml` | phpMyAdmin 5.2.3: Deployment + Service hacia `mariadb-primary` |
| `k8s/phpmyadmin/httproute.yaml` | HTTPRoute de phpMyAdmin (HTTPS) y redirección de HTTP a HTTPS |
| `scripts/destroy.sh` | Destrucción completa con controles entre pasos (paso 8) |
| `scripts/k8s-teardown.sh` | Destrucción de lo que Terraform no controla (lo usa `destroy.sh`) |
| `iam.tf`, `instances.tf`, `variables.tf` | Política EBS CSI, IMDS y tipo de worker |
| `clb.tf`, `security_group_rules.tf`, `outputs.tf` | Classic Load Balancer público delante del Gateway, regla `worker_nodeport` solo desde el CLB y salidas `clb_dns_name` / `clb_hosts_hint` |

Cada `custom-values.yaml` y cada manifiesto lleva en su cabecera la versión fijada y el comando para aplicarlo.

**Fuentes:**
- [AWS EBS CSI driver](https://github.com/kubernetes-sigs/aws-ebs-csi-driver) · [Política `AmazonEBSCSIDriverPolicyV2`](https://docs.aws.amazon.com/aws-managed-policy/latest/reference/AmazonEBSCSIDriverPolicyV2.md)
- [Gateway API: versiones publicadas](https://github.com/kubernetes-sigs/gateway-api/releases) · [Gateway API v1.6 (blog de Kubernetes)](https://kubernetes.io/blog/2026/08/03/gateway-api-v1-6-release/) · [Retirada de ingress-nginx (blog de Kubernetes)](https://kubernetes.io/blog/2025/11/11/ingress-nginx-retirement/)
- [NGINX Gateway Fabric (tabla de compatibilidad en el README)](https://github.com/nginx/nginx-gateway-fabric)
- [mariadb-operator](https://github.com/mariadb-operator/mariadb-operator) · [Replicación y failover](https://github.com/mariadb-operator/mariadb-operator/blob/main/docs/replication.md) · [Services de alta disponibilidad](https://github.com/mariadb-operator/mariadb-operator/blob/main/docs/high_availability.md)
- [MariaDB: ciclo de vida (endoflife.date)](https://endoflife.date/mariadb) · [Imagen oficial `mariadb` en Docker Hub](https://hub.docker.com/_/mariadb) · [Imagen oficial `phpmyadmin` en Docker Hub](https://hub.docker.com/_/phpmyadmin)
- [Classic Load Balancer: introducción ("previous generation")](https://docs.aws.amazon.com/elasticloadbalancing/latest/classic/introduction.html) · [Health checks del Classic](https://docs.aws.amazon.com/elasticloadbalancing/latest/classic/elb-healthchecks.html)
