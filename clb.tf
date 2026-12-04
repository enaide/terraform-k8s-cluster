# ─────────────────────────────────────────────────────────────────────────────
# clb.tf — Classic Load Balancer (CLB) público delante de ingress-nginx
#
#   Internet ─80──▶ CLB ─30080─▶ workers (NodePort de ingress-nginx) ─▶ apps (ClusterIP)
#            ─443─▶     ─30443─▶
#
# Por qué Classic y no NLB/ALB (probado el 2026-12-04 en esta cuenta, plan Free):
#   - NLB: AWS lo rechaza ("OperationNotPermitted: This AWS account currently
#     does not support creating load balancers").
#   - ALB: se permite, pero exige subredes en al menos dos zonas y la VPC tiene una.
#   - Classic: se permite con una sola subred y trabaja en TCP, como el NLB.
# AWS lo llama "previous generation": sirve para el laboratorio, no para un
# proyecto nuevo de producción (ver docs/notas-red-produccion.md).
#
# Lo crea y lo borra Terraform: `terraform destroy` lo elimina sin scripts.
# Coste (aws pricing, eu-south-2, 2026-12-04): 0,028 USD/h + 0,008 USD/GB.
#
# El CLB solo pasa el tráfico (TCP, capa 4): quien lee "Host:" y reparte a cada
# app es ingress-nginx. Por eso basta un balanceador para todas las aplicaciones.
# ─────────────────────────────────────────────────────────────────────────────

locals {
  # Puerto del CLB hacia fuera → NodePort de ingress-nginx en los workers.
  # ⚠️ Los NodePort deben coincidir con k8s/ingress-nginx/custom-values.yaml
  #    (controller.service.nodePorts.http / https).
  clb_ports = {
    http  = { listener = 80, node_port = 30080 }
    https = { listener = 443, node_port = 30443 }
  }
}

# ── Security group del CLB ────────────────────────────────────────────────────
# En modo TCP el CLB abre él mismo la conexión hacia el worker: el worker ve
# llegar el tráfico desde el CLB, no desde el navegador. Por eso los workers
# pueden aceptar "solo lo que venga de este SG" (regla worker_nodeport).
resource "aws_security_group" "k8s-sg-clb" {
  name        = "${var.env_prefix}-sg-clb"
  description = "Security Group del Classic Load Balancer publico (entrada 80/443)"
  vpc_id      = aws_vpc.k8s-vpc.id

  tags = { Name = "${var.env_prefix}-sg-clb" }
}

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
resource "aws_vpc_security_group_egress_rule" "clb_to_workers" {
  for_each = local.clb_ports

  security_group_id            = aws_security_group.k8s-sg-clb.id
  description                  = "CLB hacia ingress-nginx ${upper(each.key)} (NodePort ${each.value.node_port})"
  from_port                    = each.value.node_port
  to_port                      = each.value.node_port
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.k8s-sg-worker.id
  tags                         = { Name = "${var.env_prefix}-clb-to-workers-${each.key}" }
}

# ── El balanceador ────────────────────────────────────────────────────────────
# Un solo recurso: listeners, workers y health check van dentro.
resource "aws_elb" "k8s-clb" {
  name     = "${var.env_prefix}-clb"
  internal = false # público: recibe tráfico de internet
  # Una sola subred (una zona): sin tolerancia a fallos de zona, suficiente
  # para el laboratorio.
  subnets         = [aws_subnet.k8s-subnet.id]
  security_groups = [aws_security_group.k8s-sg-clb.id]

  # Los workers a los que reparte. Sigue al `count` de aws_instance.worker.
  instances = aws_instance.worker[*].id

  # 80 → 30080 y 443 → 30443, en TCP: el CLB no abre el HTTPS, lo hace ingress-nginx.
  dynamic "listener" {
    for_each = local.clb_ports
    content {
      lb_port           = listener.value.listener
      lb_protocol       = "TCP"
      instance_port     = listener.value.node_port
      instance_protocol = "TCP"
    }
  }

  # Classic tiene UN solo health check para todo el balanceador. Se comprueba
  # el NodePort HTTP: si responde, ingress-nginx (que atiende 30080 y 30443)
  # está vivo. Valores por defecto de AWS: cada 30 s y 10 aciertos para "sano"
  # (unos 5 min); aquí, cada 10 s y 3 aciertos (unos 30 s).
  # Con externalTrafficPolicy: Cluster, cualquier worker responde aunque el
  # pod de ingress-nginx esté en el otro.
  health_check {
    target              = "TCP:${local.clb_ports.http.node_port}"
    interval            = 10
    timeout             = 5
    healthy_threshold   = 3
    unhealthy_threshold = 2
  }

  tags = { Name = "${var.env_prefix}-clb" }
}
