# ── CONTROL PLANE SG ──────────────────────────────────────────────────────────
resource "aws_security_group" "k8s-sg-control-plane" {
  name        = "${var.env_prefix}-sg-control-plane"
  description = "Security Group para el nodo control plane"
  vpc_id      = aws_vpc.k8s-vpc.id

  tags = { Name = "${var.env_prefix}-sg-control-plane" }
}

# ── WORKER NODES SG ───────────────────────────────────────────────────────────
resource "aws_security_group" "k8s-sg-worker" {
  name        = "${var.env_prefix}-sg-worker"
  description = "Security Group para los nodos worker"
  vpc_id      = aws_vpc.k8s-vpc.id

  tags = { Name = "${var.env_prefix}-sg-worker" }
}

# ── CLASSIC LOAD BALANCER SG (clb.tf) ─────────────────────────────────────────
# En modo TCP el CLB abre él mismo la conexión hacia el worker: el worker ve
# llegar el tráfico desde el CLB, no desde el navegador. Por eso los workers
# pueden aceptar "solo lo que venga de este SG" (regla worker_nodeport).
resource "aws_security_group" "k8s-sg-clb" {
  name        = "${var.env_prefix}-sg-clb"
  description = "Security Group del Classic Load Balancer publico (entrada 80/443)"
  vpc_id      = aws_vpc.k8s-vpc.id

  tags = { Name = "${var.env_prefix}-sg-clb" }
}