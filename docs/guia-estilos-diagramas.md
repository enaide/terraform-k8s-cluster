# Guía de estilos para diagramas draw.io

> **Estado:** oficial. Aprobada el 2026-11-30 con el primer diagrama generado según estas reglas: [`arquitectura-infraestructura.drawio`](arquitectura-infraestructura.drawio), que sirve de **diagrama de referencia**.
>
> **Fuentes de verdad:**
> 1. [`paleta-estilos.drawio`](paleta-estilos.drawio) (en `docs/`) es la **paleta de iconos**: un lienzo con un icono de muestra por familia. No es un diagrama de la arquitectura.
> 2. Esta guía documenta la paleta y añade las reglas que la paleta no cubre: grupos, flechas, cajas y etiquetas.
>
> Si cambia la paleta o se aprueba una regla nueva, actualiza esta guía en el mismo cambio.

## Para qué sirve

Que todos los diagramas del proyecto se vean iguales: mismos iconos, colores, tamaños, flechas y posición del texto. Para crear un diagrama nuevo se copia el estilo de la sección que corresponda y solo se cambia el icono concreto.

## 1. Reglas comunes (todas las formas)

| Propiedad | Valor | Qué significa |
|---|---|---|
| `sketch=0` | Aspecto limpio | Nada de trazo "dibujado a mano" |
| `aspect=fixed` | Proporción fija | El icono no se deforma al redimensionar |
| `verticalLabelPosition=bottom;verticalAlign=top;` | Texto debajo | La etiqueta va bajo el icono (excepción en la sección 6) |
| `labelPerimeter=1` | Texto fuera del icono | La etiqueta no se superpone al dibujo |
| `html=1;dashed=0` | — | Texto HTML (permite `<br>` y `<b>`), línea continua |
| Tamaño | 48×48 (AWS) y 50×48 (Kubernetes) | Todos los iconos a la misma escala. Excepción: el icono que marca un Security Group va a 24×24 (sección 4) |
| Lienzo | Cuadrícula de 10 px | Alinear siempre a la cuadrícula |
| Texto | 12 px, color `#232F3E` | Las etiquetas de flecha van a 11 px |

## 2. Iconos de servicios de AWS (`mxgraph.aws4`)

**Muestra en la paleta:** AWS Lambda, 48×48.

```text
sketch=0;outlineConnect=0;fontColor=#232F3E;gradientColor=none;fillColor=#ED7100;strokeColor=none;dashed=0;verticalLabelPosition=bottom;verticalAlign=top;align=center;html=1;fontSize=12;fontStyle=0;aspect=fixed;pointerEvents=1;shape=mxgraph.aws4.lambda_function;labelPerimeter=1;
```

Relleno plano, sin borde ni degradado. **Para otro servicio**, cambia solo `shape=` y `fillColor=`.

### Colores por categoría

El naranja de Compute viene de la paleta. El resto son los colores oficiales de AWS por categoría, aprobados en el diagrama de referencia.

| Categoría | `fillColor` | Ejemplos usados (`shape=`) |
|---|---|---|
| Compute | `#ED7100` | `mxgraph.aws4.lambda_function`, `mxgraph.aws4.instance2` (EC2 genérica), `mxgraph.aws4.spot_instance` (EC2 **Spot**: usar este si la instancia es Spot, como los nodos del proyecto). `resourceIcon;resIcon=mxgraph.aws4.ec2` es el **servicio** EC2, no una máquina: no usarlo para instancias |
| Storage | `#7AA116` | `mxgraph.aws4.bucket` (S3), `mxgraph.aws4.volume` (EBS) |
| Networking | `#8C4FFF` | `mxgraph.aws4.internet_gateway`, `mxgraph.aws4.classic_load_balancer` (Classic LB; comprobado en un render el 2026-12-04). El balanceador va dentro de la caja roja de su propio SG, con el texto a la derecha (sección 6) |
| Management & Governance | `#E7157B` | `mxgraph.aws4.parameter_store` (SSM) |
| Security, Identity | `#DD344C` | `mxgraph.aws4.role` (IAM). `resourceIcon;resIcon=mxgraph.aws4.security_identity_and_compliance` es el icono de la **categoría**, no un servicio: solo como marca de Security Group (sección 4) |
| General (usuario, equipo local) | `#232F3E` | `mxgraph.aws4.client` |

## 3. Iconos de Kubernetes (`mxgraph.kubernetes.icon2`)

**Muestra en la paleta:** Node, 50×48.

```text
aspect=fixed;sketch=0;html=1;dashed=0;whitespace=wrap;verticalLabelPosition=bottom;verticalAlign=top;fillColor=#2875E2;strokeColor=#ffffff;points=[[0.005,0.63,0],[0.1,0.2,0],[0.9,0.2,0],[0.5,0,0],[0.995,0.63,0],[0.72,0.99,0],[0.5,1,0],[0.28,0.99,0]];shape=mxgraph.kubernetes.icon2;kubernetesLabel=1;prIcon=node;labelPerimeter=1;
```

Azul `#2875E2` con borde blanco. Los `points=[…]` son los puntos de conexión del heptágono. **Para otro objeto**, cambia solo `prIcon=`.

Valores de `prIcon` **comprobados en un render** (2026-11-30):

| Funcionan | `node`, `pod`, `svc`, `ing`, `pvc`, `pv`, `sc`, `ns`, `deploy`, `sts`, `ds`, `rs`, `secret`, `cm`, `sa`, `ep`, `etcd`, `api`, `c_role`, `group`, `user`; y desde el 2026-12-05 `crd`, `netpol`, `job`, `crb` |
|---|---|
| **No existen** (salen vacíos) | `master`, `k8s`, `kubernetes`, `gw`, `route` (comprobado el 2026-12-05) |

**Recursos de Gateway API** (`Gateway`, `HTTPRoute`): no tienen icono propio. Se usa `prIcon=crd` (una pieza de puzle, el icono genérico de los recursos que añade un CRD) y el tipo va en el nivel 1 de la etiqueta (`GATEWAY`, `HTTPROUTE`). Aprobado en el diagrama de referencia el 2026-12-05.

**Logo de Kubernetes** (para el clúster), comprobado: `image;sketch=0;aspect=fixed;html=1;points=[];image=img/lib/mscae/Kubernetes.svg;`

### Cabecera con icono en los grupos
Cada grupo de Kubernetes lleva su icono **arriba a la izquierda**, como los grupos de AWS:

| Grupo | Icono de cabecera |
|---|---|
| Clúster | Logo de Kubernetes, 28×28 |
| Namespace | `prIcon=ns`, 26×25 |
| Deployment | `prIcon=deploy`, 26×25 |
| StatefulSet | `prIcon=sts`, 26×25 |

- El icono va en `(x del grupo + 9, y del grupo + 6)`, sin etiqueta (`kubernetesLabel=0`).
- El grupo lleva `spacingLeft=40;spacingTop=7;` para que el título empiece después del icono.
- El texto del icono pequeño (`deploy`, `ns`…) ya dice qué es; el título dice **cuál**: `Deployment<br>phpmyadmin`.

### Nivel de detalle (página «Laboratorio Kubernetes»)
- **Cargas de trabajo como grupo** (Deployment, StatefulSet) con sus pods dentro, cuando están en el camino de la petición.
- **Cargas de trabajo como icono suelto** (`deploy`, `ds`) cuando solo prestan un servicio de fondo: EBS CSI driver y los controladores (`ngf-nginx-gateway-fabric`, `mariadb-operator`), que crean o configuran otras cargas (flecha discontinua `crea y configura`, `crea y vigila`).
- **Cadena de almacenamiento completa:** pod → PVC → PV → disco EBS. Los PV y la StorageClass no tienen namespace: van dentro del clúster pero fuera de los namespaces.
- **Secrets** en discontinua hacia quien los usa, con la clave en la etiqueta (`clave password`, `tls.crt · tls.key`). Nunca el valor.

### Grupos de Kubernetes

| Grupo | Borde | Relleno | Texto | Cuándo |
|---|---|---|---|---|
| Clúster | `#2875E2` continuo, 1.5 px | ninguno | `#2875E2`, negrita | Contiene todo lo que vive dentro de Kubernetes |
| Namespace | `#2875E2` discontinuo, 1 px | ninguno | `#2875E2`, `namespace: <nombre>` | Un grupo por namespace. Lo que no tiene namespace (StorageClass) va fuera de ellos, dentro del clúster |
| Conjunto de pods (StatefulSet, Deployment) | `#232F3E` discontinuo | `#FFFFFF` | `#232F3E`, título arriba | Agrupa las réplicas y sus PVC |
| Recursos de AWS creados desde Kubernetes (discos EBS) | `#7AA116` discontinuo | ninguno | `#248814` | Fuera del clúster, dentro de la nube AWS |

```text
Clúster:   rounded=1;arcSize=2;whiteSpace=wrap;html=1;sketch=0;fillColor=none;strokeColor=#2875E2;strokeWidth=1.5;dashed=0;verticalAlign=top;align=left;spacingLeft=40;spacingTop=7;fontColor=#2875E2;fontSize=12;fontStyle=1;
Namespace: rounded=1;arcSize=3;whiteSpace=wrap;html=1;sketch=0;fillColor=none;strokeColor=#2875E2;strokeWidth=1;dashed=1;verticalAlign=top;align=left;spacingLeft=40;spacingTop=7;fontColor=#2875E2;fontSize=12;
```

### Notas al pie
Avisos (versiones retiradas, imágenes sin parches) y fuentes van en un texto suelto **debajo de la nube AWS**, 11 px, empezando por ⚠️: `text;html=1;align=left;verticalAlign=top;whiteSpace=wrap;fontSize=11;fontColor=#232F3E;`

### Un diagrama por capa
Cada página del `.drawio` cuenta **una capa**: «Infraestructura y red» (lo que crea Terraform), «Laboratorio Kubernetes» (lo que se instala con Helm) y «Reglas internas (SG)» (qué puertos se abren entre nodos). No se mezclan pods dentro de las cajas de EC2. La nota al pie de cada página remite a las demás.

## 4. Grupos (cajas que contienen otras)

Estilo estándar de AWS en draw.io: borde fino, título arriba a la izquierda con icono y sin relleno, salvo la subred.

| Grupo | `grIcon` | Borde | Relleno | Texto |
|---|---|---|---|---|
| Nube AWS (la cuenta) | `mxgraph.aws4.group_aws_cloud_alt` | `#232F3E` | ninguno | `#232F3E` |
| Región | `mxgraph.aws4.group_region` + `dashed=1` | `#00A4A6` | ninguno | `#147EBA` |
| VPC | `mxgraph.aws4.group_vpc2` | `#8C4FFF` | ninguno | `#8C4FFF` |
| Subred pública | `mxgraph.aws4.group_security_group` + `grStroke=0` | `#7AA116` | `#F2F6E8` | `#248814` |
| Security Group | **ninguno** (caja simple con icono de categoría, ver abajo) | `#DD3522`, continua | `#FCEDEC` (rojo suave) | `#DD3522` |

**Cabecera de la subred en columna:** una línea por dato (nombre, CIDR, zona, `ruta 0.0.0.0/0 → IGW`, `NACL: permite todo`), para que sea **estrecha** y deje paso a las flechas que bajan hacia los nodos. La ruta y la NACL son reglas de la subred: van en su cabecera, no como etiqueta de flecha.

**Etiquetas con datos reales:** la nube lleva la cuenta (`AWS Cloud · profile dev`) y la región su código (`Región eu-south-2`). La VPC y las subredes siguen la idea de la sección 5b: primera línea `Tipo · nombre real` (el tag `Name` de Terraform, por ejemplo `VPC · {env_prefix}-vpc`) y debajo, en gris de 11 px (`<font style="font-size:11px" color="#5A6B7B">`), el **rango CIDR real** (de `terraform.tfvars`, no el nombre de la variable), la zona y la NACL que se aplica (`10.0.1.0/24 · zona eu-south-2a` / `NACL por defecto: permite todo`). La NACL se indica como texto aunque no se dibuje, para que se vea qué vigila la "calle". Si una flecha cruza la etiqueta de un grupo, se parte en dos líneas con `<br>` antes que mover la flecha.

Base común (cambia `grIcon`, `strokeColor`, `fillColor` y `fontColor` según la tabla):

```text
outlineConnect=0;gradientColor=none;html=1;whiteSpace=wrap;fontSize=12;fontStyle=0;container=0;pointerEvents=0;collapsible=0;recursiveResize=0;shape=mxgraph.aws4.group;grIcon=mxgraph.aws4.group_vpc2;strokeColor=#8C4FFF;fillColor=none;verticalAlign=top;align=left;spacingLeft=30;fontColor=#8C4FFF;dashed=0;sketch=0;
```

### Security Group: caja roja con el icono de la categoría

En el estilo AWS **no existe icono de Security Group** (comprobado en `Sidebar-AWS4.js` de draw.io): es un **filtro que envuelve** las instancias, como la valla de una parcela. Se dibuja como una caja roja alrededor de las instancias a las que se aplica. Si varias comparten SG (por ejemplo, los workers), van **todas dentro de la misma caja**.

```text
fillColor=#FCEDEC;strokeColor=#DD3522;dashed=0;fontStyle=0;fontColor=#DD3522;fontSize=12;html=1;whiteSpace=nowrap;align=left;spacingLeft=30;container=0;verticalAlign=top;spacingTop=2;
```

**Icono de marca** (excepción aprobada por el usuario el 2026-12-06): la caja lleva el icono de la categoría *Security, Identity & Compliance* de la paleta, como los grupos de AWS llevan el suyo. Lo que representa el SG sigue siendo la caja; el icono solo la marca, y la leyenda de la página «Reglas internas (SG)» lo explica.

```text
sketch=0;outlineConnect=0;fontColor=#232F3E;fillColor=#DD344C;strokeColor=#ffffff;dashed=0;verticalLabelPosition=bottom;verticalAlign=top;align=center;html=1;fontSize=12;fontStyle=0;aspect=fixed;shape=mxgraph.aws4.resourceIcon;resIcon=mxgraph.aws4.security_identity_and_compliance;labelPerimeter=1;
```

- **24×24, pegado a la esquina de la cabecera:** arriba a la izquierda `(x, y)` del SG; si la cabecera va abajo, abajo a la izquierda `(x, y + alto − 24)`. Sin etiqueta. La caja lleva `spacingLeft=30` para que el texto empiece después del icono.
- **En el XML, justo después de la caja**, para quedar encima de ella.
- **Solo este icono rojo está en la paleta.** Los de servicios de seguridad (AWS Shield, GuardDuty, Network Firewall y Firewall Manager) se quitaron el 2026-12-06: el proyecto no usa esos servicios. Si un diagrama futuro los necesita (por ejemplo, producción), se añaden a la paleta y se documentan aquí.

- **Texto** (2 líneas): `SG · <nombre real>` (el `name` de Terraform; el rojo ya dice qué es) / en gris, los puertos abiertos a Internet (`Internet: 22 · 6443`). Las reglas internas entre nodos (kubelet, Calico, etcd…) **no se dibujan en esta página**: saturarían el diagrama. Van en su propia página (sección 4b).
- **El tráfico de entrada termina en el borde de la caja SG**, no en el nodo ni en la subred. Así se ve que el SG está en medio del camino y decide qué pasa (como en los diagramas de VPC de la documentación de AWS: Internet gateway → NACL → Security group → instancia).
- **Línea continua y fondo rojo suave** (aprobado el 2026-11-30, variante C). La línea discontinua queda reservada para las cajas de nodo y las flechas de permiso: cada estilo de línea significa una sola cosa. El fondo hace que la zona filtrada se vea de un vistazo, y las cajas de nodo blancas destacan dentro.
- **Margen:** unos 15 px alrededor de las cajas de nodo, más el espacio de la cabecera.
- **Cabecera abajo** (`verticalAlign=bottom;spacingBottom=4;`) cuando varias flechas salen por arriba de los nodos y cruzarían el texto. Ejemplo: el SG worker del diagrama de referencia.
- **Dibujo:** la caja va en el XML **antes** que los nodos, para quedar detrás. Las flechas cruzan su borde sin problema: ese cruce es justo el tráfico que el SG filtra.
- **No usar el icono de AWS Shield** (`resIcon=mxgraph.aws4.shield`): es el servicio contra ataques DDoS, no un Security Group. El escudo que marca el SG es el de la categoría (arriba), que no representa ningún servicio.

### Internet Gateway en el borde de la VPC

El Internet Gateway es la **puerta** de la VPC: se dibuja **centrado sobre el borde superior** de la VPC, no dentro. Su etiqueta, a la derecha, lleva `labelBackgroundColor=#FFFFFF` para que el borde no tache el texto. Para que quepa entre la región y la subred, el borde superior de la VPC baja unos 40 px respecto al de la región.

**Anidamiento:** Nube AWS ⊃ Región ⊃ VPC ⊃ Subred ⊃ Security Group ⊃ nodos.

- **Servicios regionales** (S3, SSM, EBS): dentro de la **región**, pero fuera de la VPC, a los lados.
- **Servicios globales** (IAM): dentro de la **nube AWS**, pero **fuera de la región**, porque no pertenecen a ninguna. En el diagrama de referencia, los roles IAM ocupan una franja a la derecha, entre el borde de la región y el de la nube.
- **Lo que no está en AWS** (tu PC): fuera de la nube. Las flechas que cruzan el borde de la nube son justo las que van de tu casa a AWS.

## 4b. Página «Reglas internas (SG)»

Muestra qué puertos se abren **entre nodos** y **del CLB a los workers**. Aprobada el 2026-12-01; el SG del CLB y la leyenda se añadieron el 2026-12-06.

- **Misma colocación que la página 1:** el control-plane arriba y los workers abajo, uno al lado del otro, cada uno dentro de la caja roja de su SG. Solo aparecen la nube, la región, la VPC, la subred, los SG y los nodos. No aparecen IGW, S3, SSM ni IAM.
- **Una flecha por dirección**, no una por regla: `workers → control-plane`, `control-plane → workers`, `worker ↔ worker` y `control-plane ↔ control-plane`.
- **Entre SG distintos, la flecha va de caja SG a caja SG.** Así se ve que vale para cualquier nodo del grupo. Llega al tramo del borde que no tiene ningún nodo delante (en el grupo de workers, encima del hueco entre los dos), para que no parezca que va a un nodo concreto.
- **Dentro del mismo SG, la flecha va de nodo a nodo y tiene dos puntas** (`startArrow=block;startFill=1;`), porque la regla vale en los dos sentidos.
- **Etiqueta = lista de puertos.** Es la excepción a la regla de la sección 5: en esta página las flechas *son* las reglas. Primera línea en negrita con la dirección y después una línea por puerto: `<b>6443/tcp</b> · API Server`. Todo va en un `<div style="text-align:left">`. Si dos flechas van juntas, su etiqueta se aparta a un lado con `<mxPoint x="±85" y="0" as="offset"/>`.
- **La cabecera del SG** dice la regla de salida (`Salida: todo → 0.0.0.0/0`, o `Salida: solo → SG worker 30080 · 30443` en el CLB) en vez de los puertos de Internet, que ya están en la página 1.
- **SG del CLB** a la izquierda, por encima de los workers, con el icono del Classic LB dentro. Su flecha baja hasta el borde del SG worker por un tramo sin nodos delante (el SG worker es más ancho por la izquierda y lleva la cabecera abajo para dejar paso). Esa flecha son **dos reglas**: la salida del SG del CLB (`clb_to_workers`) y la entrada del SG worker (`worker_nodeport`).
- **Leyenda** (caja blanca con borde `#232F3E`, título `Leyenda` en negrita) en el hueco libre de la derecha: una miniatura del SG con su icono y una muestra de cada flecha (entrada, dos sentidos, gris). Las flechas de muestra se enganchan a dos puntos invisibles (`text;strokeColor=none;fillColor=none;`, 1×1) para cumplir la comprobación de la sección 8.

### Elementos que hoy no existen o no se usan (gris)

Una regla que existe en el código pero que hoy no usa nadie (por ejemplo, las de control-plane ↔ control-plane, pensadas para alta disponibilidad) se dibuja contra un **nodo fantasma**:

```text
Caja:    rounded=1;arcSize=6;whiteSpace=wrap;html=1;sketch=0;fillColor=#FFFFFF;strokeColor=#A0AAB4;dashed=1;verticalAlign=middle;fontColor=#5A6B7B;fontSize=12;
Flecha:  estilo base + strokeColor=#A0AAB4;fontColor=#5A6B7B;
```

- La caja va sin iconos. Lleva el tipo en gris `#A0AAB4`, el nombre (`otro control-plane`) y, en gris, por qué no existe (`solo con HA · hoy no existe`).
- La etiqueta de la flecha va en `#5A6B7B`.
- El gris significa siempre "existe en el código pero hoy no se usa". No se usa para nada más.

## 5. Caja de nodo (una máquina con varios papeles)

Cuando un mismo elemento es a la vez recurso de AWS y objeto de Kubernetes (por ejemplo, una EC2 que es nodo del clúster), se dibuja una caja con **los dos iconos dentro, uno al lado del otro**, sin etiqueta propia. El texto va en la caja.

```text
rounded=1;arcSize=6;whiteSpace=wrap;html=1;sketch=0;fillColor=#FFFFFF;strokeColor=#232F3E;dashed=1;verticalAlign=bottom;spacingBottom=24;fontColor=#232F3E;fontSize=12;
```

| Rasgo | Valor |
|---|---|
| Tamaño | 220×140 |
| Iconos | Arriba, centrados, 20 px desde el borde superior y unos 30 px de separación entre ellos |
| Texto | Abajo, solo tipo y nombre (sección 5b): `EC2 SPOT` en naranja Compute `#ED7100` y el nombre en negrita. Con 2 líneas se usa `spacingBottom=24` para que el texto no quede lejos de los iconos |
| Puertos | **No** van en la caja de nodo: van en la cabecera de la caja roja de su Security Group, porque es el SG quien los filtra. La flecha que llega desde fuera lleva solo **para qué** se usa (`SSH · kubectl · navegador`), nunca la lista de puertos: el Internet Gateway no filtra puertos |
| Flechas | Se conectan a la **caja**, no a los iconos |

## 5b. Etiquetas jerárquicas (todas las etiquetas de icono)

**Toda etiqueta de icono** (y el texto de la caja de nodo) se ordena en **3 niveles**, de lo general a lo concreto. Aprobado el 2026-11-30 y aplicado a las dos páginas del diagrama de referencia.

| Nivel | Qué dice | Formato |
|---|---|---|
| 1 · Tipo | Qué clase de recurso es, en mayúsculas (`ROL IAM`, `BUCKET S3`, `SERVICE`, `POD`, `EC2 SPOT`) | `<font style="font-size:10px;letter-spacing:1px" color="COLOR">`, con el **mismo color que el icono** (tabla de la sección 2; Kubernetes `#2875E2`) |
| 2 · Nombre | Cuál es en concreto: el nombre real del recurso (`control-plane`, `mariadb-0`, `{env_prefix}-igw`) | `<br><b>nombre</b>`, 12 px, color normal |
| 3 · Detalle | Datos extra (opcional) | 11 px, gris `#5A6B7B` |

Cómo se escribe el nivel 3:

- **Un solo dato** → una línea centrada: `<br><font style="font-size:11px" color="#5A6B7B">dato</font>`.
- **Dos o más datos** → un bloque alineado a la izquierda, una línea por dato: `<div style="text-align:left;font-size:11px;color:#5A6B7B;margin-top:4px">…</div>`. Si se pueden agrupar por servicio, se escribe `<b>Servicio</b> · qué hace`.
- Si un grupo tiene varios elementos (por ejemplo, varias políticas), el grupo va en su propia línea y cada elemento debajo con sangría: `&nbsp;&nbsp;· elemento`.
- Las rutas o jerarquías reales (por ejemplo, los parámetros de SSM) se dibujan como árbol dentro del bloque: raíz en negrita y ramas con `&nbsp;├─` y `&nbsp;└─`.

Reglas de espacio:

- El nivel 1 debe ser **corto**: el subtipo va al nivel 3, no al 1 (`SERVICE` + `NodePort 30080 · 30443`, no `SERVICE · NODEPORT`). Un nivel 1 largo choca con las cajas vecinas.
- Si el nombre no se conoce hasta que se crea (por ejemplo, un PV dinámico), se pone su patrón (`pvc-‹uid›`) y el detalle explica de dónde sale (`creado al vuelo`).
- Si la etiqueta de 3 niveles choca con algo de debajo, primero se aplica la excepción "texto a la derecha" (sección 6). Si no basta, se mueve el icono o se estrecha la caja vecina.
- No se añaden datos nuevos: solo se reordenan los que ya están comprobados en el código.
- **No se aplica** a los títulos de grupo (VPC, subred, namespace, Deployment, StatefulSet…). Esos siguen el formato de la sección 3 («Cabecera con icono») y de la sección 4.

## 6. Etiquetas de icono: excepción "texto a la derecha"

Por defecto el texto va debajo del icono. **Va a la derecha** cuando una flecha sale o entra por debajo del icono y atravesaría el texto (por ejemplo, la máquina local y el Internet Gateway del diagrama de referencia). Sustituye la parte de posición del estilo por:

```text
verticalLabelPosition=middle;labelPosition=right;verticalAlign=middle;align=left;spacingLeft=6;
```

## 7. Flechas

Base para todas:

```text
edgeStyle=orthogonalEdgeStyle;rounded=1;html=1;strokeColor=#232F3E;strokeWidth=1.5;endArrow=block;endFill=1;fontSize=11;fontColor=#232F3E;labelBackgroundColor=#FFFFFF;jumpStyle=arc;jumpSize=8;
```

| Tipo | Cómo | Cuándo |
|---|---|---|
| **Continua** | estilo base | Flujo real de datos o de red: descargas, llamadas a la API, `kubeadm join`, publicar o leer en SSM |
| **Discontinua** | base + `dashed=1;` | Relación de servicio o de permisos, no tráfico directo: perfil de instancia → IAM, worker → EBS ("crea / adjunta") |

Reglas de trazado:

- **Ángulos rectos con esquinas redondeadas** (`orthogonalEdgeStyle` + `rounded=1`). Nada de diagonales.
- **Primero evitar cruces, después saltar.** Antes de aceptar un cruce, se mueven los iconos o se cambia el lado por el que sale o entra la flecha hasta que no se crucen. Ejemplo aprobado (2026-11-30): en el diagrama de referencia, mover el S3 de estado remoto y hacer que las dos flechas de la máquina local entren a sus buckets por arriba eliminó un cruce y dos líneas paralelas pegadas.
- **Tráfico de entrada → caja del Security Group.** Desde el Internet Gateway sale **un tronco** que se reparte en una rama por SG; cada rama dice **para qué** es ese tráfico (`SSH · kubectl`, `SSH · navegador`), nunca los puertos (van en la cabecera del SG). Las flechas de salida (a S3, SSM…) no se conectan al SG: cruzan su borde y basta.
- **Conectar al grupo lo que sirve a todo el grupo.** Un recurso que da servicio a toda una red (Internet Gateway, tabla de rutas, NAT) se conecta al **borde del grupo** (subred, VPC), no a cada icono de dentro. Es más fiel a AWS (la ruta se asocia a la subred) y evita "vallas" de flechas que obligan a saltar a todo lo demás. Historia del diagrama de referencia (2026-11-30): primero, sustituir "Internet Gateway → cada nodo" por una sola flecha "Internet Gateway → subred" bajó de 7 saltos a 3. Después, al dibujar los Security Groups, el destino pasó a ser **cada caja SG** (también un grupo): sigue habiendo una flecha por grupo y no una por nodo, y ahora se ve que el tráfico atraviesa el filtro. La ruta `0.0.0.0/0` pasó a la cabecera de la subred.
- **Cruces con salto** (`jumpStyle=arc`), solo cuando el cruce no se puede evitar: una flecha "salta" sobre la otra. El estilo base ya lo incluye.
- **Sin líneas paralelas pegadas:** dos flechas distintas no deben ir juntas a menos de 20 px durante un tramo largo, porque parecen una sola. Si comparten destino, se usa un tronco compartido (siguiente regla).
- **Troncos compartidos:** si varias flechas van al mismo destino, comparten el último tramo y **la etiqueta se escribe una sola vez** (por ejemplo, las tres flechas "user_data: descarga").
- **Puntos de salida y entrada fijos** (`exitX/exitY`, `entryX/entryY`) y codos con `<Array as="points">`, para que draw.io no reordene el trazado.
- Las etiquetas llevan fondo blanco para que se lean encima de las líneas.

## 8. Cómo comprobar un diagrama

Exportar a PNG con draw.io de escritorio (Flatpak) y revisar la imagen:

```bash
flatpak run com.jgraph.drawio.desktop -x -f png -s 1 -b 10 -o /ruta/salida.png docs/<diagrama>.drawio
# Otra página: -p con índice empezando en 1 (comprobado: -p 2 exporta la segunda página)
flatpak run com.jgraph.drawio.desktop -x -f png -p 2 -s 1 -b 10 -o /ruta/salida.png docs/<diagrama>.drawio
```

> La versión Flatpak no puede escribir en `/tmp`: exporta dentro del proyecto y mueve la imagen después.
>
> Al generar el XML con un script, los textos se escriben con `<br>` tal cual: la librería ya lo escapa. Si se escribe `&lt;br&gt;`, queda escapado dos veces y draw.io muestra el texto `<br>`.

Comprobar:

- Que todos los iconos se dibujan. Un nombre de `shape` incorrecto aparece como un rectángulo vacío.
- Que ninguna flecha atraviesa un texto y que las etiquetas se leen.
- Que no queda ningún cruce que se pueda evitar moviendo iconos (sección 7).
- Que todas las flechas están enganchadas: cada `edge="1"` tiene `source=` y `target=`. Una flecha soltada cerca de un icono, pero no encima, se queda sin `target` y no sigue al icono si se mueve.

```bash
grep 'edge="1"' docs/<diagrama>.drawio | grep -v 'target=' # no debe mostrar nada
```

## 9. Lo que todavía no está definido

- Iconos de herramientas externas: Terraform, Helm, MariaDB, NGINX, Calico.
- Estilo para diagramas de proceso o secuencia (pasos, decisiones), como "Arranque de un nodo".
- Nombres de `prIcon` de Kubernetes que no están en la tabla de la sección 3.

**Para ampliar la guía:** añade una muestra al `.drawio` de la paleta (o apruébala en un diagrama) y documéntala aquí.
