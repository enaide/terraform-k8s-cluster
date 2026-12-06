# Explicación de los Security Groups del proyecto

> Explicación de las reglas de [`security_group_rules.tf`](../security_group_rules.tf), escrita el 2026-12-06. Se conserva tal como se redactó.

## 1. Qué es un Security Group

Imagina que cada grupo de máquinas es un **edificio con un portero en la puerta**. El portero tiene dos listas:

- **Lista de entrada:** quién puede entrar y por qué puerta (puerto).
- **Lista de salida:** a dónde pueden ir los que están dentro.

Lo que no está en la lista, **no pasa**. Por defecto, todo está cerrado.

Además, **el portero tiene memoria**: si alguien de dentro sale a hacer un recado, cuando vuelve con la respuesta le deja entrar sin mirar la lista. Por eso se dice que los SG son *stateful* (recuerdan cada conexión): **solo hace falta la regla de quien empieza la conversación**, no la de la respuesta.

En el proyecto hay 3 edificios (3 SG, en [security_group.tf](../security_group.tf)):

| SG | Qué protege |
|---|---|
| `sg-control-plane` | El control-plane |
| `sg-worker` | Los 2 workers (los dos dentro del mismo SG) |
| `sg-clb` | El Classic Load Balancer |

## 2. Cómo leer una regla

Toma esta, de [security_group_rules.tf:58-66](../security_group_rules.tf#L58-L66):

```hcl
resource "aws_vpc_security_group_ingress_rule" "cp_k8s_api_from_workers" {
  security_group_id            = aws_security_group.k8s-sg-control-plane.id  # ① DÓNDE: el portero del control-plane
  referenced_security_group_id = aws_security_group.k8s-sg-worker.id         # ② QUIÉN: cualquiera del SG worker
  from_port                    = 6443                                        # ③ QUÉ PUERTA: 6443 (desde…
  to_port                      = 6443                                        #    …hasta: un solo puerto)
  ip_protocol                  = "tcp"                                       # ④ CÓMO: TCP
}
```

Se lee así: **"El portero del control-plane deja entrar por la puerta 6443/TCP a cualquiera que venga del edificio worker"**.

| Campo | En una regla de **entrada** (`ingress_rule`) | En una regla de **salida** (`egress_rule`) |
|---|---|---|
| `security_group_id` | El edificio que **recibe** | El edificio del que se **sale** |
| `referenced_security_group_id` | **Quién llama**: otro SG | **A dónde va**: otro SG |
| `cidr_ipv4` | **Quién llama**: un rango de IP (`0.0.0.0/0` = todo internet) | **A dónde va**: un rango de IP |
| `from_port` / `to_port` | Rango de puertas (2379-2380 abre dos) | Igual |
| `ip_protocol` | `tcp`, `udp` o `-1` (todos) | Igual |

**Por qué un SG como origen y no una IP:** si mañana creas un tercer worker, entra en el SG worker y ya tiene todos los permisos, sin tocar las reglas. Así funcionan casi todas las reglas internas del proyecto.

**`for_each = local.clb_ports`:** crea la regla **dos veces**, una para HTTP (80→30080) y otra para HTTPS (443→30443). Por eso 3 bloques del archivo son en realidad 6 reglas.

## 3. Las reglas por grupos

### A. Salida: a dónde pueden ir

| Regla | Edificio | A dónde | Para qué |
|---|---|---|---|
| `cp_outbound` | control-plane | Todo internet, todos los puertos | Descargar paquetes e imágenes, hablar con S3 y SSM |
| `worker_outbound` | workers | Todo internet, todos los puertos | Igual |
| `clb_to_workers` (×2) | CLB | **Solo** al SG worker, **solo** 30080 y 30443 | Pasar el tráfico al Gateway y hacer los *health checks* |

El CLB está mucho más cerrado que los nodos: solo puede hablar con los workers por esas dos puertas. AWS crea cada SG con una regla de salida "todo permitido", pero **Terraform la borra** al crear el SG, así que solo vale lo que está escrito.

### B. Entrada desde internet

| Regla | Edificio | Puerta | Desde | Para qué |
|---|---|---|---|---|
| `cp_ssh` | control-plane | 22/tcp | Todo internet | SSH desde tu PC |
| `cp_k8s_api` | control-plane | 6443/tcp | Todo internet | `kubectl` desde tu PC |
| `worker_ssh` | workers | 22/tcp | Todo internet | SSH desde tu PC |
| `clb_public` (×2) | CLB | 80 y 443/tcp | Todo internet | El navegador |

Estas son **las únicas puertas abiertas al mundo**. Las 3 primeras están abiertas a todos a propósito (laboratorio con IP de casa que cambia). Es el riesgo "Alta (aceptado)" del README.

### C. La puerta del Gateway: solo desde el CLB

| Regla | Edificio | Puerta | Desde |
|---|---|---|---|
| `worker_nodeport` (×2) | workers | 30080 y 30443/tcp | **Solo** el SG del CLB |

El rango de NodePorts (30000-32767) está **cerrado**. Solo se abren 2 puertas, y solo para el CLB. Si alguien conoce la IP de un worker y prueba `:30080`, no le contesta nadie (lo validamos el 2026-12-05).

### D. Kubernetes entre nodos

| Regla | Edificio | Puerta | Desde | Quién llama a quién |
|---|---|---|---|---|
| `cp_k8s_api_from_workers` | control-plane | 6443/tcp | SG worker | El kubelet de cada worker informa al API Server ("sigo vivo, estos son mis pods") |
| `worker_kubelet_api` | workers | 10250/tcp | SG control-plane | El API Server da órdenes al kubelet del worker: `kubectl logs`, `kubectl exec` |
| `worker_kube_proxy` | workers | 10256/tcp | SG worker | Comprobación de salud de kube-proxy |

### E. Calico: la red de los pods

Calico conecta los pods de máquinas distintas. Tiene 3 piezas, y cada una necesita su puerta **en todas las direcciones** (CP↔workers y worker↔worker):

| Pieza | Puerta | Reglas | Analogía |
|---|---|---|---|
| **VXLAN** | 4789/**udp** | `calico_vxlan_cp`, `calico_vxlan_worker`, `calico_vxlan_worker_self` | El **túnel**: mete el paquete de un pod dentro de otro paquete entre máquinas. Es la única de las tres que mueve datos de verdad |
| **Typha** | 5473/tcp | `calico_typha`, `calico_typha_worker_from_cp`, `calico_typha_worker_self` | El **repartidor de instrucciones**: lleva las reglas de red a cada nodo. Tiene 2 copias que pueden caer en cualquier nodo |
| **BGP** | 179/tcp | `cp_bgp_from_workers`, `worker_bgp_from_cp`, `worker_bgp_self` | El **intercambio de mapas**: cada nodo cuenta a los demás qué pods tiene |

### F. Solo para varios control-planes (hoy no se usan)

`cp_etcd` (2379-2380), `cp_kubelet` (10250 CP→CP), `calico_vxlan_cp_self` y `cp_bgp_self` tienen el mismo SG como origen y como destino. Solo sirven si hubiera **más de un control-plane**. Hoy hay uno, por eso el diagrama los dibuja en gris contra un "control-plane fantasma".

## 4. Un recorrido completo: abrir phpMyAdmin

```text
Tu navegador ──443──▶ [portero CLB]       regla clb_public       ✅ entra (abierto a internet)
CLB ──30443──▶ sale del CLB               regla clb_to_workers   ✅ puede salir hacia el SG worker
          ──▶ [portero worker]            regla worker_nodeport  ✅ entra (viene del SG del CLB)
worker-1 ──4789/udp──▶ [portero worker-2] regla calico_vxlan_worker_self
   (solo si el pod del Gateway está en el otro worker: kube-proxy lo reenvía por el túnel)
La respuesta vuelve por el mismo camino ✅ sin reglas: los porteros tienen memoria
```

**¿Por qué hacen falta dos reglas (`clb_to_workers` y `worker_nodeport`) para un solo salto?** Porque hay **dos porteros**: el del CLB revisa la salida y el del worker revisa la entrada. Si falta una de las dos, el paquete se queda en una de las puertas.

## 5. Cosas que he visto al revisarlas

1. **⚠️ BGP podría sobrar.** El script configura Calico con `encapsulation: VXLAN` y no desactiva BGP en ningún sitio ([06-kubeadm-init.sh:115](../scripts/control-plane/06-kubeadm-init.sh#L115)). Con VXLAN, Calico no necesita BGP para mover el tráfico. No lo he comprobado en un clúster vivo. Si Calico no lo usa, sobrarían 4 reglas, y conviene confirmarlo la próxima vez que levantes el clúster.
2. **Un comentario del código engaña.** Encima de `cp_kubelet` ([línea 68](../security_group_rules.tf#L68)) dice "requerido para `kubectl logs/exec`". Pero esa regla es CP→CP, y `kubectl logs/exec` hacia los workers lo permite `worker_kubelet_api`.
3. **Detalle menor:** `cp_outbound` y `worker_outbound` son las únicas reglas sin `tags`, así que en la consola de AWS aparecen sin nombre.

## 6. Los iconos de la paleta

> **Actualización (2026-12-06):** tras esta revisión se decidió usar `security_identity_and_compliance` como marca de las cajas SG y en la leyenda, y se quitaron de la paleta los otros 4 iconos (`shield`, `network_firewall`, `guardduty` y `firewall_manager`). La regla vigente está en [guia-estilos-diagramas.md](guia-estilos-diagramas.md). El texto de abajo se conserva como se escribió.

He mirado los 5 iconos que añadiste. **Ninguno sirve para dibujar un Security Group**, y la guía ya lo dice: un SG se dibuja como una **caja roja** alrededor de las máquinas, nunca como icono.

| Icono | Qué servicio es | ¿Usarlo? |
|---|---|---|
| `shield` | AWS Shield (protección contra ataques DDoS) | ❌ La guía lo prohíbe expresamente: el proyecto no lo usa |
| `network_firewall` | AWS Network Firewall (cortafuegos de pago para toda la VPC) | ❌ El proyecto no lo tiene |
| `guardduty` | Amazon GuardDuty (detección de amenazas) | ❌ El proyecto no lo tiene |
| `firewall_manager` | AWS Firewall Manager (gestiona reglas de muchas cuentas) | ❌ El proyecto no lo tiene |
| `security_identity_and_compliance` | Icono de la **categoría** "seguridad" de AWS, no un servicio | 🟡 El único válido: como marca de una leyenda, no como un recurso |

Dibujar los cuatro primeros sería afirmar que el proyecto usa servicios que no tiene (regla 6 de `CLAUDE.md`: "no inventes"). Además miden 78×78 y la guía fija 48×48. Podrían tener sentido más adelante en la página de **producción futura** (`notas-red-produccion.md`), como servicios que se añadirían.

**La mejora que sí propongo:** a la página «Reglas internas (SG)» le falta el **SG del CLB**. Hoy muestra solo los nodos, así que no se ve la pareja `clb_to_workers` → `worker_nodeport`, que es justo el punto más difícil de entender. Añadiría:

- la caja roja `SG · {env_prefix}-sg-clb` con su cabecera `Salida: solo → SG worker 30080 · 30443`;
- una flecha CLB → SG worker con `30080/tcp · HTTP` y `30443/tcp · HTTPS`;
- una pequeña leyenda con el icono de categoría que explique "flecha = regla de entrada del SG donde termina".
