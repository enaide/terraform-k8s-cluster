# ─────────────────────────────────────────────────────────────────────────────
# clb.tf — Classic Load Balancer (CLB) público delante del Gateway (NGINX Gateway Fabric)
#
#   Internet ─80──▶ CLB ─30080─▶ workers (NodePort del Gateway) ─▶ apps (ClusterIP)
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
# app es el Gateway (sus HTTPRoute). Por eso basta un balanceador para todas las aplicaciones.
# ─────────────────────────────────────────────────────────────────────────────

# Dónde está el resto:
#   - Puertos (80→30080, 443→30443): locals.tf → local.clb_ports.
#   - Su Security Group (k8s-sg-clb): security_group.tf.
#   - Sus reglas (clb_public, clb_to_workers) y la de los workers
#     (worker_nodeport): security_group_rules.tf.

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

  # 80 → 30080 y 443 → 30443, en TCP: el CLB no abre el HTTPS, lo hace el Gateway.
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
  # el NodePort HTTP: si responde, el nginx del Gateway (que atiende 30080 y
  # 30443) está vivo. Valores por defecto de AWS: cada 30 s y 10 aciertos para "sano"
  # (unos 5 min); aquí, cada 10 s y 3 aciertos (unos 30 s).
  # Con externalTrafficPolicy: Cluster, cualquier worker responde aunque el
  # pod nginx del Gateway esté en el otro.
  health_check {
    target              = "TCP:${local.clb_ports.http.node_port}"
    interval            = 10
    timeout             = 5
    healthy_threshold   = 3
    unhealthy_threshold = 2
  }

  tags = { Name = "${var.env_prefix}-clb" }
}
