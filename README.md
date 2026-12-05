# terraform-practice

> Clúster Kubernetes (kubeadm) de 3 nodos en AWS (1 control-plane y 2 workers en EC2 Spot sobre Amazon Linux 2023), desplegado con Terraform: bootstrap por S3, coordinación de nodos por SSM Parameter Store y validación automática del clúster al final del `terraform apply`. Incluye un laboratorio guiado con Helm: MariaDB 12.3 LTS con mariadb-operator (StatefulSet de 3 réplicas con replicación y failover sobre discos EBS), Gateway API con NGINX Gateway Fabric y phpMyAdmin, con destrucción controlada de lo que Terraform no gestiona.

<!-- TODO (logos): simple-icons 16.36.0 (la versión que usa shields.io) no incluye logos de AWS ni de Calico, por eso los badges de Instancias, Compra, Calico, VXLAN, Coordinación, AWS CLI e IAM van sin logo. Provider AWS y Backend usan el logo de Terraform porque son componentes de Terraform. Para añadir logos oficiales: ?logo=data:image/svg+xml;base64,<SVG_EN_BASE64>&logoColor=white -->

![Terraform](https://img.shields.io/badge/Terraform-%E2%89%A51.10-7B42BC?logo=terraform&logoColor=white)
![Provider AWS](https://img.shields.io/badge/Provider_AWS-6.x-FF9900?logo=terraform&logoColor=white)
![Backend](https://img.shields.io/badge/Backend-S3_eu--south--2-FF9900?logo=terraform&logoColor=white)
![SO](https://img.shields.io/badge/SO-Amazon_Linux_2023_%C2%B7_kernel_6.12-232F3E?logo=linux&logoColor=white)
![Instancias](https://img.shields.io/badge/Instancias-3_%C3%97_c7i--flex.large-FF9900)
![Kubernetes](https://img.shields.io/badge/Kubernetes-v1.36_(kubeadm)-326CE5?logo=kubernetes&logoColor=white)
![Compra](https://img.shields.io/badge/Compra-Spot-FF9900)
![Calico](https://img.shields.io/badge/Calico-v3.33.1-FB8C00)
![VXLAN](https://img.shields.io/badge/Encapsulaci%C3%B3n-VXLAN-1E88E5)
![Worker](https://img.shields.io/badge/Worker-2_nodos-326CE5?logo=kubernetes&logoColor=white)
![Runtime](https://img.shields.io/badge/Runtime-containerd_2.3_LTS-575757?logo=containerd&logoColor=white)
![Bootstrap](https://img.shields.io/badge/Bootstrap-Bash_%2B_S3-4EAA25?logo=gnubash&logoColor=white)
![Coordinación](https://img.shields.io/badge/Coordinaci%C3%B3n-SSM_Parameter_Store-E7157B)
![AWS CLI local](https://img.shields.io/badge/AWS_CLI_local-profile_dev-232F3E)
![IAM](https://img.shields.io/badge/IAM-un_rol_por_tipo_de_nodo-DD344C)
![Helm](https://img.shields.io/badge/Helm-4.x-0F1689?logo=helm&logoColor=white)
![MariaDB](https://img.shields.io/badge/Lab-MariaDB_12.3_LTS_%C3%973-003545?logo=mariadb&logoColor=white)
![Gateway API](https://img.shields.io/badge/Gateway_API-v1.6.3-326CE5?logo=kubernetes&logoColor=white)

## Índice

1. [Guía rápida de lectura](#guía-rápida-de-lectura)
2. [Decisiones de ingeniería](#decisiones-de-ingeniería)
3. [Arquitectura](#arquitectura)
4. [Estructura del repositorio](#estructura-del-repositorio)
5. [Requisitos](#requisitos)
6. [Versiones y compatibilidad](#versiones-y-compatibilidad)
7. [Inicio rápido](#inicio-rápido)
8. [Laboratorio: MariaDB y Gateway API con Helm](#laboratorio-mariadb-y-gateway-api-con-helm)
9. [Variables de entorno](#variables-de-entorno)
10. [Endpoints / uso](#endpoints--uso)
11. [Build y ejecución en producción](#build-y-ejecución-en-producción)
12. [Comandos útiles](#comandos-útiles)
13. [Resolución de problemas](#resolución-de-problemas)
14. [Seguridad](#seguridad)
15. [Limitaciones conocidas y próximos pasos](#limitaciones-conocidas-y-próximos-pasos)
16. [Licencia](#licencia)

## Guía rápida de lectura

Orden recomendado para revisar el repositorio en unos 15 minutos:

| # | Fichero | Qué muestra |
|---|---|---|
| 1 | `iam.tf` | Un rol por tipo de nodo con mínimo privilegio: el control-plane publica en SSM y los workers solo leen. Los workers llevan además la política del EBS CSI driver |
| 2 | `instances.tf` | EC2 Spot, IMDSv2 obligatorio, `depends_on` contra IAM y objetos S3, y parámetros SSM de coordinación |
| 3 | `scripts/bootstrap.sh.tpl` y `scripts/init.sh` | `user_data` mínimo y orquestador por fases con logs y fallo rápido |
| 4 | `scripts/control-plane/06-kubeadm-init.sh` y `scripts/worker/06-kubeadm-join.sh` | Protocolo de coordinación entre nodos vía SSM, con rechazo de `join-command` obsoletos |
| 5 | `locals.tf` y `s3_scripts.tf` | Distribución de scripts: `file()` frente a `templatefile()` y `etag` |
| 6 | `security_group_rules.tf` y `clb.tf` | Reglas por rol, con referencias entre Security Groups. Un Classic Load Balancer público delante del Gateway (NGINX Gateway Fabric): el NodePort solo acepta tráfico del CLB |
| 7 | `wait.tf` y `scripts/wait-for-cluster.sh` | `apply` que no termina hasta que el clúster está sano |
| 8 | `docs/lab-k8s-mariadb-gateway.md`, `k8s/`, `scripts/k8s-teardown.sh` y `scripts/destroy.sh` | Laboratorio guiado con Helm y destrucción encadenada, con controles entre pasos, de lo que Terraform no controla |

> **Alcance:** este README documenta solo lo que está en los ficheros del repositorio. Lo marcado con ⚠️ no se ha comprobado. Lo marcado como *validado* se probó en un despliegue real: el clúster base con las versiones actuales (Calico v3.33.1, kernel 6.12) el 2026-12-01, y la entrada por el Classic Load Balancer y la destrucción con clúster vivo el 2026-12-04. ⚠️ El stack del laboratorio cambió el 2026-12-05 (MariaDB, Gateway API, phpMyAdmin) y sus pasos 4-8 aún no se han probado en un clúster vivo. Las versiones y sus referencias están en [Versiones y compatibilidad](#versiones-y-compatibilidad).

## Decisiones de ingeniería

| Área | Decisión | Beneficio |
|---|---|---|
| Bootstrap | `user_data` mínimo (`bootstrap.sh.tpl`) que solo recibe `bucket`, `region`, `node_role` y `node_name`, descarga los scripts de S3 y lanza `init.sh` | La lógica vive en ficheros revisables y versionados, no embebida en el `user_data` |
| Orquestación | `init.sh` ejecuta las fases 01–06 con log propio en `/var/log/k8s-init/` y aborta con el código de salida de la primera fase que falla | Diagnóstico por fase y sin estados a medias |
| Verificación | Cada fase comprueba su resultado: swap inactivo y `fstab` sin swap, módulos con `lsmod`, sysctl a 1, `SystemdCgroup = true`, socket de containerd y binarios en `PATH` | Los errores salen en la fase que los causa |
| Runtime | `SystemdCgroup = true` se escribe antes de `enable --now containerd`, y `dnf update` excluye `kernel*` | Evita desajuste de cgroups entre kubelet y containerd, y no invalida los módulos cargados en la fase 02 |
| Plantillas | `templatefile()` solo en los 3 scripts con variables (05, 06 control-plane, 06 worker), renderizados en `locals.tf`; el resto con `file()` | Superficie de plantilla mínima. `etag` detecta cambios al reaplicar |
| Red del control-plane | `kubeadm init` con `--apiserver-advertise-address` = IP privada y `--apiserver-cert-extra-sans` = IP pública, ambas leídas por IMDSv2 | Tráfico interno por IP privada y acceso externo con certificado válido |
| Nombres de nodo | `control-plane`, `worker-1`, `worker-2` vía `NODE_NAME` en `kubeadm init/join` | Nombres estables y legibles en `kubectl get nodes` |
| Coordinación | El control-plane publica `/<env_prefix>/join-command` (SecureString) y `/<env_prefix>/cp-ready` en SSM; los workers hacen polling con timeout | Sin SSH entre nodos ni provisioners para coordinarlos. El join command va cifrado y los workers pueden llegar al join antes de que el control-plane esté listo: esperan a `cp-ready` |
| Robustez del join | El worker recibe la IP privada del control-plane (`locals.tf`) y solo acepta un `join-command` que apunte a `<cp_private_ip>:6443`; además valida el formato y consulta `/healthz` del API Server antes de `kubeadm join` | Si SSM conserva el join de un clúster anterior, el worker espera al nuevo en vez de fallar (validado sustituyendo el control-plane) |
| IAM | Un rol por tipo de nodo. Control-plane: `ssm:PutParameter` solo sobre sus 2 parámetros. Workers: `ssm:GetParameter` sobre los mismos y `AmazonEBSCSIDriverPolicyV2`. Ambos: `AmazonSSMManagedInstanceCore` y S3 de solo lectura acotado a sus prefijos | Mínimo privilegio: un worker no puede escribir el join. No hay credenciales en las instancias |
| Metadatos | `metadata_options` con `http_tokens = "required"` y `http_put_response_hop_limit = 2` | IMDSv2 obligatorio y accesible desde pods (lo necesita el EBS CSI driver) |
| Firewall | Un SG por rol. Reglas como recursos `aws_vpc_security_group_{ingress,egress}_rule`. El tráfico interno usa `referenced_security_group_id`, no CIDR | Reglas auditables una a una e independientes del direccionamiento |
| Coste | EC2 Spot con `max_price` parametrizable y `instance_interruption_behavior = "terminate"`. El output `estimated_cost_per_hour` se calcula con la configuración y recuerda el CLB (0,028 USD/h + tráfico) | Coste reducido para laboratorio |
| Entrada HTTP/HTTPS | Un Classic Load Balancer (CLB) público (`clb.tf`) creado por Terraform, en modo TCP: 80 → 30080 y 443 → 30443 en los dos workers. Su propio SG; la regla `worker_nodeport` solo admite ese SG | Una sola entrada para todas las apps. `terraform destroy` lo borra sin scripts. Classic y no NLB/ALB: la cuenta (plan Free) rechaza el NLB y el ALB exige dos subredes (probado el 2026-12-04). Validado el 2026-12-04 en un despliegue real: workers `InService`, `404` por el 80 y el 443, NodePort directo bloqueado y `63 destroyed` |
| Ciclo de vida | `aws_ssm_parameter` con `ignore_changes = [value]` y bucket con `force_destroy = true` | `terraform destroy` limpia los parámetros que publican los nodos y el bucket. El `apply` no pisa los valores publicados |
| Validación | `null_resource` ejecuta `wait-for-cluster.sh` (SSM, SSH y nodos Ready). El número de nodos esperado se calcula como `1 + length(aws_instance.worker)` | El `apply` solo termina bien con el clúster verificado y sin números duplicados |
| Estado | Backend remoto en S3 | El estado no depende de un equipo local |
| CNI | Calico v3.33.1 vía Tigera operator (CRD instaladas antes del operador), encapsulación `VXLAN` y CIDR de pods por variable. `k8s_version` solo admite las ramas que Calico prueba con ese fichero de CRD | Tráfico entre pods de distintos nodos validado con v3.33.1 (pod en `worker-1` → pod en `worker-2`, por IP y por DNS del Service) |
| Fuera de Terraform | Las apps del laboratorio se instalan con Helm desde un `custom-values.yaml` versionado por chart, y `scripts/k8s-teardown.sh` destruye lo que Terraform no conoce (releases, PVC y discos EBS). `scripts/destroy.sh` lo encadena con `terraform destroy` y el barrido final, y solo avanza si el paso anterior salió bien | Valores sobrescritos trazables en git y cero recursos huérfanos |

## Arquitectura

> **Topología:** 3 nodos = 1 control-plane + 2 workers (`count = 2` en `aws_instance.worker`). Todos `c7i-flex.large` (2 vCPU, 4 GiB).

### Infraestructura y red

```mermaid
flowchart TB
    DEV["Máquina local<br/>terraform · aws CLI (profile dev) · kubectl · helm"]

    subgraph AWS["AWS"]
        STATE[("S3 · estado remoto<br/>devops-myapp-bucket")]
        SCRIPTS[("S3 · scripts de arranque<br/>{env_prefix}-bootstrap-scripts")]
        SSM[["SSM Parameter Store<br/>/{env_prefix}/cp-ready<br/>/{env_prefix}/join-command"]]
        IAM["IAM · un rol por tipo de nodo<br/>CP: escribe SSM · workers: leen SSM + EBS CSI"]
        EBS[("EBS gp3<br/>discos de los PVC<br/>(EBS CSI driver)")]

        subgraph VPC["VPC · var.vpc_cidr_block"]
            IGW["Internet Gateway"]
            subgraph SUB["Subred pública · var.avail_zone"]
                CLB["Classic LB público · SG clb<br/>80 → 30080 · 443 → 30443"]
                CP["control-plane<br/>EC2 Spot · SG cp"]
                W1["worker-1<br/>EC2 Spot · SG worker"]
                W2["worker-2<br/>EC2 Spot · SG worker"]
            end
        end
    end

    DEV -->|"terraform apply"| STATE
    DEV -->|"aws_s3_object"| SCRIPTS
    DEV -->|"SSH 22 · API 6443"| IGW
    DEV -->|"HTTP 80 · HTTPS 443 (Gateway)"| IGW
    IGW --> CLB
    IGW --> CP
    IGW --> W1
    IGW --> W2
    CLB -->|"NodePort 30080/30443"| W1
    CLB -->|"NodePort 30080/30443"| W2
    CP -->|"user_data: descarga"| SCRIPTS
    W1 -->|"user_data: descarga"| SCRIPTS
    W2 -->|"user_data: descarga"| SCRIPTS
    CP -->|"publica join-command y cp-ready"| SSM
    W1 -->|"lee"| SSM
    W2 -->|"lee"| SSM
    W1 -->|"kubeadm join · 6443"| CP
    W2 -->|"kubeadm join · 6443"| CP
    W1 -. "crea / adjunta" .-> EBS
    SUB -.->|"instance profile"| IAM
```

### Arranque de un nodo

```mermaid
flowchart TB
    UD["user_data · bootstrap.sh.tpl<br/>(bucket, region, node_role, node_name)"] --> DL["aws s3 cp<br/>common/ · rol/ · init.sh"]
    DL --> INIT["init.sh (NODE_ROLE, NODE_NAME)<br/>logs en /var/log/k8s-init/"]
    INIT --> P1["01 swap"] --> P2["02 módulos kernel"] --> P3["03 sysctl"] --> P4["04 containerd"] --> P5["05 kubernetes"]
    P5 --> ROLE{"NODE_ROLE"}
    ROLE -->|"control-plane"| CPS["06 kubeadm init<br/>+ Calico (Tigera operator)<br/>+ join-command y cp-ready en SSM"]
    ROLE -->|"worker"| WKS["06 kubeadm join<br/>espera cp-ready y un join que apunte<br/>a cp_private_ip · healthz · join"]
    CPS -. "SSM" .-> WKS
```

<!-- TODO: añadir captura real de la consola de EC2 con los 3 nodos en docs/img/ec2-instancias.png (docs/img/ no existe todavía) -->

### Componentes (según los ficheros)

| Capa | Configuración |
|---|---|
| IaC | Terraform `>= 1.10`, providers `aws ~> 6.0` y `null ~> 3.0` |
| Estado | S3 `devops-myapp-bucket`, key `myapp/state.tfstate`, región `eu-south-2`, profile `dev`, bloqueo con `use_lockfile = true` |
| Provider AWS | `profile = var.aws_profile` y `region = var.aws_region` |
| Red | VPC y subred pública (`var.*`), Internet Gateway y route table propia con `0.0.0.0/0` hacia el IGW |
| Cómputo | Spot. `var.cp_instance_type` y `var.worker_instance_type` (default `c7i-flex.large`), IP pública en todos los nodos, disco raíz `gp3` de `var.root_volume_size` GB con `delete_on_termination = true`, IMDSv2 obligatorio con salto 2 |
| SO | AMI más reciente que cumpla `var.image_name` y `var.owner` (en `terraform.tfvars`: `al2023-ami-2023.*-kernel-6.12-x86_64` / `amazon`; validado: AL2023 `2023.12.20261127`, kernel `6.12.115`; y el 2026-12-05, `2023.12.20261204`, kernel `6.12.116`) |
| Kubernetes | kubeadm, kubelet y kubectl del repositorio `pkgs.k8s.io/core:/stable:/<k8s_version>/rpm/`, sin pin de parche (validado: `v1.36` → `v1.36.7`) |
| Runtime | containerd desde `dnf`, versión sin fijar (validado: `2.3.7`) |
| CNI | Calico v3.33.1 (Tigera operator v1.44.1) con `VXLAN`, `blockSize: 26`, `natOutgoing: Enabled` |
| Coordinación | SSM Parameter Store (`cp-ready`, `join-command`) |
| Validación | `null_resource.wait_for_cluster` con `local-exec` |
| Laboratorio | AWS EBS CSI driver 2.68.1, Gateway API v1.6.3 con NGINX Gateway Fabric 2.8.1, mariadb-operator 26.10.2 con MariaDB 12.3.4, phpMyAdmin 5.2.3 (ver [Laboratorio](#laboratorio-mariadb-y-gateway-api-con-helm)) |

## Estructura del repositorio

```text
terraform-bootcamp/
├── .claude/
│   ├── settings.json           # Claude Code: permisos y hooks del proyecto
│   ├── hooks/                  # bloquear-edicion-en-main.sh, terraform-fmt.sh
│   └── skills/flujo-pr/        # comando /flujo-pr y estilo de los PR (estilo-pr.md)
├── .github/
│   └── pull_request_template.md # esqueleto de la descripción de los PR
├── .gitignore                  # .terraform, *.tfstate, *.tfvars, tfplan, runbook local, ajustes locales de Claude
├── CLAUDE.md                   # reglas de trabajo para Claude Code
├── README.md
├── iam.tf                      # roles, políticas e instance profiles por tipo de nodo
├── instances.tf                # AMI, key pair, EC2 control-plane y workers, parámetros SSM
├── locals.tf                   # scripts renderizados con templatefile() y nodos esperados
├── main.tf                     # provider (profile, region), VPC, subred, IGW, route tables
├── clb.tf                      # Classic Load Balancer público delante del Gateway (80/443 → 30080/30443) y su SG
├── outputs.tf                  # IPs, nombre DNS del CLB, comandos SSH, estado de validación, coste estimado
├── providers.tf                # versiones requeridas y backend S3
├── s3_scripts.tf               # bucket de scripts y aws_s3_object por script
├── security_group.tf           # SG control-plane y SG worker
├── security_group_rules.tf     # reglas de entrada y salida
├── variables.tf                # variables de entrada
├── wait.tf                     # null_resource que valida el clúster
├── docs/
│   ├── lab-k8s-mariadb-gateway.md      # guía del laboratorio MariaDB / Gateway API / Helm
│   ├── arquitectura-infraestructura.drawio # diagramas de arquitectura (draw.io)
│   ├── guia-estilos-diagramas.md       # reglas de estilo para los diagramas
│   ├── paleta-estilos.drawio           # paleta de formas y colores de los diagramas
│   └── notas-red-produccion.md         # qué cambiaría para simular una red de producción
├── k8s/
│   ├── 01-nginx-deployment/nginx.yaml        # manifiesto propio (Deployment de prueba)
│   ├── aws-ebs-csi-driver/custom-values.yaml # driver EBS + StorageClass gp3
│   ├── nginx-gateway-fabric/
│   │   ├── custom-values.yaml                # NodePort 30080/30443 → listeners 80/443
│   │   └── gateway.yaml                      # Gateway lab-gateway (HTTP 80, HTTPS 443)
│   ├── mariadb-operator/custom-values.yaml   # operador de MariaDB (CRD en su propio chart)
│   ├── mariadb/custom-values.yaml            # MariaDB 12.3.4: 3 réplicas, replicación y failover
│   └── phpmyadmin/
│       ├── phpmyadmin.yaml                   # Deployment + Service (hacia mariadb-primary)
│       └── httproute.yaml                    # HTTPRoute HTTPS y redirección HTTP → HTTPS
└── scripts/
    ├── bootstrap.sh.tpl        # user_data: descarga de S3 y lanzamiento de init.sh
    ├── init.sh                 # orquestador de fases con logs
    ├── wait-for-cluster.sh     # validación desde la máquina local (SSM, SSH, nodos Ready)
    ├── setup-kubeconfig.sh     # kubectl local: KUBECONFIG combinado con minikube
    ├── k8s-teardown.sh         # destruye lo que Terraform no controla (Helm, PVC, EBS)
    ├── destroy.sh              # destrucción completa: teardown → terraform destroy → barrido → limpieza local
    ├── common/
    │   ├── 01-swap.sh
    │   ├── 02-kernel-modules.sh
    │   ├── 03-sysctl.sh
    │   ├── 04-containerd.sh
    │   └── 05-kubernetes.sh    # plantilla Terraform (k8s_version)
    ├── control-plane/
    │   └── 06-kubeadm-init.sh  # plantilla Terraform: kubeadm init, Calico, SSM
    └── worker/
        └── 06-kubeadm-join.sh  # plantilla Terraform: espera SSM, valida la IP del CP, healthz, join
```

## Requisitos

| Requisito | Versión | Estado |
|---|---|---|
| Terraform | `>= 1.10` | ✅ `required_version` en `providers.tf` (lo exige `use_lockfile`) |
| Provider `hashicorp/aws` | `~> 6.0` | ✅ `providers.tf` |
| Provider `hashicorp/null` | `~> 3.0` | ✅ `providers.tf` |
| Calico (Tigera operator) | `v3.33.1` | ✅ `CALICO_VERSION` en `06-kubeadm-init.sh` |
| Kubernetes | `var.k8s_version`: `v1.36` o `v1.37` (lo comprueba un bloque `validation`) | ✅ Validado con `v1.36` (instala `v1.36.7`). ⚠️ `v1.37` admitida pero sin probar. Sin default |
| AMI | Amazon Linux 2023 x86_64, kernel 6.12 | ✅ Filtro por `var.image_name` / `var.owner` |
| containerd | El que sirva `dnf` en AL2023 | ⚠️ Sin versión fijada (validado `2.3.7`; para Kubernetes 1.36 se recomienda `2.2.0+` o `2.3.0+`) |
| AWS CLI (local) | No especificada | La usan `wait-for-cluster.sh`, `k8s-teardown.sh`, `destroy.sh` y el profile `dev` |
| AWS CLI (nodos) | No especificada | `bootstrap.sh.tpl` asume que viene en la AMI |
| `bash`, `ssh` (local) | No especificada | `wait.tf` (`local-exec`), `setup-kubeconfig.sh`, `k8s-teardown.sh` y `destroy.sh` |
| `kubectl` (local) | Una versión menor arriba o abajo del clúster: `1.35`–`1.37` (validado `v1.37.1`) | `setup-kubeconfig.sh`, `k8s-teardown.sh`, `destroy.sh` y el laboratorio |
| Helm (local) | `v4.x` (validado `v4.3.1`, que admite Kubernetes `1.34`–`1.37`) | Solo para el laboratorio |
| Profile AWS `dev` | — | Lo usan el provider (`var.aws_profile`), el backend (fijo) y `wait.tf` |
| Bucket de estado `devops-myapp-bucket` | Ya existente en `eu-south-2` | Terraform no lo crea |
| Par de claves SSH | Rutas por `var.public_key_location` y `var.private_key_location` | Los defaults apuntan a una ruta personal; sustitúyelos |
| Cuota Spot de la cuenta | ≥ 6 vCPU (la cuenta validada tiene **8**) | Código de cuota `L-34B43A08`. Ver [Resolución de problemas](#resolución-de-problemas) |

El profile debe poder crear VPC, EC2, IAM, S3 y SSM, y leer y escribir el estado en el bucket del backend.

## Versiones y compatibilidad

Revisado el 2026-12-01 (componentes del laboratorio: 2026-12-05). Criterio: **estabilidad**, es decir, versiones con soporte y probadas oficialmente entre sí. Por eso Kubernetes va una versión menor por detrás de la última (1.37).

| Componente | Versión en el proyecto | Qué dice la referencia oficial | Estado |
|---|---|---|---|
| Kubernetes | `v1.36` (instala `v1.36.7`) | Reciben parches las 3 últimas ramas: 1.37, 1.36 y 1.35 ([kubernetes.io](https://kubernetes.io/releases/)). ⚠️ Fin de soporte de 1.36 hacia junio de 2027, según rastreadores externos | ✅ |
| containerd | `2.3.7` (de `dnf`, sin fijar) | Para Kubernetes 1.36 recomienda `2.3.0+` o `2.2.0+`. La rama 2.3 es LTS hasta el 2028-04-30 ([containerd.io](https://containerd.io/releases/)) | ✅ |
| Calico | `v3.33.1` | Probado con Kubernetes 1.35, 1.36 y 1.37 ([docs.tigera.io](https://docs.tigera.io/calico/latest/getting-started/kubernetes/requirements)). La v3.28 anterior solo se probó con 1.27–1.30 | ✅ Validado el 2026-12-01 |
| Kernel (AL2023) | `6.12` (validados `6.12.115` y `6.12.116`) | AL2023 mantiene los kernels 6.1, 6.12 y 6.18. Cada uno tiene 4 años de soporte: 2 completos y 2 de mantenimiento, en los que ya no se corrigen los fallos de seguridad leves ni medios ([AWS](https://docs.aws.amazon.com/linux/al2023/ug/kernel-lifecycle.html)). El 6.12 salió en abril de 2025. El 6.1 (marzo de 2023) ya está en mantenimiento (⚠️ fin deducido: hacia marzo de 2027) | ✅ Validado el 2026-12-01 |
| Helm (local) | `v4.3.1` | Helm 4.3.x admite Kubernetes 1.34–1.37 ([helm.sh](https://helm.sh/docs/topics/version_skew/)) | ✅ |
| `kubectl` (local) | `v1.37.1` | Se admite una versión menor arriba o abajo del API Server ([kubernetes.io](https://kubernetes.io/releases/version-skew-policy/)) | ✅ |
| AWS EBS CSI driver | chart `2.68.1` (app `v1.68.1`) | Es la última versión. El driver es compatible con todas las versiones de Kubernetes que tienen soporte ([GitHub](https://github.com/kubernetes-sigs/aws-ebs-csi-driver)) | ✅ |
| Gateway API (CRD, canal Standard) | `v1.6.3` | Sin versiones LTS. La rama 1.6 (2026-06-29) lleva 3 parches, el último el 2026-10-06; la 1.7.0 (2026-10-29) aún no tiene ninguno. El proyecto admite como mínimo las 5 últimas versiones menores de Kubernetes ([GitHub](https://github.com/kubernetes-sigs/gateway-api/releases)) | ✅ Validado el 2026-12-05 (guía, pasos 4-7) |
| NGINX Gateway Fabric | chart `2.8.1` | Gateway API `1.6.3`, Kubernetes `1.32+` (tabla de compatibilidad del [README del proyecto](https://github.com/nginx/nginx-gateway-fabric)). La 2.9.x ya usa Gateway API 1.7.0 | ✅ Validado el 2026-12-05 (guía, pasos 4-7) |
| mariadb-operator | charts `26.10.2` (`-crds`, operador y `mariadb-cluster`) | Kubernetes `>= 1.31` y MariaDB Community `>= 10.6`; su imagen de MariaDB de serie es `12.3.3` ([GitHub](https://github.com/mariadb-operator/mariadb-operator)) | ✅ Validado el 2026-12-05 (guía, pasos 4-7), con recuperación automática de réplicas |
| MariaDB | `12.3.4` (imagen oficial `mariadb`) | 12.3 es LTS: GA el 2026-05-28, soporte de la comunidad hasta el 2029-06-12 ([endoflife.date](https://endoflife.date/mariadb)) | ✅ Validado el 2026-12-05 (guía, pasos 4-7). Arranca `12.3.4-MariaDB-ubu2404-log` |
| phpMyAdmin | `5.2.3` (imagen oficial `phpmyadmin`) | Última versión publicada en Docker Hub (comprobado el 2026-12-05) | ✅ Validado el 2026-12-05 por `curl` (login del usuario `lab`). ⚠️ Navegador sin probar |

> **Stack actual (desde el 2026-12-05):** Gateway API + NGINX Gateway Fabric, MariaDB con mariadb-operator y phpMyAdmin. Validado el 2026-12-05 en un clúster vivo (pasos 1-7 de `docs/lab-k8s-mariadb-gateway.md`, dos instalaciones completas): Gateway y CLB, MariaDB con replicación, *failover*, recuperación automática de réplicas y *switchover*, phpMyAdmin por HTTPS con login por `curl`, y `scripts/k8s-teardown.sh` (código `0`, sin discos huérfanos). ⚠️ Sin probar con este stack: el paso 7.5 (navegador), `scripts/destroy.sh` completo y la caída de un worker entero.
>
> **Historial del stack anterior** (ingress-nginx, MongoDB y mongo-express, retirados el 2026-12-05): el laboratorio completo se validó el 2026-11-25 con Calico v3.28.0 y kernel 6.1. El 2026-12-01 se validaron con las versiones actuales el clúster base, el tráfico entre pods de distintos nodos e ingress-nginx (paso 4 de la guía y una regla Ingress real). El 2026-12-04 se validaron también el Deployment (paso 2), el EBS CSI driver (paso 3), la instalación de MongoDB (paso 5) y el estado del replica set (6.2). Ese mismo día se validaron la entrada por el Classic Load Balancer (paso 4) y la destrucción con clúster vivo (8, `63 destroyed`), esta última solo con ingress-nginx. El 2026-12-05 se validaron mongo-express por el CLB (7.1-7.3), con la regla Ingress en `k8s/mongo-express/ingress.yaml`, y `k8s-teardown.sh` con MongoDB y sus 3 discos (`✅ Nada pendiente en AWS fuera de Terraform`). ⚠️ La persistencia y el failover (6.3-6.6), el paso 7.4 (navegador) y `destroy.sh` completo con MongoDB y sus discos (8) no se han repetido todavía con Calico v3.33.1 y kernel 6.12.

## Inicio rápido

1. Clona el repositorio.

   ```bash
   git clone <URL_DEL_REPOSITORIO> terraform-bootcamp
   cd terraform-bootcamp
   ```

2. Comprueba las credenciales del profile `dev` y el bucket del backend.

   ```bash
   aws sts get-caller-identity --profile dev
   aws s3api head-bucket --bucket devops-myapp-bucket --profile dev
   ```

3. Crea `terraform.tfvars` (`.gitignore` lo excluye). Sustituye los marcadores `<...>`.

   ```terraform
   env_prefix           = "<prefijo>"            # nombra los recursos; el bucket será <prefijo>-bootstrap-scripts
   aws_region           = "<región>"
   avail_zone           = "<zona-de-disponibilidad>"
   vpc_cidr_block       = "<cidr-vpc>"
   subnet_cidr_block    = "<cidr-subred>"
   k8s_version          = "v1.36"                # "v1.36" (validada) o "v1.37"
   pod_network_cidr     = "<cidr-pods>"          # no debe solapar con vpc_cidr_block
   root_volume_size     = 12                     # GB; mínimo el snapshot de la AMI
   image_name           = "al2023-ami-2023.*-kernel-6.12-x86_64"
   owner                = "amazon"

   # Opcionales (con default)
   # cp_instance_type     = "c7i-flex.large"
   # worker_instance_type = "c7i-flex.large"   # 4 GB: necesario para el laboratorio
   # aws_profile          = "dev"
   # spot_max_price       = "0.04"
   # public_key_location  = "<ruta>/id_ed25519.pub"
   # private_key_location = "<ruta>/id_ed25519"
   ```

4. Inicializa, revisa y aplica.

   ```bash
   terraform init
   terraform plan -out=tfplan      # esperado: Plan: 63 to add
   terraform apply tfplan
   ```

   El `apply` no termina hasta que el clúster está validado. La espera máxima sin errores es de unos 28 minutos (ver [tiempos de espera](#tiempos-de-espera)). En la práctica, unos 10 minutos.

   <!-- TODO: añadir captura real del output final del apply en docs/img/terraform-apply-ok.png -->


5. Configura `kubectl` en tu máquina (convive con minikube; ver [Uso de kubectl](#uso-de-kubectl)).

   ```bash
   source scripts/setup-kubeconfig.sh
   kubectl get nodes
   ```

   <!-- TODO: añadir captura real de kubectl get nodes con 3 nodos Ready en docs/img/kubectl-get-nodes.png -->

6. Destruye los recursos cuando termines.

   ```bash
   scripts/destroy.sh          # pide confirmación; con --yes no pregunta
   ```

   El script hace, en este orden y solo si el paso anterior salió bien: `scripts/k8s-teardown.sh` (releases de Helm, PVC y discos EBS, fuera de Terraform) → `terraform destroy` (esperado: `Resources: 63 destroyed`, validado el 2026-12-04; incluye el CLB) → `scripts/k8s-teardown.sh --sweep-only` (barrido final de discos huérfanos en AWS) → limpieza local. Termina con código `0` si no queda nada en Terraform ni en AWS. Detalle en la [guía del laboratorio, paso 8](docs/lab-k8s-mariadb-gateway.md#8-destrucción-sin-huérfanos).

   Si ejecutaste `terraform destroy` a mano, lanza igualmente `scripts/destroy.sh --yes`: ve el estado vacío, salta el teardown y el `destroy`, comprueba que no quedan instancias ni balanceadores y el barrido borra los discos huérfanos.

   El bucket de estado del backend no lo gestiona este proyecto y no se elimina.

---

## Laboratorio: MariaDB y Gateway API con Helm

Guía completa paso a paso: **[docs/lab-k8s-mariadb-gateway.md](docs/lab-k8s-mariadb-gateway.md)**. Pasos 1-7 y el teardown validados el 2026-12-05. ⚠️ Sin probar: el navegador (7.5) y `destroy.sh` completo con este stack.

| Paso | Qué se practica | Archivo |
|---|---|---|
| 2 | Deployment: aplicar, escalar, *rolling update*, `rollout undo`, autocuración | `k8s/01-nginx-deployment/nginx.yaml` (manifiesto propio) |
| 3 | Discos EBS dinámicos: StorageClass `gp3` por defecto, cifrada, `WaitForFirstConsumer`, `reclaimPolicy: Delete` | `k8s/aws-ebs-csi-driver/custom-values.yaml` (chart 2.68.1) |
| 4 | Gateway API (v1.6.3): GatewayClass, Gateway con HTTP y HTTPS (certificado autofirmado) en NodePort fijo 30080/30443, detrás de un Classic Load Balancer creado por Terraform | `k8s/nginx-gateway-fabric/custom-values.yaml` (chart 2.8.1), `k8s/nginx-gateway-fabric/gateway.yaml` y `clb.tf` |
| 5-6 | Un operador de Kubernetes: MariaDB 12.3 LTS como StatefulSet de 3 réplicas con replicación, un PVC de 1 GiB por réplica, *failover* automático y persistencia | `k8s/mariadb-operator/custom-values.yaml` y `k8s/mariadb/custom-values.yaml` (charts 26.10.2) |
| 7 | phpMyAdmin detrás del Gateway, solo por HTTPS (HTTPRoute con redirección) y con login | `k8s/phpmyadmin/phpmyadmin.yaml` y `k8s/phpmyadmin/httproute.yaml` |
| 8 | Destrucción sin huérfanos | `scripts/destroy.sh` (usa `scripts/k8s-teardown.sh`) |

Cada `custom-values.yaml` lleva en su cabecera el chart, la **versión fijada**, el comando de instalación y el motivo de cada valor sobrescrito. **Ningún archivo contiene contraseñas ni claves**: mariadb-operator genera las de MariaDB en Secrets, phpMyAdmin las pide en su pantalla de login y el certificado TLS del Gateway se crea en la guía (paso 4.3).

```mermaid
flowchart LR
    U["PC"] -->|"https://phpmyadmin.lab.local (443)"| CLB["Classic LB (Terraform)"]
    CLB -->|"30443"| NP["NodePort en cualquier worker"]
    NP --> GW["Gateway lab-gateway<br/>(NGINX Gateway Fabric)"] -->|"HTTPRoute"| PMA["phpMyAdmin"] --> PRI["mariadb-primary"]
    PRI --> M0["mariadb-0 (primario)"] --> D0[("EBS 1 GiB")]
    M0 -.->|"replicación"| M1["mariadb-1"] --> D1[("EBS 1 GiB")]
    M0 -.->|"replicación"| M2["mariadb-2"] --> D2[("EBS 1 GiB")]
```

**Avisos:**

- Todas las imágenes del laboratorio son **oficiales y mantenidas** (MariaDB, phpMyAdmin, NGINX Gateway Fabric). Se dejaron Bitnami (`bitnamilegacy`, congeladas) e ingress-nginx (retirado en marzo de 2026).
- ⚠️ phpMyAdmin queda accesible desde internet a través del CLB: solo por HTTPS, con el usuario `lab` (sin permisos fuera de su base de datos) y destruyendo el clúster al acabar. Ver [Versiones y compatibilidad](#versiones-y-compatibilidad).
- **Los discos de los PVC los crea Kubernetes, no Terraform**: `terraform destroy` no los borra. `scripts/k8s-teardown.sh` desinstala las releases, borra los PVC, espera a que el driver elimine los discos y, después, barre AWS buscando discos con las etiquetas `Project=<env_prefix>` y `ManagedBy=aws-ebs-csi-driver` (los discos raíz de Terraform no las llevan). Devuelve un código distinto de `0`, con un ❌, si queda algo o si no pudo comprobarlo (un fallo al consultar no cuenta como «vacío»). `scripts/destroy.sh` lo ejecuta antes y después de `terraform destroy`, y no destruye si el primer paso falla.

## Variables de entorno

El repositorio no contiene `.env` ni ficheros de entorno. Hay tres niveles de variables.

### Variables de Terraform (`variables.tf`)

| Variable | Obligatoria | Default | Uso |
|---|---|---|---|
| `env_prefix` | Sí | — | Prefijo de recursos, ruta SSM `/<env_prefix>/*` y nombre del bucket de scripts |
| `aws_region` | Sí | — | Región del provider y `--region` en los scripts |
| `aws_profile` | No | `"dev"` | Profile del provider y de `wait.tf` |
| `avail_zone` | Sí | — | Subred e instancias |
| `vpc_cidr_block` | Sí | — | CIDR de la VPC |
| `subnet_cidr_block` | Sí | — | CIDR de la subred pública |
| `cp_instance_type` | No | `"c7i-flex.large"` | Tipo del control-plane (debe ser elegible para Free Tier en la cuenta) |
| `worker_instance_type` | No | `"c7i-flex.large"` | Tipo de los workers (4 GB, necesario para el laboratorio) |
| `root_volume_size` | Sí | — | Disco raíz en GB (mínimo el snapshot de la AMI) |
| `k8s_version` | Sí | — | Rama del repositorio de Kubernetes (script 05). Solo `v1.36` o `v1.37` (`validation`) |
| `pod_network_cidr` | Sí | — | `kubeadm init --pod-network-cidr` y CIDR del `Installation` de Calico |
| `spot_max_price` | No | `"0.04"` | Precio máximo Spot en USD/hora **por instancia** |
| `public_key_location` | No | `/home/<usuario>/.ssh/id_ed25519.pub` | Clave pública del `aws_key_pair` |
| `private_key_location` | No | `/home/<usuario>/.ssh/id_ed25519` | Clave privada que usan `wait-for-cluster.sh` y los outputs SSH |
| `image_name` | Sí | — | Patrón de nombre de la AMI |
| `owner` | Sí | — | Propietario de la AMI |

### Variables inyectadas en los scripts (`templatefile`)

| Script | Variables |
|---|---|
| `bootstrap.sh.tpl` | `bucket`, `region`, `node_role`, `node_name` |
| `common/05-kubernetes.sh` | `k8s_version` |
| `control-plane/06-kubeadm-init.sh` | `pod_network_cidr`, `env_prefix`, `aws_region` |
| `worker/06-kubeadm-join.sh` | `env_prefix`, `aws_region`, `cp_private_ip` |

### Variables de entorno en ejecución

| Nombre | Dónde | Valor / uso |
|---|---|---|
| `NODE_ROLE`, `NODE_NAME` | `bootstrap.sh.tpl` hacia `init.sh` | `control-plane` / `worker` y nombre del nodo. Otro rol aborta |
| `KUBECONFIG` | `06-kubeadm-init.sh` | `/etc/kubernetes/admin.conf` |
| `KUBECONFIG` | `setup-kubeconfig.sh` (máquina local) | `~/.kube/config:~/.kube/<contexto>.conf` |

Entradas de `wait-for-cluster.sh` (las pasa `wait.tf` como variables de entorno):

| Variable | Obligatoria | Default |
|---|---|---|
| `CP_IP` | Sí | — |
| `ENV_PREFIX` | Sí | — |
| `AWS_REGION` | Sí | — |
| `EXPECTED_NODES` | Sí | `wait.tf`: `1 + length(aws_instance.worker)` |
| `AWS_PROFILE` | No | El de la AWS CLI |
| `SSH_KEY` / `SSH_USER` | No | `$HOME/.ssh/id_ed25519` / `ec2-user` |
| `SSM_RETRIES`/`SSM_INTERVAL`, `SSH_RETRIES`/`SSH_INTERVAL`, `NODES_RETRIES`/`NODES_INTERVAL` | No | `40/30`, `20/10`, `30/10` |

Variables opcionales de `setup-kubeconfig.sh`: `K8S_CONTEXT` (`dev-k8s`), `SSH_KEY`, `SSH_USER`, `RC_FILE` (`~/.zshrc`), `NO_PERSIST`, `TF_DIR`. De `k8s-teardown.sh`: `K8S_CONTEXT`, `ENV_PREFIX` (`dev-k8s`), `AWS_PROFILE` (`dev`), `AWS_REGION` (`eu-south-2`), `PV_WAIT_SECONDS` (`300`) y las opciones `--yes` y `--sweep-only`. De `destroy.sh`: `K8S_CONTEXT` (`dev-k8s`), `AWS_PROFILE` (`dev`) y la opción `--yes`. El prefijo y la región no se pasan: los lee de `custom-values.yaml` y los compara con `terraform.tfvars`.

## Endpoints / uso

El servicio base es el propio clúster. El [laboratorio](#laboratorio-mariadb-y-gateway-api-con-helm) despliega además un Gateway (NGINX Gateway Fabric) y phpMyAdmin, accesibles a través del CLB (`terraform output clb_dns_name`).

### Puertos expuestos (Security Groups)

| Endpoint | Puerto | Origen permitido |
|---|---|---|
| SSH al control-plane: `ec2-user@<CP_PUBLIC_IP>` | 22/tcp | `0.0.0.0/0` |
| API Server: `https://<CP_PUBLIC_IP>:6443` | 6443/tcp | `0.0.0.0/0` y SG worker |
| SSH a los workers: `ec2-user@<WORKER_PUBLIC_IP>` | 22/tcp | `0.0.0.0/0` |
| HTTP/HTTPS del laboratorio: `http://<clb_dns_name>` | 80/tcp, 443/tcp | `0.0.0.0/0` (SG clb) |
| NodePort del Gateway en los workers | 30080/tcp, 30443/tcp | Solo SG clb (`worker_nodeport`). El resto de 30000–32767 queda cerrado |
| kubelet | 10250/tcp | SG cp hacia CP y workers |
| etcd | 2379–2380/tcp | SG cp (self) |
| kube-proxy health | 10256/tcp | SG worker (self) |
| Calico VXLAN | 4789/udp | CP↔workers, CP↔CP y worker↔worker |
| BGP | 179/tcp | CP↔workers, CP↔CP y worker↔worker |
| Calico Typha | 5473/tcp | Workers→CP, CP→workers y worker↔worker |
| Salida | todos | `0.0.0.0/0` |

### Outputs de Terraform

| Output | Contenido |
|---|---|
| `control_plane_public_ip` | IP pública del control-plane |
| `control_plane_private_ip` | IP privada del control-plane |
| `worker_public_ips` | IPs públicas de los workers (orden = `worker-1`, `worker-2`) |
| `worker_private_ips` | IPs privadas de los workers |
| `ssh_control_plane` | Comando SSH al control-plane (usa `var.private_key_location`) |
| `wait_for_cluster` | Mensaje de clúster validado. Depende de `null_resource.wait_for_cluster` |
| `watch_init_log` | `tail -f` del log de init por SSH |
| `estimated_cost_per_hour` | Tope de coste calculado: tipos de instancia, número de workers y `spot_max_price` × nodos |

### Uso de kubectl

En el control-plane, `kubectl` ya está configurado para `ec2-user` (`/home/ec2-user/.kube/config`):

```bash
$(terraform output -raw ssh_control_plane)
kubectl get nodes -o wide
```

Desde tu máquina local (validado), después de cada `apply`:

```bash
source scripts/setup-kubeconfig.sh
```

El script descarga el kubeconfig por SSH, lo guarda en `~/.kube/dev-k8s.conf` (permisos `600`) apuntando a la IP pública, que está en los SAN del certificado, con clúster, usuario y contexto `dev-k8s`. Además deja `KUBECONFIG=~/.kube/config:~/.kube/dev-k8s.conf` en la terminal y en `~/.zshrc`. **Convive con minikube**: `~/.kube/config` nunca se reescribe y solo cambia su `current-context`. Para cambiar de clúster: `kubectl config use-context minikube` / `dev-k8s`.

## Build y ejecución en producción

No hay artefactos que construir (ni imágenes ni binarios). El "build" es el ciclo de Terraform. Tampoco hay CI/CD en el repositorio ni un entorno de producción definido. En su estado actual es un laboratorio: ver [Seguridad](#seguridad) y [Limitaciones](#limitaciones-conocidas-y-próximos-pasos) antes de usarlo con cargas reales.

```mermaid
flowchart LR
    A["1 · terraform init<br/>backend S3 + providers"] --> B["2 · terraform plan"]
    B --> C["3 · apply: VPC, subred, SG, IAM,<br/>bucket y parámetros SSM"]
    C --> D["4 · apply: aws_s3_object<br/>(scripts en S3)"]
    D --> E["5 · EC2 control-plane<br/>user_data"]
    E --> D2["6 · script del worker<br/>con cp_private_ip"]
    D2 --> F["7 · EC2 workers"]
    E --> G["8 · null_resource<br/>wait-for-cluster.sh"]
    F --> G
    G --> H["9 · output:<br/>clúster validado"]
```

```bash
terraform init
terraform plan -out=tfplan
terraform apply tfplan
```

### Tiempos de espera

| Quién | Espera | Límite |
|---|---|---|
| `wait-for-cluster.sh`, fase 1 (`cp-ready` en SSM) | 40 × 30 s | 20 min |
| `wait-for-cluster.sh`, fase 2 (SSH) | 20 × 10 s | 200 s |
| `wait-for-cluster.sh`, fase 3 (nodos Ready) | 30 × 10 s | 5 min |
| Worker: `cp-ready` y `join-command` vigente en SSM | 40 × 30 s | 20 min |
| Worker: `/healthz` del API | 30 × (hasta 5 s de `curl` + 5 s) | ~5 min |
| Control-plane: socket de containerd | 30 × 5 s | 2,5 min |
| Control-plane: `tigera-operator` | 24 × 15 s | 6 min |
| Control-plane: API Server local | 30 × (hasta 5 s de `kubectl` + 5 s) | ~5 min |
| `k8s-teardown.sh`: borrado de PVs de EBS | 10 s | `PV_WAIT_SECONDS` (300 s) |

## Comandos útiles

```bash
# Terraform (desde la raíz del repo)
terraform fmt -check -recursive
terraform validate
terraform output
terraform output -raw control_plane_public_ip
terraform apply -replace='aws_instance.worker[0]'     # recrear un worker (si el clúster tiene más de 24 h, antes "Regenerar el join command")
```

> **Recrear el control-plane:** usa `terraform destroy` + `terraform apply`, no `-replace=aws_instance.control_plane`. Los workers no se recrean con él (su `user_data` no depende del control-plane) y se quedarían unidos al clúster antiguo. Además, la cuota Spot no permite sustituir las 3 instancias a la vez.
>
> **Por qué el aviso de las 24 h:** el token que crea `kubeadm token create` caduca a las 24 h por defecto. Un worker nuevo con el `join-command` viejo de SSM no podría unirse.

```bash
# En el control-plane (por SSH)
kubectl get nodes -o wide
kubectl get pods -A -o wide
kubectl get pods -n calico-system -o wide

# Logs de arranque (init.sh escribe uno por fase)
sudo tail -f /var/log/k8s-init/init.log
sudo ls /var/log/k8s-init/
sudo cat /var/log/k8s-init/04-containerd.log
```

```bash
# Estado de coordinación en SSM
aws ssm get-parameter --name "/<env_prefix>/cp-ready" \
  --query "Parameter.Value" --output text --region <región> --profile dev

aws ssm get-parameter --name "/<env_prefix>/join-command" --with-decryption \
  --query "Parameter.Value" --output text --region <región> --profile dev
```

```bash
# Regenerar el join command (ejecutar en el control-plane)
JOIN_CMD=$(sudo kubeadm token create --print-join-command)
aws ssm put-parameter --name "/<env_prefix>/join-command" --value "$JOIN_CMD" \
  --type SecureString --overwrite --region <región>
```

```bash
# Repetir la validación manualmente
CP_IP=$(terraform output -raw control_plane_public_ip) ENV_PREFIX=<env_prefix> \
AWS_REGION=<región> AWS_PROFILE=dev EXPECTED_NODES=3 \
bash scripts/wait-for-cluster.sh
```

```bash
# Destrucción completa con controles entre pasos
scripts/destroy.sh

# Solo el barrido: discos y snapshots del EBS CSI driver que queden en AWS
scripts/k8s-teardown.sh --sweep-only
```

## Resolución de problemas

Los mensajes son los que emiten los scripts del repositorio o AWS.

| Síntoma | Causa probable | Solución |
|---|---|---|
| `apply` falla en `null_resource.wait_for_cluster` con un timeout de nodos Ready | Un worker no se unió o no se lanzó el Spot | `kubectl get nodes` en el CP; revisa `/var/log/k8s-init/` en el worker y reaplica |
| `Timeout: control plane listo` (fase 1 de `wait-for-cluster.sh`) | El bootstrap del CP falló: repo de Kubernetes inalcanzable, `kubeadm init` fallido, etc. | SSH al CP, `sudo tail -n 100 /var/log/k8s-init/init.log` y el log de la fase que falló |
| `Timeout: SSH disponible` | SG, IP pública o clave privada que no corresponde a la pública registrada | Comprueba que `private_key_location` es la pareja de `public_key_location`; prueba `ssh -v` |
| `ERROR: K8S_VERSION está vacía` (fase 05) | `k8s_version` vacía | Defínela en `terraform.tfvars` |
| `ERROR: repositorio kubernetes no disponible` (fase 05) | `k8s_version` no existe en `pkgs.k8s.io` o el nodo no tiene salida a Internet | Verifica el formato `v1.NN` y que la rama exista; revisa la salida del SG |
| `ERROR: tigera-operator no disponible tras 6 minutos` | Sin acceso a `raw.githubusercontent.com` o el operador no arranca | `kubectl get pods -n tigera-operator` en el CP; revisa egress y recursos del nodo |
| `terraform plan` falla con `k8s_version debe ser "v1.36" … o "v1.37"` | Rama de Kubernetes que Calico v3.33 no prueba con el fichero de CRD del script | Usa `v1.36` (validada) o `v1.37`. Para otra rama, cambia antes `CALICO_VERSION` y el fichero de CRD en `06-kubeadm-init.sh` |
| Log del worker: `join-command obsoleto (apunta a '…', se espera '…')` | SSM conserva el join de un control-plane anterior (`ignore_changes`) | Normal tras sustituir el control-plane: el worker espera al nuevo (validado: 1 espera de 30 s) |
| Worker: `ERROR: timeout — SSM solo tenía un join-command obsoleto` | El control-plane nuevo nunca publicó su join | Revisa `/var/log/k8s-init/` en el control-plane |
| Worker: `No se pudo establecer conexión ... /healthz` | SG o CP caído | Revisa 6443 desde el SG worker y el estado del CP |
| `MaxSpotInstanceCountExceeded` en el `apply` | Cuota Spot de la cuenta (validada: 8 vCPU). El clúster usa 6, pero AWS sigue contando unos minutos las instancias recién terminadas | Espera unos minutos y repite `terraform apply` (crea solo lo que falta). No sustituyas las 3 instancias a la vez |
| `terraform init` falla en el backend | El bucket `devops-myapp-bucket` no existe o el profile no tiene acceso | Crea el bucket o ajusta permisos |
| `BucketAlreadyExists` al crear el bucket de scripts | `<env_prefix>-bootstrap-scripts` es un nombre global | Cambia `env_prefix` |
| `InsufficientInstanceCapacity` o petición Spot no cumplida | Sin capacidad Spot para el tipo en la AZ, o `spot_max_price` por debajo del precio | Sube `spot_max_price`, cambia de tipo o de AZ |
| `InvalidParameterCombination … not eligible for Free Tier` | Tipo de instancia no admitido por una cuenta en plan gratuito | Usa un tipo elegible (validado: `c7i-flex.large`, `m7i-flex.large`, `t3.small`…) |
| Problemas del laboratorio (PVC `Pending`, Gateway sin `PROGRAMMED`, 404 de una HTTPRoute…) | — | Sección 9 de [docs/lab-k8s-mariadb-gateway.md](docs/lab-k8s-mariadb-gateway.md#9-resolución-de-problemas) |

## Seguridad

### Controles presentes

- El join command se guarda como `SecureString` en SSM. No se pasa por `user_data` ni por SSH.
- IAM por tipo de nodo: el control-plane solo puede **escribir** sus 2 parámetros SSM y los workers solo **leerlos**. S3 de solo lectura acotado a los prefijos de cada rol. La política del EBS CSI (`AmazonEBSCSIDriverPolicyV2`) solo gestiona volúmenes etiquetados por el driver y va únicamente en los workers.
- IMDSv2 obligatorio en todas las instancias (`http_tokens = "required"`).
- El bucket de scripts bloquea el acceso público (`aws_s3_bucket_public_access_block`).
- No hay credenciales en el código: el provider y el backend usan el profile local `dev`. Los `custom-values.yaml` del laboratorio no contienen contraseñas.
- `.gitignore` excluye `.terraform`, `*.tfstate`, `*.tfstate.*`, `*.tfvars` y los planes guardados (`tfplan`, `*.tfplan`).
- Los puertos internos (kubelet, etcd, kube-proxy, Calico) se abren por referencia de SG, no por CIDR.
- Los discos de los PVC del laboratorio van cifrados (`encrypted: "true"` en la StorageClass `gp3`).

### Riesgos abiertos

| Severidad | Riesgo | Dónde | Mitigación propuesta |
|---|---|---|---|
| Alta (aceptado) | SSH (22) y API Server (6443) abiertos a `0.0.0.0/0` | `cp_ssh`, `worker_ssh`, `cp_k8s_api` | Decisión aceptada para el laboratorio (nodos temporales, IP doméstica dinámica, la API exige certificado de cliente). En un entorno permanente: CIDR de administración `/32`, VPN o SSM Session Manager (el rol ya incluye `AmazonSSMManagedInstanceCore`) |
| Media | phpMyAdmin (laboratorio) es accesible desde Internet a través del CLB. Va por HTTPS con un certificado autofirmado (el HTTP redirige). Los NodePort solo admiten el SG del CLB | `clb.tf`, `clb_public`, `k8s/phpmyadmin/` | Login con el usuario `lab` (solo su base de datos), contraseña aleatoria y destrucción al acabar cada sesión. En un entorno permanente: certificado de una autoridad (cert-manager) y restringir el origen en `clb_public` |
| Media | Nodos en subred pública con IP pública | `instances.tf`, `main.tf` | Subred privada con NAT, o acceso solo por SSM |
| Media | Backend sin `encrypt` explícito (el bloqueo `use_lockfile` sí está activo). Nombre genérico que puede compartirse con otro proyecto | `providers.tf` | Activar cifrado; key específica del proyecto |
| Media | Discos raíz sin `encrypted` explícito | `instances.tf` | `encrypted = true` en `root_block_device` |
| Baja | Si la replicación de una réplica falla al repetir un `ALTER USER 'repl'`, el log del contenedor `mariadb` muestra la contraseña del usuario de replicación en claro (visto el 2026-12-05) | Logs de los pods de MariaDB (`kubectl logs`) | Laboratorio temporal: la contraseña muere con el clúster. No compartas esos logs. En un entorno permanente: limitar quién puede leer logs en el namespace |
| Baja | `StrictHostKeyChecking=no` en `wait-for-cluster.sh` y `setup-kubeconfig.sh`, y `curl -k` en el healthz del worker | scripts | Aceptable en laboratorio (instancias nuevas en cada `apply`); endurecer para producción |
| Baja | `.gitignore` no cubre `kubeconfig`, `*.pem`, `*.tfvars.json` ni `crash.log` | `.gitignore` | Ampliarlo. El kubeconfig contiene credenciales de administrador (`setup-kubeconfig.sh` lo guarda fuera del repo, en `~/.kube/`) |
| Baja | Rutas personales en los defaults de las claves SSH | `variables.tf` | Sustituir por rutas propias en `terraform.tfvars` |

## Limitaciones conocidas y próximos pasos

| Prioridad | Limitación | Próximo paso |
|---|---|---|
| 1 | Un único control-plane Spot con etcd en el disco raíz y sin backup: una interrupción pierde el clúster | Control-plane On-Demand o varios CP, y backup de etcd |
| 1 | La cuota Spot de la cuenta (8 vCPU) no permite sustituir las 3 instancias a la vez | Sustituir los workers de uno en uno. Para el control-plane, `destroy` + `apply` (ver [Comandos útiles](#comandos-útiles)) |
| 2 | Con 2 workers y 3 réplicas, MariaDB coloca 2 pods en el mismo worker. ⚠️ La caída de un worker entero no se ha probado (sí la de un pod, validada el 2026-12-05) | Un tercer worker y `affinity.antiAffinityEnabled: true` en `k8s/mariadb/custom-values.yaml` |
| 2 | El bootstrap usa `set -euo pipefail` y no reintenta `aws s3 cp` | Añadir reintentos en `bootstrap.sh.tpl` |
| 2 | `most_recent = true` en la AMI no es reproducible entre despliegues | Fijar la AMI o su patrón completo |
| 2 | Reglas CP↔CP (etcd, kubelet, VXLAN, BGP) pensadas para HA, innecesarias con un solo control-plane | Mantener solo las necesarias o activar HA |
| 2 | `dev-k8s` y `eu-south-2` están fijos en `k8s/aws-ebs-csi-driver/custom-values.yaml` (`region`, etiqueta `Project`) y en los defaults de `scripts/k8s-teardown.sh`. Si cambias `env_prefix` o `aws_region`, el barrido no encuentra los discos y siguen cobrando. `scripts/destroy.sh` lo detecta y se para antes de destruir; `k8s-teardown.sh` suelto no | Cambiarlos a mano junto con `terraform.tfvars` (aviso en la cabecera de ambos ficheros) o pasar `ENV_PREFIX` / `AWS_REGION` al script. A futuro: una sola fuente de los valores |
| 2 | ⚠️ `destroy.sh` completo y el paso 7.5 (navegador) no se han probado con el stack nuevo. `docs/arquitectura-infraestructura.drawio` aún muestra el stack anterior | Probarlos en el próximo despliegue y marcarlos como validados. Actualizar el diagrama en un PR aparte |
| 3 | Cambiar un script en S3 no relanza las instancias, porque el `user_data` no cambia | Añadir un hash de los scripts al `user_data` o a un `triggers` |
| 3 | `04-containerd.sh` hace `dnf update` completo en cada nodo nuevo (el `user_data` solo corre en el primer arranque): nodos creados en momentos distintos pueden quedar con versiones distintas. Sin pin de parche de kubelet, kubeadm ni containerd (Calico sí está fijado en `v3.33.1`, y `k8s_version` está limitado a las ramas que Calico prueba) | Fijar versiones de parche si se necesita reproducibilidad exacta. Revisar la tabla [Versiones y compatibilidad](#versiones-y-compatibilidad) al cambiar cualquier versión |
| 3 | Sin pipeline CI/CD ni validaciones automáticas (`validate`, `tflint`, `shellcheck`, análisis de seguridad) | Añadir un pipeline con `fmt`, `validate`, `tflint`, `shellcheck` y un escáner de IaC |

## Licencia

No hay fichero `LICENSE` en el repositorio.

<!-- TODO: elegir una licencia y añadir el fichero LICENSE -->
