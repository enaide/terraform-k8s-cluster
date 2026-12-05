# Nota: de la red del laboratorio a una red de producción

> **Para qué sirve esta nota:** dejar apuntado por qué el laboratorio usa una sola subred pública y qué habría que cambiar para simular un entorno de producción real cuando tenga más nivel.
>
> Escrita el 2026-11-30. Todo lo que dice del proyecto está comprobado en el código de esa fecha. Lo marcado con ⚠️ no está comprobado.

## 1. Cómo está montado hoy (laboratorio)

| Pieza | Valor | Dónde |
|---|---|---|
| Subredes | **Una sola**, pública | `aws_subnet.k8s-subnet` en `main.tf` |
| Zona | Una: `eu-south-2a` | `avail_zone` en `terraform.tfvars` |
| Rango de la VPC / subred | `10.0.0.0/16` / `10.0.1.0/24` | `terraform.tfvars` |
| Salida a Internet | Ruta `0.0.0.0/0` → Internet Gateway, asociada a la subred | `aws_route_table.k8s-rtb` y `aws_route_table_association` en `main.tf` |
| IP pública en los nodos | Sí, en los 3 | `associate_public_ip_address = true` en `instances.tf` |
| Acceso desde mi PC | SSH (22) y `kubectl` (6443) directos a la IP pública. Navegador por el Classic Load Balancer (80/443), que entrega en el NodePort 30080/30443 de los workers | `security_group_rules.tf` y `clb.tf` |
| Balanceador | Un Classic Load Balancer (CLB) público delante del Gateway (NGINX Gateway Fabric; hasta el 2026-12-05, ingress-nginx), en modo TCP (desde el 2026-12-04; validado en un despliegue real ese mismo día). No es NLB porque la cuenta, en plan Free, rechaza crearlo (`OperationNotPermitted`); el ALB sí se permite, pero exige dos subredes | `clb.tf` |
| NAT Gateway, endpoints de VPC | **No hay** | — |

**Por qué así:** coste y sencillez. Sin NAT Gateway no hay piezas que se paguen por hora aunque no se usen, y `terraform apply` → SSH → `kubectl` funciona sin intermediarios. El CLB sí se paga por hora (0,028 USD/h en `eu-south-2`), pero lo crea y lo borra Terraform. El riesgo se limita con los Security Groups (solo los puertos necesarios), la API de Kubernetes exige certificado y phpMyAdmin va por HTTPS y pide login.

**El punto débil:** esos puertos están abiertos a `0.0.0.0/0` (todo Internet). El propio código lo advierte en `security_group_rules.tf`: en un entorno permanente hay que restringirlos.

## 2. Cómo sería en producción

**La idea con una comparación:** hoy la urbanización tiene **una sola calle** con todas las casas y salida directa a la puerta principal. En producción hay **dos calles**:

- **Calle privada:** las casas (nodos). No tienen número visible desde fuera ni salida directa.
- **Calle pública:** solo la **recepción** (balanceador), que recibe a las visitas, y la **salida de servicio** (NAT Gateway), por donde las casas salen a comprar sin que nadie de fuera pueda entrar.

| | Laboratorio (hoy) | Producción típica |
|---|---|---|
| Nodos | Subred **pública** con IP pública | Subred **privada**, sin IP pública |
| Salida a Internet de los nodos | Directa por el Internet Gateway | Por un **NAT Gateway** situado en una subred pública |
| Acceso a S3 y SSM | Por Internet | Por **endpoints de VPC**, sin salir de la red de AWS |
| Mi acceso a los nodos | SSH directo a la IP pública | **SSM Session Manager** (los roles ya tienen `AmazonSSMManagedInstanceCore`), VPN o bastión |
| `kubectl` | Puerto 6443 abierto a todo Internet | API privada, accesible por VPN/bastión, o restringida a mi IP (`/32`) |
| Acceso a la aplicación web | Classic Load Balancer público → NodePort 30080 de los workers (en subred pública) | **Balanceador** (ALB/NLB) en la subred pública → nodos privados |
| Zonas de disponibilidad | 1 | 2 o 3 (una subred privada y una pública por zona) |
| Control-plane | 1, Spot | 3 (alta disponibilidad), On-Demand |

## 3. Qué habría que cambiar en Terraform

Lista orientativa, de lo más sencillo a lo más complejo:

1. **Restringir los puertos a mi IP** (`/32`) en lugar de `0.0.0.0/0`. Es el cambio más barato y el que más reduce el riesgo.
2. **Entrar por SSM Session Manager** en vez de SSH. Los roles IAM ya tienen la política necesaria. Permite cerrar el puerto 22.
3. **Añadir subredes privadas** (`aws_subnet`) y mover los nodos a ellas: `associate_public_ip_address = false`.
4. **Añadir un NAT Gateway** (`aws_nat_gateway` + `aws_eip`) en la subred pública, y una tabla de rutas privada con `0.0.0.0/0` → NAT Gateway.
5. **Añadir endpoints de VPC** (`aws_vpc_endpoint`) para S3 (tipo *Gateway*) y para SSM (tipo *Interface*), para que los nodos no salgan a Internet para eso.
6. **Exponer la web con un balanceador** (`aws_lb` para ALB/NLB; el Classic del laboratorio usa `aws_elb`), o con el *cloud provider* de AWS para Kubernetes, que permite Services de tipo `LoadBalancer`. ✅ Hecho en parte: `clb.tf` crea un Classic Load Balancer con Terraform delante del NodePort del Gateway. Falta que los nodos estén en subred privada (pasos 3-4). En producción, Classic no: AWS lo llama *"previous generation"* y pide migrar a uno actual. Lo normal es un **ALB** para webs y APIs HTTP/HTTPS (dos subredes en zonas distintas, como mínimo) o un **NLB** para TCP/UDP, IP fija o mucho rendimiento, con una cuenta en plan de pago.
7. **Repartir en 2 o 3 zonas** y pasar a 3 control-planes.

## 4. Antes de hacerlo: coste

- ⚠️ El **NAT Gateway** se paga por hora **y** por cada GB que pasa por él, aunque el clúster esté parado. En un laboratorio que se crea y se destruye es fácil olvidarlo. Consultar el precio actual en `eu-south-2` antes de empezar.
- ⚠️ El **balanceador** y los **endpoints de VPC de tipo Interface** también se pagan por hora.
- Los endpoints de VPC de tipo **Gateway** (S3) no tienen coste por hora (⚠️ comprobar).
- Mantener la disciplina del proyecto: **todo lo que se cree debe destruirse** con `scripts/destroy.sh`, que ejecuta `scripts/k8s-teardown.sh` (lo que crea Kubernetes), `terraform destroy` y un barrido final.

## 5. Relacionado

- Diagrama actual: [`arquitectura-infraestructura.drawio`](arquitectura-infraestructura.drawio), página «Infraestructura y red».
- Limitaciones conocidas del proyecto: sección *Limitaciones conocidas y próximos pasos* del `README.md`.
