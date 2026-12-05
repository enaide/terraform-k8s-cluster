# Laboratorio — Deployment, MongoDB con Helm (StatefulSet + EBS), ingress-nginx y mongo-express

| Campo | Valor |
|---|---|
| Clúster | `dev-k8s` (kubeadm sobre EC2) · `eu-south-2a` · 1 control plane + 2 workers `c7i-flex.large` |
| Validado | 2026-11-25, de principio a fin sobre un despliegue real (`apply` → guía → script → `destroy`), con Kubernetes `v1.36.6`, Calico `v3.28.0` y kernel 6.1 |
| Versiones actuales | Kubernetes `v1.36.7`, Calico `v3.33.1` y kernel 6.12. Validados el 2026-12-01: clúster base, red entre nodos e ingress-nginx (paso 4). Validados el 2026-12-04: pasos 1.3, 2, 3, 4.2-4.3, 5 y 6.2. ⚠️ Los pasos 6.3-6.6 (persistencia y failover) y 7 (mongo-express) no se han repetido con ellas. El paso 8 (`destroy.sh`) se validó con clúster vivo el 2026-12-04, pero solo con ingress-nginx: ⚠️ falta probarlo con MongoDB y sus discos (PVC). **Desde el 2026-12-04 la entrada es un Classic Load Balancer (CLB)** creado por Terraform (`clb.tf`), en lugar de un NLB, porque la cuenta (plan Free) rechaza el NLB. Validado con un despliegue real el 2026-12-04: pasos 1.1-1.2 (`63 added`), 4.1-4.3 por el CLB y 8 (`destroy.sh`, `63 destroyed`). El 2026-12-05 se validaron los pasos 3, 4.1, 5 y 7.1-7.3 (mongo-express por el CLB, con la regla Ingress separada del chart) y la fase de Kubernetes de `k8s-teardown.sh` con MongoDB y sus 3 PVC. ⚠️ El paso 7.4 (navegador) no se ha repetido. Ver [Versiones y compatibilidad](../README.md#versiones-y-compatibilidad) |
| Requisito | [Inicio rápido del README](../README.md#inicio-rápido) (pasos 1-5) completado y `kubectl` apuntando a `dev-k8s` |

> **Regla de oro:** los discos de MongoDB los crea Kubernetes, **no Terraform**, y `terraform destroy` **no los borra**. Al terminar, **siempre** ejecuta `scripts/destroy.sh` (paso 8). Hace en orden `scripts/k8s-teardown.sh` → `terraform destroy` → `scripts/k8s-teardown.sh --sweep-only`, y se para si un paso falla.

---

## Índice

0. [Mapa y prerrequisitos](#0-mapa-y-prerrequisitos)
1. [Preparar la infraestructura](#1-preparar-la-infraestructura-una-vez)
2. [Prueba 1 — Deployment](#2-prueba-1--deployment)
3. [Almacenamiento — AWS EBS CSI driver](#3-almacenamiento--aws-ebs-csi-driver)
4. [ingress-nginx](#4-ingress-nginx)
5. [MongoDB con Helm (StatefulSet de 3 réplicas)](#5-mongodb-con-helm-statefulset-de-3-réplicas)
6. [Replica set, persistencia y failover](#6-replica-set-persistencia-y-failover)
7. [mongo-express](#7-mongo-express)
8. [Destrucción sin huérfanos](#8-destrucción-sin-huérfanos)
9. [Resolución de problemas](#9-resolución-de-problemas)
10. [Archivos del laboratorio y fuentes](#10-archivos-del-laboratorio-y-fuentes)

---

## 0. Mapa y prerrequisitos

**Recorrido de una petición a mongo-express:**

```mermaid
flowchart LR
    U["Tu PC<br/>navegador / curl"] -->|"http://mongo-express.lab.local<br/>(puerto 80)"| CLB["Classic LB público<br/>(Terraform, clb.tf)<br/>80 → 30080 · 443 → 30443"]
    CLB --> SG["SG worker_nodeport<br/>TCP 30080/30443<br/>solo desde el CLB"]
    SG --> NP["NodePort 30080<br/>en cualquier worker<br/>(kube-proxy)"]
    NP --> IC["Pod ingress-nginx"]
    IC -->|"regla Ingress<br/>host mongo-express.lab.local"| ME["Service + pod<br/>mongo-express"]
    ME -->|"DNS interno<br/>(sin IP de Service)"| MH["Service headless<br/>mongodb-headless"]
    MH --> M0["mongodb-0"]
    MH --> M1["mongodb-1"]
    MH --> M2["mongodb-2"]
    M0 --> P0[("PVC → EBS gp3 1 GiB")]
    M1 --> P1[("PVC → EBS gp3 1 GiB")]
    M2 --> P2[("PVC → EBS gp3 1 GiB")]
```

| Pieza | Por qué así |
|---|---|
| **Classic Load Balancer creado por Terraform** | El clúster es kubeadm, sin *cloud provider* de AWS: un Service `LoadBalancer` se quedaría en `<pending>`. Por eso el balanceador lo crea Terraform (`clb.tf`) y `terraform destroy` lo borra, sin scripts ni huérfanos |
| **Classic, no NLB ni ALB** | Probado el 2026-12-04 con esta cuenta (plan Free): el NLB lo rechaza AWS (`OperationNotPermitted: This AWS account currently does not support creating load balancers`); el ALB se permite, pero exige subredes en dos zonas y la VPC tiene una; el Classic se permite con una subred y trabaja en TCP. AWS lo llama *"previous generation"*: vale para el laboratorio, no para producción |
| **Un solo CLB para todas las apps** | En modo TCP el CLB solo pasa el tráfico (no lee el nombre). Quien lee la cabecera `Host` y reparte a cada app es ingress-nginx. Las apps usan `ClusterIP` |
| **ingress-nginx sigue en NodePort** | El CLB entrega en los puertos 30080/30443 de los dos workers. Abre él mismo la conexión, así que ingress-nginx ve la IP del CLB, no la de tu PC |
| **Entrada solo por el CLB** | La regla `worker_nodeport` abre **solo** 30080 y 30443, y **solo** al security group del CLB. Un `curl` directo a `<IP_worker>:30080` ya no responde, y un Service `NodePort` creado por error no queda expuesto. Validado el 2026-12-04: `000` (*timeout*) en 30080, 30443 y 31000 de un worker |
| **Cualquier worker sirve** | Con `externalTrafficPolicy: Cluster`, kube-proxy reenvía al pod del controlador aunque esté en el otro worker (validado el 2026-12-04: los dos workers `InService` por el CLB con el pod en un solo worker) |
| **MongoDB nunca se expone** | Solo tiene Services `ClusterIP`. Desde internet solo se llega a la interfaz web, y con login |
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
kubectl config current-context
```
```bash
kubectl get nodes
```
| Esperado | Si no |
|---|---|
| `v4.x` · `dev-k8s` · 3 nodos `Ready` | Contexto distinto: `source scripts/setup-kubeconfig.sh`. Clúster no desplegado: paso 1 |

Repositorios de Helm (una sola vez; `update` también arregla los índices viejos de otros repositorios):
```bash
helm repo add aws-ebs-csi-driver https://kubernetes-sigs.github.io/aws-ebs-csi-driver
```
```bash
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx
```
```bash
helm repo add cowboysysop https://cowboysysop.github.io/charts/
```
```bash
helm repo update
```
> El chart de MongoDB se descarga por OCI (`oci://registry-1.docker.io/bitnamicharts/mongodb`) y no necesita `repo add`.

---

## 1. Preparar la infraestructura (una vez)

Estos cambios **ya están en el repositorio**. Aquí se explica qué hacen y cómo comprobarlos.

| Archivo | Cambio | Por qué |
|---|---|---|
| `iam.tf` | `aws_iam_role_policy_attachment.worker_ebs_csi` → `AmazonEBSCSIDriverPolicyV2`, **solo en el rol de los workers** | El controlador del driver crea, adjunta y borra discos. Corre solo en los workers porque no tolera el *taint* del control plane. La política V2 solo puede gestionar volúmenes con `ebs.csi.aws.com/cluster=true`, así que no puede borrar los discos raíz |
| `instances.tf` | `metadata_options` (IMDSv2 `required`, `http_put_response_hop_limit = 2`) en todas las instancias | Los pods del driver están a un salto de la máquina y necesitan el servicio de metadatos |
| `clb.tf` y `security_group_rules.tf` | Classic Load Balancer público con listeners TCP 80 → 30080 y 443 → 30443 hacia los dos workers. La regla `worker_nodeport` solo abre 30080/30443 al security group del CLB | Una sola entrada para todas las apps, que Terraform crea y borra. Nadie puede saltarse el CLB entrando por la IP de un worker |
| `variables.tf` / `terraform.tfvars` | `worker_instance_type = "c7i-flex.large"` (4 GB) | Con `t3.small` (2 GB) no caben con margen 3 MongoDB + ingress + driver. Validado con 4 GB: el worker más cargado pide 898 Mi y tiene 2656 Mi de límites (71 %) |

> `c7i-flex.large` ya es el valor por defecto de `worker_instance_type` en `variables.tf`: no hace falta ponerlo en `terraform.tfvars`.
>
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

> El namespace no va dentro del manifiesto a propósito: así `kubectl delete -f` nunca puede borrar `lab`, donde luego vivirá MongoDB.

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

## 4. ingress-nginx

Valores: `k8s/ingress-nginx/custom-values.yaml`.

> ⚠️ ingress-nginx **se retiró en marzo de 2026**: no habrá más parches de seguridad. Úsalo solo en este laboratorio temporal. Además, la 4.15.1 solo se probó oficialmente con Kubernetes 1.31–1.35. En este laboratorio funcionó con `v1.36.6` (2026-11-25) y, con las versiones actuales (Kubernetes `v1.36.7`, Calico `v3.33.1`, kernel 6.12), el 2026-12-01: pasos 4.1-4.3 y una regla Ingress real con `200` por los dos workers. Aun así, queda fuera de la matriz oficial.

| Valor                                    | Qué hace                                                                                                                                                    |
| ---------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `controller.service.type: NodePort`      | El CLB de Terraform (`clb.tf`) envía a estos puertos. No es `LoadBalancer` porque el clúster no tiene *cloud provider*                                         |
| `nodePorts.http: 30080` / `https: 30443` | Puertos fijos: `clb.tf` (`local.clb_ports`) y la regla `worker_nodeport` usan los mismos números. Si cambias uno, cambia los otros. El rango NodePort de Kubernetes es el de serie, porque `kubeadm init` no lo cambia |
| `externalTrafficPolicy: Cluster`         | Cualquier worker acepta la petición y kube-proxy la reenvía                                                                                                 |
| `replicaCount: 1` y `resources`          | Mínimo necesario                                                                                                                                            |

**4.1 · Instalar**
```bash
helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx --kube-context dev-k8s --namespace ingress-nginx --create-namespace --version 4.15.1 -f k8s/ingress-nginx/custom-values.yaml --wait --timeout 5m
```

**4.2 · Comprobar**
```bash
kubectl -n ingress-nginx get svc ingress-nginx-controller
```
```bash
kubectl get ingressclass
```
| Esperado |
|---|
| `NodePort   …   80:30080/TCP,443:30443/TCP` e IngressClass `nginx` |

**4.3 · Probar desde tu PC a través del CLB**

> Validado por el CLB el 2026-12-04: antes de instalar ingress-nginx, los dos workers `OutOfService`; después, `InService`; `404` por el 80 y también por HTTPS (`curl -sk https://<CLB_DNS>/`); el cuerpo de la respuesta dice `nginx`; directo a un worker, `000` (*timeout*). El pod de ingress-nginx estaba en un solo worker y los dos salieron sanos.

Comprueba que el CLB ve sanos a los dos workers. Hasta que instalas ingress-nginx (4.1) nadie escucha en el 30080, así que antes de ese paso salen `OutOfService`: es normal. El Classic usa la API antigua (`aws elb`, no `aws elbv2`).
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
| Los dos workers `InService` (unos 30 s después de instalar ingress-nginx: 3 comprobaciones seguidas cada 10 s) | Con `externalTrafficPolicy: Cluster` responde también el worker que no tiene el pod |
| `404` por el nombre del CLB, **sin** `:30080` | Es la respuesta de nginx sin reglas: el CLB recibe en el 80 y entrega en el 30080 |
| Directo a un worker por `:30080`: `000` (*timeout*; con `curl -v`, `Connection timed out`) | La regla `worker_nodeport` solo acepta tráfico del CLB. Es correcto |

---

## 5. MongoDB con Helm (StatefulSet de 3 réplicas)

Valores: `k8s/mongodb/custom-values.yaml`.

> ⚠️ **Por qué la versión 16.5.45 y `bitnamilegacy`:** desde el 28-ago-2025 Bitnami solo publica gratis sus imágenes antiguas en `docker.io/bitnamilegacy/`, congeladas y **sin parches de seguridad**. El chart actual (20.x) usa imágenes nuevas de pago. La **16.5.45** es la última versión del chart cuyas imágenes de serie (`mongodb:8.0.13-debian-12-r0` y sus auxiliares) existen en `bitnamilegacy`. **No subas la versión** sin revisar el archivo de valores. Válido solo para laboratorio.

| Valor | De serie | Laboratorio | Por qué |
|---|---|---|---|
| `architecture` | `standalone` | `replicaset` | StatefulSet con replica set |
| `replicaCount` | `2` | `3` | 3 miembros con datos |
| `arbiter.enabled` | `true` | `false` | Con 3 miembros no hace falta árbitro |
| `persistence.storageClass` / `size` | `""` / `8Gi` | `gp3` / `1Gi` | Mínimo de gp3: menos coste |
| `resources` | preset `small` | 250m/256Mi → 500m/512Mi | Acotado y conocido |
| Imágenes (`image`, `tls`, `externalAccess`, `volumePermissions`, `metrics`) | `bitnami/*` | `bitnamilegacy/*`, mismas etiquetas | Las únicas gratuitas |
| `externalAccess.enabled` | `false` | `false` (explícito) | MongoDB nunca se expone fuera |

**Contraseñas:** no van en el archivo. El chart genera la de root y la guarda en el Secret `mongodb`, clave `mongodb-root-password`.

**5.1 · Instalar** (tarda ~2-3 min: los miembros arrancan de uno en uno)
```bash
helm upgrade --install mongodb oci://registry-1.docker.io/bitnamicharts/mongodb --kube-context dev-k8s --namespace lab --create-namespace --version 16.5.45 -f k8s/mongodb/custom-values.yaml --wait --timeout 10m
```
| Esperado (validado) | Por qué |
|---|---|
| `STATUS: deployed` con varios `⚠ WARNING` (imágenes sustituidas, catálogo gratuito limitado) | Son avisos, no errores: todas las imágenes son `bitnamilegacy`, así que el chart no falla y **no hace falta** `global.security.allowInsecureImages` |

**5.2 · Comprobar**
```bash
kubectl -n lab get sts,pods,pvc -o wide
```
| Esperado (validado) | Por qué |
|---|---|
| `statefulset.apps/mongodb 3/3` · pods `mongodb-0`, `mongodb-1`, `mongodb-2` `Running` | Nombres estables y ordenados: propio de un StatefulSet |
| PVC `datadir-mongodb-0/1/2` `Bound`, `1Gi`, `gp3` | Un disco por réplica (`volumeClaimTemplates`) |
| Reparto validado: `mongodb-0` en `worker-1`; `mongodb-1` y `mongodb-2` en `worker-2` | Con 2 workers y anti-afinidad **blanda** (de serie), un worker aloja 2 réplicas. Si cae ese worker, el replica set se queda **sin mayoría** (1 de 3) y sin primario hasta que vuelvan |

Los 3 discos en AWS:
```bash
aws ec2 describe-volumes --profile dev --region eu-south-2 --filters Name=tag:Project,Values=dev-k8s Name=tag:ManagedBy,Values=aws-ebs-csi-driver --query "Volumes[].[VolumeId,Size,State,Tags[?Key=='kubernetes.io/created-for/pvc/name']|[0].Value]" --output table
```
| Esperado |
|---|
| 3 volúmenes de `1` GiB `in-use`, uno por cada `datadir-mongodb-N` |

---

## 6. Replica set, persistencia y failover

**6.1 · Leer la contraseña de root** (queda solo en esta terminal)
```bash
export MONGODB_ROOT_PASSWORD=$(kubectl -n lab get secret mongodb -o jsonpath='{.data.mongodb-root-password}' | base64 -d)
```

**6.2 · Estado del replica set**
```bash
kubectl -n lab exec mongodb-0 -c mongodb -- mongosh --quiet -u root -p "$MONGODB_ROOT_PASSWORD" --authenticationDatabase admin --eval 'rs.status().members.forEach(m => print(m.name.split(".")[0], m.stateStr))'
```
| Esperado (validado) |
|---|
| Un `PRIMARY` y dos `SECONDARY` (validado: `mongodb-0 PRIMARY`) |

**6.3 · Escribir un dato** (en el PRIMARY; si no es `mongodb-0`, cambia el nombre)
```bash
kubectl -n lab exec mongodb-0 -c mongodb -- mongosh --quiet -u root -p "$MONGODB_ROOT_PASSWORD" --authenticationDatabase admin --eval 'db.getSiblingDB("lab").pruebas.insertOne({msg:"hola persistencia"}); print(db.getSiblingDB("lab").pruebas.countDocuments())'
```
| Esperado |
|---|
| `1` |

**6.4 · Anotar el disco del PRIMARY**
```bash
kubectl get pv $(kubectl -n lab get pvc datadir-mongodb-0 -o jsonpath='{.spec.volumeName}') -o jsonpath='{.spec.csi.volumeHandle}{"\n"}'
```
Apunta el `vol-…`.

**6.5 · Provocar un failover: borrar el pod PRIMARY**
```bash
kubectl -n lab delete pod mongodb-0 --wait=false
```
Espera ~25 s y mira el estado desde otro miembro:
```bash
kubectl -n lab exec mongodb-1 -c mongodb -- mongosh --quiet -u root -p "$MONGODB_ROOT_PASSWORD" --authenticationDatabase admin --eval 'rs.status().members.forEach(m => print(m.name.split(".")[0], m.stateStr))'
```
| Esperado (validado) | Por qué |
|---|---|
| Otro miembro es `PRIMARY` (validado: `mongodb-1`) y `mongodb-0` vuelve como `SECONDARY` | Los dos miembros que quedan son mayoría (2 de 3) y eligen un primario nuevo |

**6.6 · El pod vuelve con su mismo disco y su dato**
```bash
kubectl -n lab wait pod/mongodb-0 --for=condition=Ready --timeout=300s
```
```bash
kubectl get pv $(kubectl -n lab get pvc datadir-mongodb-0 -o jsonpath='{.spec.volumeName}') -o jsonpath='{.spec.csi.volumeHandle}{"\n"}'
```
```bash
kubectl -n lab exec mongodb-0 -c mongodb -- mongosh --quiet -u root -p "$MONGODB_ROOT_PASSWORD" --authenticationDatabase admin --eval 'db.getMongo().setReadPref("secondaryPreferred"); printjson(db.getSiblingDB("lab").pruebas.findOne({},{_id:0,msg:1}))'
```
| Esperado (validado) | Por qué |
|---|---|
| **El mismo `vol-…`** que en 6.4 y `{ msg: 'hola persistencia' }` | El StatefulSet vuelve a crear `mongodb-0` y lo enlaza con **su** PVC `datadir-mongodb-0`. El dato vive en el disco EBS, no en el pod |
| Al rato, `mongodb-0` puede volver a ser `PRIMARY` | Validado: se reeligió solo |

---

## 7. mongo-express

Valores: `k8s/mongo-express/custom-values.yaml` (chart comunitario `cowboysysop/mongo-express` 7.0.0, imagen oficial `mongo-express:1.0.2`).

> ⚠️ mongo-express está **descontinuado**: solo para pruebas. Como el rango NodePort está abierto a internet, **cualquiera con la IP llega a la pantalla de login**: por eso la contraseña web es aleatoria y el clúster se destruye al acabar la sesión.
>
> ⚠️ **El chart no obliga a poner contraseña:** si `basicAuthPassword` llega vacía, **desactiva el login sin avisar** (`ME_CONFIG_BASICAUTH: "false"`) y la base de datos queda abierta a internet. Por eso el comando 7.2 usa `${ME_WEB_PASSWORD:?…}`: si la variable está vacía (por ejemplo, en una terminal nueva), la orden se para antes de llamar a `helm`.

| Valor | Qué hace |
|---|---|
| `fullnameOverride: mongo-express` | Nombre fijo para los recursos del chart, sea cual sea el nombre de la release. La regla Ingress (`k8s/mongo-express/ingress.yaml`) apunta al Service `mongo-express`: sin este valor, una release con otro nombre crearía `<release>-mongo-express` y la regla no lo encontraría |
| `mongodbServer` | Los 3 miembros (`mongodb-N.mongodb-headless.lab.svc.cluster.local`). El driver descubre el replica set y sigue al primario (validado tras un failover) |
| `mongodbEnableAdmin: true` / `mongodbAdminUsername: root` | Conexión como root. La contraseña llega con `--set` |
| `basicAuthUsername: admin` | Login de la web. La contraseña llega con `--set` |
| `ingress.enabled: false` | El chart **no** crea la regla Ingress. Está aparte, en `k8s/mongo-express/ingress.yaml` (clase `nginx`, host `mongo-express.lab.local`, ruta `/` → Service `mongo-express:8081`), y se aplica con `kubectl` en 7.2 |

> **Por qué `--set` y no `existingSecret: mongodb`:** el chart buscaría en ese Secret `site-cookie-secret`, `site-session-secret` y `basic-auth-password`, que no existen, y el pod no arrancaría. Además, buscaría la contraseña de root en `mongodb-admin-password`, pero el Secret `mongodb` la guarda en `mongodb-root-password`.

**7.1 · Preparar las contraseñas** (en la misma terminal del paso 6)
```bash
export MONGODB_ROOT_PASSWORD=$(kubectl -n lab get secret mongodb -o jsonpath='{.data.mongodb-root-password}' | base64 -d)
```
```bash
export ME_WEB_PASSWORD=$(openssl rand -base64 18 | tr -d '/+=' | cut -c1-20)
```
```bash
echo "$ME_WEB_PASSWORD"
```
Apúntala: es tu contraseña de la web (usuario `admin`). Hasta el paso 7.2 solo existe en esta terminal: si la cierras antes de instalar, repite 7.1.

**7.2 · Instalar**
```bash
helm upgrade --install mongo-express cowboysysop/mongo-express --kube-context dev-k8s --namespace lab --version 7.0.0 -f k8s/mongo-express/custom-values.yaml --set mongodbAdminPassword="${MONGODB_ROOT_PASSWORD:?vacía, repite 7.1}" --set basicAuthPassword="${ME_WEB_PASSWORD:?vacía, repite 7.1}" --wait --timeout 5m
```
| Si sale | Qué pasa |
|---|---|
| `ME_WEB_PASSWORD: vacía, repite 7.1` (o `MONGODB_ROOT_PASSWORD: …`) | Estás en otra terminal y la variable no existe. No se ha instalado nada: repite 7.1 y luego 7.2 |

Aplica la regla Ingress, que está en un archivo aparte. Hazlo **después** del `helm`: el Ingress envía el tráfico al Service `mongo-express`, que crea el chart.
```bash
kubectl --context dev-k8s apply -f k8s/mongo-express/ingress.yaml
```
| Esperado |
|---|
| `ingress.networking.k8s.io/mongo-express created` |

```bash
kubectl -n lab get pods,ingress
```
| Esperado |
|---|
| Pod `mongo-express-…` `Running` e Ingress `mongo-express   nginx   mongo-express.lab.local` |

**Recuperar la contraseña web** (solo **después** de 7.2: el Secret `mongo-express` lo crea el chart al instalarse):
```bash
kubectl -n lab get secret mongo-express -o jsonpath='{.data.basic-auth-password}' | base64 -d; echo
```
| Si sale | Por qué |
|---|---|
| `Error from server (NotFound): secrets "mongo-express" not found` | mongo-express todavía no está instalado. Usa `echo "$ME_WEB_PASSWORD"` en la terminal del 7.1, o haz 7.2 primero |

**7.3 · Probar con curl** (sustituye `<CLB_DNS>` por `terraform output -raw clb_dns_name`)
```bash
curl -s -o /dev/null -w "%{http_code}\n" -H "Host: mongo-express.lab.local" http://<CLB_DNS>/
```
```bash
curl -s -o /dev/null -w "%{http_code}\n" -u "admin:$ME_WEB_PASSWORD" -H "Host: mongo-express.lab.local" http://<CLB_DNS>/
```
| Esperado (validado el 2026-11-25 por los workers y el 2026-12-05 por el CLB) | Por qué |
|---|---|
| `401` sin login y `200` con login | El ingress envía por el host a mongo-express, y este exige autenticación |
| Sin la cabecera `Host`: `404` | Ninguna regla Ingress coincide |

**7.4 · Abrir en el navegador**

El navegador no deja poner la cabecera `Host` a mano: apunta el nombre a una IP del CLB en tu `/etc/hosts` (`dig` puede devolver varias: el 2026-12-04 salieron 2; vale cualquiera). El CLB se usa por su nombre DNS, que AWS resuelve a las IP de sus nodos. ⚠️ AWS no dice si esas IP son fijas, y cada despliegue crea un CLB nuevo con otras IP. Si deja de cargar, repite `dig` y corrige la línea.
```bash
dig +short <CLB_DNS>
```
```bash
echo "<IP_CLB> mongo-express.lab.local" | sudo tee -a /etc/hosts
```
Abre `http://mongo-express.lab.local` (sin `:30080`: el CLB escucha en el 80), entra con `admin` / tu contraseña y verás la base de datos `lab` con la colección `pruebas`.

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
| ⑥ Local | Quita `mongo-express.lab.local` de `/etc/hosts` (pide `sudo`), borra `tfplan` y activa el contexto `minikube` si existe | — (si falla `/etc/hosts`, ⚠️ en el resumen; el código no cambia) |

Qué hace `scripts/k8s-teardown.sh` (pasos ③ y ⑤):

| Fase | Qué hace |
|---|---|
| 1 · Kubernetes (si el clúster responde) Borra la regla Ingress de mongo-express (`kubectl delete -f`). `helm uninstall` de mongo-express, mongodb e ingress-nginx. Borra el Deployment de prueba. **Borra los PVC** (`helm uninstall` no borra los de un StatefulSet). Espera a que el driver borre los discos (máx. 5 min). Desinstala el driver el último y borra los namespaces. Avisa si hay algún Service `LoadBalancer` |
| 2 · AWS (siempre) | Busca discos y snapshots con `Project=dev-k8s` + `ManagedBy=aws-ebs-csi-driver`. Borra los discos `available` y los snapshots (pide confirmación o usa `--yes`). Los discos raíz de Terraform no llevan esas etiquetas |
| Resultado | Código `0` si no queda nada; `1` si queda algo o no se pudo comprobar (fallo al consultar Kubernetes o AWS). Si una orden falla antes (o pulsas Ctrl+C), se corta con el código de esa orden y el aviso `❌ El script se cortó antes de terminar`. Con Ctrl+C también avisa y termina por la señal, así que `destroy.sh` se para. Si no puede consultar los PVs, **no** desinstala el driver |

| Esperado | Si no |
|---|---|
| `Destroy complete! Resources: 63 destroyed.` (validado el 2026-12-04; el CLB lo borra `terraform destroy`, sin script), resumen con todas las líneas en ✅ y código `0` (el código `0` significa que no queda nada en Terraform ni en AWS) | El resumen marca con ❌ el paso donde se paró y el mensaje dice qué hacer. Ver [Resolución de problemas](#9-resolución-de-problemas) |

> ⚠️ **Estado de la validación de `destroy.sh`**: el 2026-12-04 se validó **con un clúster vivo** (solo ingress-nginx, sin MongoDB ni PVC): pasos ①-⑥ en ✅, `63 destroyed`, barrido limpio. El 2026-12-02 se validaron el caso sin clúster (estado vacío → salta ③ y el `destroy`, 0 instancias, barrido limpio, código `0`) y la parada en ① con un prefijo distinto. **Sin validar**: el script con MongoDB y discos EBS vivos, el borrado de un huérfano real dentro del script, y la comprobación de balanceadores de ④ (añadida después; sus dos consultas a AWS solo se probaron a mano, sin balanceadores). El borrado de huérfanos de `k8s-teardown.sh --sweep-only` sí está validado (con un huérfano simulado), y la fase de Kubernetes de `k8s-teardown.sh` también (~1 min 20 s: `✅ helm uninstall …` ×3, 3 `PVC … borrado`, `✅ Sin PVs de EBS`).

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
sudo sed -i '/mongo-express.lab.local/d' /etc/hosts
```
```bash
kubectl config use-context minikube
```
| Esperado | Si no |
|---|---|
| `✅ Nada pendiente en AWS fuera de Terraform` tras el primer y el tercer comando, y `Destroy complete! Resources: 63 destroyed.` | Si el primero termina con un código distinto de `0`, **no** ejecutes `terraform destroy`: resuelve antes lo que indique. El barrido, sin terminal interactiva, no borra y devuelve `1`: repite con `--yes` |

> **¿Y si ejecuté `terraform destroy` a mano, sin el script?** Los discos de MongoDB se quedan `available` y cobrando. Ejecuta `scripts/destroy.sh --yes`: ve el estado vacío, salta ③ y el `destroy`, comprueba que no quedan instancias ni balanceadores y el barrido encuentra los discos por sus etiquetas y los borra.

---

## 9. Resolución de problemas

| Síntoma | Causa probable | Solución |
|---|---|---|
| PVC en `Pending` con `waiting for first consumer` | Normal con `WaitForFirstConsumer` hasta que un pod lo usa | Crea el pod o espera a que arranque |
| PVC en `Pending` con errores de `CreateVolume` / `UnauthorizedOperation` | Falta la política en el rol de los workers | `terraform plan` debe incluir `worker_ebs_csi`; `kubectl -n kube-system logs deploy/ebs-csi-controller -c ebs-plugin` |
| Logs del driver con `context deadline exceeded` al leer metadatos | IMDS inaccesible desde el pod (salto 1) | Comprueba 1.3: debe salir `required · 2` |
| `helm show` o `helm upgrade` con `no cached repo found … index.yaml` | Índice de un repositorio de Helm no descargado | `helm repo update` |
| `ImagePullBackOff` en MongoDB | Imagen `bitnami/…` en vez de `bitnamilegacy/…`, o versión del chart distinta de 16.5.45 | Usa exactamente el comando 5.1 con `--version 16.5.45` y el `custom-values.yaml` del repo |
| Error `Original containers have been substituted…` que **detiene** la instalación | Alguna imagen no es de `bitnamilegacy` | Revisa que las 6 entradas de imagen del archivo de valores apunten a `bitnamilegacy` |
| Pods de MongoDB en `Pending` por `Insufficient memory` | Workers de 2 GB | `worker_instance_type = "c7i-flex.large"` (paso 1) |
| `curl` a `<IP_worker>:30080` sin respuesta (`000`) | Es lo esperado: el NodePort solo acepta tráfico del CLB | Entra por el CLB: `terraform output -raw clb_dns_name` (puerto 80) |
| `curl` al CLB: `Could not resolve host` | El nombre DNS de un balanceador recién creado puede tardar unos minutos en existir | Espera y repite |
| `curl` al CLB sin respuesta, o workers `OutOfService` en 4.3 | ingress-nginx no está instalado o su pod no está listo, o los NodePort no coinciden con `clb.tf` | `kubectl -n ingress-nginx get pods,svc`: debe salir `80:30080/TCP,443:30443/TCP` |
| `404` en mongo-express | Falta la cabecera `Host`, o la línea de `/etc/hosts` no apunta a una IP actual del CLB (puede cambiar) | 7.3 / 7.4 |
| `404` en mongo-express y `kubectl -n lab get ingress` no muestra nada | No se aplicó `k8s/mongo-express/ingress.yaml`, o se aplicó **antes** de un `helm upgrade` cuyo chart todavía tenía el Ingress (`ingress.enabled: true`): Helm borra el Ingress que deja de generar, aunque lo hayas aplicado tú | `kubectl --context dev-k8s apply -f k8s/mongo-express/ingress.yaml` (siempre **después** del `helm`) |
| `503` en mongo-express | Pod de mongo-express no listo | `kubectl -n lab get pods`; `kubectl -n lab logs deploy/mongo-express` |
| mongo-express no conecta | Contraseña de root mal pasada | Repite 7.1 y 7.2 en la misma terminal |
| `secrets "mongo-express" not found` | Se pidió la contraseña web antes de instalar mongo-express (7.2) | Haz 7.2 primero o usa `echo "$ME_WEB_PASSWORD"` |
| `ME_WEB_PASSWORD: vacía, repite 7.1` al instalar | Terminal nueva: las variables del 7.1 no existen | Repite 7.1 y 7.2 en la misma terminal |
| mongo-express abre sin pedir login | Se instaló con la contraseña web vacía (comando sin `${…:?}`) | Repite 7.1 y 7.2 exactamente como están en la guía, y comprueba el `401` de 7.3 |
| `rs.status()` sin `PRIMARY` | Solo queda 1 de 3 miembros (por ejemplo, se cayó el worker con 2 réplicas) | Espera a que vuelvan los pods: `kubectl -n lab get pods -w` |
| El barrido dice que un disco está `in-use` | El clúster sigue vivo con ese PVC | Ejecuta `scripts/destroy.sh` (o `scripts/k8s-teardown.sh` sin `--sweep-only`) |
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
| `k8s/01-nginx-deployment/nginx.yaml` | Único manifiesto: Deployment + Service de prueba |
| `k8s/aws-ebs-csi-driver/custom-values.yaml` | Driver EBS 2.68.1: región, etiquetas y StorageClass `gp3` |
| `k8s/ingress-nginx/custom-values.yaml` | ingress-nginx 4.15.1: NodePort 30080/30443 |
| `k8s/mongodb/custom-values.yaml` | MongoDB 16.5.45: replica set de 3, `bitnamilegacy`, gp3 1 GiB |
| `k8s/mongo-express/custom-values.yaml` | mongo-express 7.0.0: replica set y login (Ingress desactivado en el chart) |
| `k8s/mongo-express/ingress.yaml` | Regla Ingress de mongo-express (host `mongo-express.lab.local` → Service `mongo-express:8081`) |
| `scripts/destroy.sh` | Destrucción completa con controles entre pasos (paso 8) |
| `scripts/k8s-teardown.sh` | Destrucción de lo que Terraform no controla (lo usa `destroy.sh`) |
| `iam.tf`, `instances.tf`, `variables.tf` | Política EBS CSI, IMDS y tipo de worker |
| `clb.tf`, `security_group_rules.tf`, `outputs.tf` | Classic Load Balancer público delante de ingress-nginx, regla `worker_nodeport` solo desde el CLB y salidas `clb_dns_name` / `clb_hosts_hint` |

Cada `custom-values.yaml` lleva en su cabecera el chart, la versión fijada y el comando de instalación.

**Fuentes:**
- [AWS EBS CSI driver](https://github.com/kubernetes-sigs/aws-ebs-csi-driver) · [Política `AmazonEBSCSIDriverPolicyV2`](https://docs.aws.amazon.com/aws-managed-policy/latest/reference/AmazonEBSCSIDriverPolicyV2.md) · [Migración a las políticas V2 (issue 2918, citado en las notas del chart)](https://github.com/kubernetes-sigs/aws-ebs-csi-driver/issues/2918)
- [`bitnamilegacy/mongodb` en Docker Hub](https://hub.docker.com/r/bitnamilegacy/mongodb) · [Verificación de imágenes en los charts de Bitnami (issue 30850, citado en el propio chart)](https://github.com/bitnami/charts/issues/30850)
- [Retirada de ingress-nginx (blog de Kubernetes)](https://kubernetes.io/blog/2025/11/11/ingress-nginx-retirement/)
- [Repositorio de charts `cowboysysop`](https://cowboysysop.github.io/charts/)
- [Classic Load Balancer: introducción ("previous generation")](https://docs.aws.amazon.com/elasticloadbalancing/latest/classic/introduction.html) · [Health checks del Classic](https://docs.aws.amazon.com/elasticloadbalancing/latest/classic/elb-healthchecks.html) · [Classic público: nombre DNS e IP de los nodos](https://docs.aws.amazon.com/elasticloadbalancing/latest/classic/elb-internet-facing-load-balancers.html) · [ALB: mínimo dos zonas](https://docs.aws.amazon.com/elasticloadbalancing/latest/application/application-load-balancers.html)
