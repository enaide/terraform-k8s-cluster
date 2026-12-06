# ══════════════════════════════════════════════════════════════════════════════
# REGLAS DE EGRESS (Tráfico Saliente)
# ══════════════════════════════════════════════════════════════════════════════

resource "aws_vpc_security_group_egress_rule" "cp_outbound" {
  security_group_id = aws_security_group.k8s-sg-control-plane.id
  description       = "Salida total para descarga de imagenes, actualizaciones y llamadas a API de AWS"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "worker_outbound" {
  security_group_id = aws_security_group.k8s-sg-worker.id
  description       = "Salida total para pull de imagenes de contenedor y telemetria"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

# ══════════════════════════════════════════════════════════════════════════════
# CÓMO LEER UNA REGLA DE ENTRADA (ingress)
#   security_group_id                    → DESTINO: el SG que recibe la llamada
#   referenced_security_group_id / cidr  → ORIGEN: quién puede llamar
#                                          (un SG solo vale por IP privada)
#   La respuesta vuelve sola (los SG son stateful): basta la regla de quien inicia.
# En una regla de salida (egress), referenced_security_group_id / cidr = DESTINO.
# ══════════════════════════════════════════════════════════════════════════════

# ══════════════════════════════════════════════════════════════════════════════
# CONTROL PLANE - REGLAS DE ENTRADA (INGRESS)
# ══════════════════════════════════════════════════════════════════════════════

resource "aws_vpc_security_group_ingress_rule" "cp_ssh" {
  security_group_id = aws_security_group.k8s-sg-control-plane.id
  description       = "SSH acceso externo"
  from_port         = 22
  to_port           = 22
  ip_protocol       = "tcp"
  cidr_ipv4         = "0.0.0.0/0"
  tags              = { Name = "${var.env_prefix}-cp-ssh" }
}


# Acceso al API Server desde fuera (kubectl desde el PC). Ver la nota de abajo.
resource "aws_vpc_security_group_ingress_rule" "cp_k8s_api" {
  security_group_id = aws_security_group.k8s-sg-control-plane.id
  description       = "Kubernetes API Server - acceso externo (kubectl desde el PC)"
  from_port         = 6443
  to_port           = 6443
  ip_protocol       = "tcp"
  # Abierto a propósito: laboratorio con nodos temporales y acceso desde una
  # conexión doméstica con IP dinámica. La API exige certificado de cliente.
  # En un entorno permanente, restringir a la IP/VPN de administración (/32).
  cidr_ipv4 = "0.0.0.0/0"
  tags      = { Name = "${var.env_prefix}-cp-k8s-api" }
}

# Permitir que los Workers llamen al API Server
resource "aws_vpc_security_group_ingress_rule" "cp_k8s_api_from_workers" {
  security_group_id            = aws_security_group.k8s-sg-control-plane.id
  description                  = "Kubernetes API Server - trafico desde Workers"
  from_port                    = 6443
  to_port                      = 6443
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.k8s-sg-worker.id
  tags                         = { Name = "${var.env_prefix}-cp-k8s-api-workers" }
}

# Kubelet API en Control Plane (requerido para kubectl logs/exec y metrics-server desde el API Server)
resource "aws_vpc_security_group_ingress_rule" "cp_kubelet" {
  security_group_id            = aws_security_group.k8s-sg-control-plane.id
  description                  = "Kubelet API - trafico inter-nodo"
  from_port                    = 10250
  to_port                      = 10250
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.k8s-sg-control-plane.id
  tags                         = { Name = "${var.env_prefix}-cp-kubelet" }
}

# etcd (Tráfico interno estrictamente entre nodos del Control Plane)
resource "aws_vpc_security_group_ingress_rule" "cp_etcd" {
  security_group_id            = aws_security_group.k8s-sg-control-plane.id
  description                  = "etcd server client API - solo entre nodos Control Plane"
  from_port                    = 2379
  to_port                      = 2380
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.k8s-sg-control-plane.id
  tags                         = { Name = "${var.env_prefix}-cp-etcd" }
}

# ══════════════════════════════════════════════════════════════════════════════
# WORKER NODES - REGLAS DE ENTRADA (INGRESS)
# ══════════════════════════════════════════════════════════════════════════════

resource "aws_vpc_security_group_ingress_rule" "worker_ssh" {
  security_group_id = aws_security_group.k8s-sg-worker.id
  description       = "SSH acceso externo"
  from_port         = 22
  to_port           = 22
  ip_protocol       = "tcp"
  cidr_ipv4         = "0.0.0.0/0"
  tags              = { Name = "${var.env_prefix}-worker-ssh" }
}

# NodePort del Gateway (30080/30443): SOLO desde el CLB (clb.tf).
# Ya no se abre el rango 30000-32767 a internet: nadie puede saltarse el CLB
# entrando por la IP del worker, y un Service NodePort/LoadBalancer creado por
# error no queda expuesto. Las apps usan ClusterIP y no necesitan regla.
# En TCP el CLB abre él mismo la conexión al worker, así que el origen es el
# CLB (su SG), también en los health checks.
resource "aws_vpc_security_group_ingress_rule" "worker_nodeport" {
  for_each = local.clb_ports

  security_group_id            = aws_security_group.k8s-sg-worker.id
  description                  = "Gateway ${upper(each.key)} (NodePort ${each.value.node_port}) - solo desde el CLB"
  from_port                    = each.value.node_port
  to_port                      = each.value.node_port
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.k8s-sg-clb.id
  tags                         = { Name = "${var.env_prefix}-worker-nodeport-${each.key}" }
}

# Kubelet API en Workers (El Control Plane le ordena ejecutar pods, logs, exec)
resource "aws_vpc_security_group_ingress_rule" "worker_kubelet_api" {
  security_group_id            = aws_security_group.k8s-sg-worker.id
  description                  = "kubelet API - llamadas desde Control Plane"
  from_port                    = 10250
  to_port                      = 10250
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.k8s-sg-control-plane.id
  tags                         = { Name = "${var.env_prefix}-worker-kubelet-api" }
}

# Kube-Proxy Health Check (Tráfico interno del cluster)
resource "aws_vpc_security_group_ingress_rule" "worker_kube_proxy" {
  security_group_id            = aws_security_group.k8s-sg-worker.id
  description                  = "kube-proxy health check"
  from_port                    = 10256
  to_port                      = 10256
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.k8s-sg-worker.id
  tags                         = { Name = "${var.env_prefix}-worker-kube-proxy" }
}

# ══════════════════════════════════════════════════════════════════════════════
# CLASSIC LOAD BALANCER - ENTRADA Y SALIDA (el balanceador está en clb.tf)
# Puertos en locals.tf → local.clb_ports (80→30080, 443→30443).
# ══════════════════════════════════════════════════════════════════════════════

# Entrada: internet → CLB por 80 y 443.
resource "aws_vpc_security_group_ingress_rule" "clb_public" {
  for_each = local.clb_ports

  security_group_id = aws_security_group.k8s-sg-clb.id
  description       = "${upper(each.key)} desde Internet"
  from_port         = each.value.listener
  to_port           = each.value.listener
  ip_protocol       = "tcp"
  cidr_ipv4         = "0.0.0.0/0"
  tags              = { Name = "${var.env_prefix}-clb-${each.key}" }
}

# Salida: CLB → NodePort de los workers. La usan también los health checks.
# Es la pareja de worker_nodeport (entrada en los workers solo desde el CLB).
resource "aws_vpc_security_group_egress_rule" "clb_to_workers" {
  for_each = local.clb_ports

  security_group_id            = aws_security_group.k8s-sg-clb.id
  description                  = "CLB hacia el Gateway ${upper(each.key)} (NodePort ${each.value.node_port})"
  from_port                    = each.value.node_port
  to_port                      = each.value.node_port
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.k8s-sg-worker.id
  tags                         = { Name = "${var.env_prefix}-clb-to-workers-${each.key}" }
}

# ══════════════════════════════════════════════════════════════════════════════
# CALICO CNI - COMUNICACIÓN INTER-NODO (Control Plane ↔ Workers)
# ══════════════════════════════════════════════════════════════════════════════

# Calico VXLAN Overlay (Puerto primario para la red de Pods)
resource "aws_vpc_security_group_ingress_rule" "calico_vxlan_cp" {
  security_group_id            = aws_security_group.k8s-sg-control-plane.id
  referenced_security_group_id = aws_security_group.k8s-sg-worker.id
  description                  = "Calico VXLAN overlay desde los workers"
  from_port                    = 4789
  to_port                      = 4789
  ip_protocol                  = "udp"
  tags                         = { Name = "${var.env_prefix}-cp-calico-vxlan" }
}

resource "aws_vpc_security_group_ingress_rule" "calico_vxlan_worker" {
  security_group_id            = aws_security_group.k8s-sg-worker.id
  referenced_security_group_id = aws_security_group.k8s-sg-control-plane.id
  description                  = "Calico VXLAN overlay desde el control plane"
  from_port                    = 4789
  to_port                      = 4789
  ip_protocol                  = "udp"
  tags                         = { Name = "${var.env_prefix}-worker-calico-vxlan" }
}

# Permitir VXLAN entre los mismos nodos del Control Plane (cuando tienes más de un nodo máster en alta disponibilidad
resource "aws_vpc_security_group_ingress_rule" "calico_vxlan_cp_self" {
  security_group_id            = aws_security_group.k8s-sg-control-plane.id # DESTINO: Control Plane
  referenced_security_group_id = aws_security_group.k8s-sg-control-plane.id # ORIGEN: Control Plane

  ip_protocol = "udp"
  from_port   = 4789
  to_port     = 4789
  description = "Calico VXLAN overlay entre nodos del Control Plane"
  tags        = { Name = "${var.env_prefix}-cp-to-cp-vxlan" }
}

# Permitir VXLAN entre workers mismos
resource "aws_vpc_security_group_ingress_rule" "calico_vxlan_worker_self" {
  security_group_id            = aws_security_group.k8s-sg-worker.id
  referenced_security_group_id = aws_security_group.k8s-sg-worker.id
  description                  = "Calico VXLAN overlay entre workers"
  from_port                    = 4789
  to_port                      = 4789
  ip_protocol                  = "udp"
  tags                         = { Name = "${var.env_prefix}-worker-to-worker-vxlan" }
}

# Calico Typha (TCP 5473): reparte las reglas de red a calico-node.
# El operador Tigera SIEMPRE lo despliega (aquí con 2 réplicas) y una puede
# caer en un worker, así que debe ser alcanzable en todos los nodos.

# Typha en el control plane ← calico-node de los workers
resource "aws_vpc_security_group_ingress_rule" "calico_typha" {
  security_group_id            = aws_security_group.k8s-sg-control-plane.id
  referenced_security_group_id = aws_security_group.k8s-sg-worker.id
  description                  = "Calico Typha daemon"
  from_port                    = 5473
  to_port                      = 5473
  ip_protocol                  = "tcp"
  tags                         = { Name = "${var.env_prefix}-cp-calico-typha" }
}

# Typha en un worker ← calico-node del control plane
resource "aws_vpc_security_group_ingress_rule" "calico_typha_worker_from_cp" {
  security_group_id            = aws_security_group.k8s-sg-worker.id
  referenced_security_group_id = aws_security_group.k8s-sg-control-plane.id
  description                  = "Calico Typha desde el control plane"
  from_port                    = 5473
  to_port                      = 5473
  ip_protocol                  = "tcp"
  tags                         = { Name = "${var.env_prefix}-worker-calico-typha-from-cp" }
}

# Typha en un worker ← calico-node del otro worker
resource "aws_vpc_security_group_ingress_rule" "calico_typha_worker_self" {
  security_group_id            = aws_security_group.k8s-sg-worker.id
  referenced_security_group_id = aws_security_group.k8s-sg-worker.id
  description                  = "Calico Typha entre workers"
  from_port                    = 5473
  to_port                      = 5473
  ip_protocol                  = "tcp"
  tags                         = { Name = "${var.env_prefix}-worker-calico-typha-self" }
}

# BGP entre control plane y workers (TCP 179)
resource "aws_vpc_security_group_ingress_rule" "cp_bgp_from_workers" {
  security_group_id            = aws_security_group.k8s-sg-control-plane.id
  referenced_security_group_id = aws_security_group.k8s-sg-worker.id
  ip_protocol                  = "tcp"
  from_port                    = 179
  to_port                      = 179
  description                  = "BGP desde los workers"
  tags                         = { Name = "${var.env_prefix}-cp-bgp-from-workers" }
}

resource "aws_vpc_security_group_ingress_rule" "cp_bgp_self" {
  security_group_id            = aws_security_group.k8s-sg-control-plane.id
  referenced_security_group_id = aws_security_group.k8s-sg-control-plane.id
  ip_protocol                  = "tcp"
  from_port                    = 179
  to_port                      = 179
  description                  = "BGP entre nodos del control plane"
  tags                         = { Name = "${var.env_prefix}-cp-bgp-self" }
}

resource "aws_vpc_security_group_ingress_rule" "worker_bgp_from_cp" {
  security_group_id            = aws_security_group.k8s-sg-worker.id
  referenced_security_group_id = aws_security_group.k8s-sg-control-plane.id
  ip_protocol                  = "tcp"
  from_port                    = 179
  to_port                      = 179
  description                  = "BGP desde el control plane"
  tags                         = { Name = "${var.env_prefix}-worker-bgp-from-cp" }
}

resource "aws_vpc_security_group_ingress_rule" "worker_bgp_self" {
  security_group_id            = aws_security_group.k8s-sg-worker.id
  referenced_security_group_id = aws_security_group.k8s-sg-worker.id
  ip_protocol                  = "tcp"
  from_port                    = 179
  to_port                      = 179
  description                  = "BGP entre workers"
  tags                         = { Name = "${var.env_prefix}-worker-bgp-self" }
}