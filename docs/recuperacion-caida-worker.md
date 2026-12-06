# Recuperación — AWS termina un worker Spot

Qué hacer cuando AWS se queda sin capacidad Spot y termina uno de los workers del laboratorio. Los pasos y salidas son los del incidente real del **2026-12-06** (validado, sin pérdida de datos). Las horas son locales (CET).

| Campo | Valor |
|---|---|
| Cubre | La pérdida de **un worker** (`worker-1` o `worker-2`) con el laboratorio instalado ([guía](lab-k8s-mariadb-gateway.md)) |
| No cubre | La pérdida del **control plane**: etcd vive en su disco raíz y sin copia, así que se pierde el clúster entero. Hay que volver a desplegar (guía, pasos 1-7) |
| Tiempo | ~15 min de principio a fin. La parte manual son 4 comandos |
| Coste | El del clúster mientras dura (~0,15 USD/h). El worker nuevo sustituye al perdido: no hay coste extra |
| Prevención (pendiente) | Un Auto Scaling Group para los workers, que cree el sustituto solo. Aplazado por decisión del usuario el 2026-12-06 |

---

## 1. Qué pasó el 2026-12-06

| Hora | Qué pasó | Cómo se vio |
|---|---|---|
| 19:18 | AWS termina `worker-1` por falta de capacidad Spot | Petición Spot `closed` · `instance-terminated-no-capacity` |
| 19:20 | El nodo pasa a `NotReady`. Kubernetes le pone los *taints* `node.kubernetes.io/unreachable` | `Kubelet stopped posting node status` |
| ~19:22 | Un `port-forward` a MariaDB falla | `dial tcp 10.0.1.77:10250: connect: no route to host` |
| ~19:26 | A los ~5 min, Kubernetes recrea en `worker-2` los **Deployments** (operador, webhook, cert-controller, controlador del EBS CSI y de NGINX Gateway Fabric). Los pods del **StatefulSet** (`mariadb-0`, `mariadb-1`) se quedan en `Terminating` | `kubectl -n lab get pods` |
| 19:28 | `kubectl delete node worker-1`. Los pods de MariaDB se recrean en `worker-2` | `FailedAttachVolume … waiting on detach` durante ~1 min |
| 19:29 | Los discos se montan en `worker-2` y MariaDB arranca con sus datos | `mariadbd: ready for connections` |
| 19:28-19:30 | `terraform apply` crea un `worker-1` nuevo y lo añade al CLB | `Apply complete! Resources: 2 added, 1 changed, 1 destroyed` · `✅ CLÚSTER LISTO` |
| 19:30 | MariaDB `True`, con `mariadb-0` como primario y el dato de prueba intacto | `hola persistencia` |
| Después | Reparto de nuevo entre los dos workers | Memoria máxima (*limits*) de `worker-2`: del 112 % al 56 % |

**Por qué no hubo *failover* automático:** el operador de MariaDB estaba en el mismo worker que el primario y cayó con él. Durante el incidente, `kubectl get mariadb` siguió mostrando `True` y `PRIMARY mariadb-0`: era un estado viejo que nadie actualizaba.

**Por qué los pods de MariaDB no se movieron solos:** Kubernetes no crea una segunda copia de un pod de StatefulSet hasta estar seguro de que la primera ha muerto, para que nunca haya dos MariaDB escribiendo en el mismo disco. Con el nodo sin contestar, no puede saberlo. Sin *cloud provider* de AWS, nadie borra el nodo: lo haces tú en el paso 3.2.

---

## 2. Cómo reconocerlo

Cualquiera de estos síntomas:

| Síntoma | Dónde |
|---|---|
| Un worker `NotReady` | `kubectl --context dev-k8s get nodes` |
| `dial tcp <IP>:10250: connect: no route to host` | `kubectl logs`, `exec` o `port-forward` a un pod de ese worker |
| Pods en `Terminating` que no desaparecen | `kubectl get pods -A -o wide` |
| phpMyAdmin carga pero no conecta (`mysqli::real_connect(): (HY000/2002)`) | Navegador |

---

## 3. Recuperación paso a paso

### 3.1 · Confirmar que AWS terminó la instancia

No borres un nodo sin comprobarlo: si la instancia sigue viva (por ejemplo, un problema de red), borrar el nodo no la arregla.
```bash
kubectl --context dev-k8s get nodes -o wide
```
```bash
aws ec2 describe-instances --profile dev --region eu-south-2 \
  --filters "Name=tag:Name,Values=dev-k8s-*" \
  --query "Reservations[].Instances[].[Tags[?Key=='Name']|[0].Value,InstanceId,State.Name,StateReason.Message]" \
  --output table
```
```bash
aws ec2 describe-spot-instance-requests --profile dev --region eu-south-2 \
  --query "SpotInstanceRequests[].[InstanceId,State,Status.Code,Status.UpdateTime]" --output table
```
| Esperado (2026-12-06) | Si no |
|---|---|
| El worker `NotReady` · su instancia `terminated` con `Server.SpotInstanceTermination: Spot instance termination` · petición `closed` con `instance-terminated-no-capacity` | Instancia `running`: no es este caso. Revisa la instancia (SSH, `/var/log/k8s-init/`) antes de seguir |

Para ver qué se ha caído con el worker (cambia `worker-1` por el que corresponda):
```bash
kubectl --context dev-k8s get pods -A -o wide --field-selector spec.nodeName=worker-1
```

### 3.2 · Borrar el nodo muerto del clúster

Solo borra el objeto `Node` de Kubernetes: la instancia ya no existe en AWS.
```bash
kubectl --context dev-k8s delete node worker-1
```
```bash
kubectl --context dev-k8s -n lab get pods -o wide
```
| Esperado (2026-12-06) | Por qué |
|---|---|
| `node "worker-1" deleted` y, en segundos, `mariadb-0` y `mariadb-1` en el otro worker con `Init:0/1` | El StatefulSet ya puede recrearlos |
| Eventos `FailedAttachVolume … Volume is already exclusively attached to one node, waiting on detach` durante ~1 min | Kubernetes todavía cree que el disco está en el nodo muerto. En AWS ya está `available`: AWS lo soltó al terminar la instancia. Lo suelta solo (como mucho ~6 min) |

### 3.3 · Esperar a MariaDB

```bash
kubectl --context dev-k8s -n lab wait mariadb/mariadb --for=condition=Ready --timeout=600s
```
```bash
kubectl --context dev-k8s -n lab get mariadb mariadb -o jsonpath='{.status.replication.roles}{"\n"}'
```
| Esperado (2026-12-06) | Si no |
|---|---|
| `condition met` y `{"mariadb-0":"Primary","mariadb-1":"Replica","mariadb-2":"Replica"}`. Si cayó el primario con el operador vivo en otro worker, el primario puede ser otro: es correcto | Una réplica `1/2` que se reinicia: es la recuperación automática de réplicas (guía, paso 6.6 y sección 9). Espera a que termine |

En este punto la base de datos ya funciona, aunque solo con un worker. El resto es devolver el clúster a 2 workers.

### 3.4 · Crear un worker nuevo con Terraform

⚠️ **Si el clúster tiene más de 24 h**, el token para unirse ha caducado: antes, regenera el join command ([README, Comandos útiles](../README.md#comandos-útiles), "Regenerar el join command"). El 2026-12-06 el clúster tenía ~70 min y no hizo falta.
```bash
terraform plan -out=tfplan
```
| Esperado (2026-12-06) | Si no |
|---|---|
| `Plan: 2 to add, 1 to change, 1 to destroy.`: `aws_instance.worker[0]` se crea (`[1]` si fue `worker-2`), `aws_elb.k8s-clb` se actualiza (la instancia nueva) y `null_resource.wait_for_cluster` se sustituye (vuelve a validar el clúster). Ese "destroy" es el `null_resource`, no una instancia | Si el plan destruye o sustituye otra cosa (el control plane, el otro worker), **no apliques**: revisa por qué |

```bash
terraform apply tfplan
```
| Esperado (2026-12-06) | Si no |
|---|---|
| `✅ CLÚSTER LISTO` y `Apply complete! Resources: 2 added, 1 changed, 1 destroyed.` en ~2 min | `InsufficientInstanceCapacity`: AWS sigue sin capacidad Spot. Espera unos minutos y repite el `plan` y el `apply`. Mientras tanto, MariaDB sigue funcionando en un worker |

El nodo nuevo reutiliza el nombre (`worker-1`) pero tiene otra IP privada (el 2026-12-06: `10.0.1.77` → `10.0.1.98`). La IP del CLB no cambia: `/etc/hosts` sigue valiendo.

### 3.5 · Comprobar

```bash
kubectl --context dev-k8s get nodes -o wide
```
```bash
kubectl --context dev-k8s -n lab exec mariadb-1 -c mariadb -- \
  sh -c 'mariadb -uroot -p"$MARIADB_ROOT_PASSWORD" -N -e "SELECT msg FROM lab.pruebas;"'
```
```bash
aws elb describe-instance-health --profile dev --region eu-south-2 \
  --load-balancer-name dev-k8s-clb --query "InstanceStates[].[InstanceId,State]" --output table
```
| Esperado (2026-12-06) |
|---|
| 3 nodos `Ready` · `hola persistencia` (el dato del paso 6 de la guía, leído en una réplica) · los dos workers `InService` |

### 3.6 · Repartir la carga entre los dos workers

**Kubernetes no mueve pods que ya funcionan.** Tras los pasos anteriores, todo el laboratorio está en el worker superviviente y el nuevo está vacío. El 2026-12-06, el worker superviviente tenía comprometida el **112 %** de su memoria (*limits*) y, si AWS lo terminaba también, caían a la vez el primario y el operador.

Primero, mira cómo está:
```bash
kubectl --context dev-k8s get pods -A -o wide | grep -E "NAME|lab |mariadb-operator|ebs-csi-controller|nginx-gateway"
```
```bash
kubectl --context dev-k8s describe nodes worker-1 worker-2 | grep -E "^Name:|memory  "
```
Después, recrea estas piezas: el programador de Kubernetes las pone en el worker más libre, el nuevo.
```bash
kubectl --context dev-k8s -n lab delete pod mariadb-1
```
```bash
kubectl --context dev-k8s -n mariadb-operator rollout restart deploy
```
```bash
kubectl --context dev-k8s -n kube-system rollout restart deploy/ebs-csi-controller
```
| Comando | Por qué |
|---|---|
| Borrar **una réplica** (nunca el primario) | Pasa al worker nuevo con su disco. Quedan 2 pods de MariaDB en un worker y 1 en el otro. Sin corte: el primario sigue atendiendo. Si el primario no es `mariadb-0`, borra otra réplica (mira los papeles en 3.3) |
| Reiniciar el operador | Lo más importante: el operador queda **en otro worker que el primario**. Si cae el worker del primario, el operador sobrevive y hace el *failover* |
| Reiniciar el controlador del EBS CSI | Tiene una sola réplica: mejor que no comparta nodo con todo lo demás |

| Esperado (2026-12-06) |
|---|
| `mariadb-1`, el operador (con su webhook y su cert-controller) y `ebs-csi-controller` en el worker nuevo. Memoria: 680 Mi / 2400 Mi (18 % / 64 %) en uno y 808 Mi / 2112 Mi (21 % / 56 %) en el otro. MariaDB sigue `True` |

⚠️ El programador elige el nodo más libre, pero no lo garantiza: comprueba siempre con el primer comando de este paso.

> `k8s/mariadb/custom-values.yaml` lleva desde el 2026-12-06 `topologySpreadConstraints` (como mucho 1 pod de MariaDB de diferencia entre workers). Ayuda cuando se crean los pods, pero no evita este paso: solo actúa al crear un pod. ⚠️ Sin probar en un clúster.

---

## 4. Qué queda pendiente para que esto sea automático

| Problema de hoy | Mitigación | Estado |
|---|---|---|
| Nadie crea el worker nuevo | Auto Scaling Group con 2 tipos de instancia (`c7i-flex.large` y `m7i-flex.large`, los únicos x86 de 4 GB o más que admite la cuenta en el plan Free, consultado el 2026-12-06) y `capacity_rebalance` | Aplazado |
| El token para unirse caduca a las 24 h | Temporizador en el control plane que renueva el join command en SSM | Aplazado (va con el Auto Scaling Group) |
| Nadie borra el nodo muerto | Temporizador en el control plane que borra los nodos `NotReady` cuya instancia ya no existe | Aplazado (va con el Auto Scaling Group) |
| El operador y el controlador del EBS CSI tienen una sola réplica | Más réplicas, o reglas para que no compartan nodo con el primario | Pendiente |
| Los pods no se reparten solos | `topologySpreadConstraints` (añadido) y, más adelante, un *descheduler* | Parcial |
| Precio Spot por encima del tope | El 2026-12-06, `c7i-flex.large` estaba a 0,0372 USD/h y `m7i-flex.large` a 0,041, con `spot_max_price = 0.04` | Revisar al hacer el Auto Scaling Group |
| La caída del control plane | On-Demand para el control plane y copia de etcd | Pendiente: estudiar coste |
