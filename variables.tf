variable "cp_instance_type" {
  description = "Tipo EC2 del control plane (mín. 2 vCPU / 2 GB; debe ser elegible para Free Tier en esta cuenta)"
  type        = string
  default     = "c7i-flex.large"
}

variable "worker_instance_type" {
  description = "Tipo EC2 de los workers (4 GB: necesario para MariaDB x3 + operador + Gateway + EBS CSI; ver docs/lab-k8s-mariadb-gateway.md)"
  type        = string
  default     = "c7i-flex.large"
}

variable "root_volume_size" {
  description = "Tamaño del disco raíz en GB (mínimo: el snapshot de la AMI, 8 GB en AL2023)"
  type        = number
}

variable "subnet_cidr_block" {
  description = "CIDR de la subnet pública"
  type        = string
}
variable "vpc_cidr_block" {
  description = "CIDR de la VPC"
  type        = string
}

variable "aws_profile" {
  description = "Perfil de la AWS CLI"
  type        = string
  default     = "dev"
}

variable "env_prefix" {
  description = "Prefijo para nombrar todos los recursos"
  type        = string
}

variable "avail_zone" {
  description = "Availability Zone para las instancias"
  type        = string
}
variable "aws_region" {
  description = "Región AWS donde desplegar el clúster"
  type        = string
}

# variable "instance_type" {
#   description = "Tipo de instancia EC2 (mín. 2 CPU / 2 GB RAM para K8s)"
#   type        = string
#   # default     = "c7i-flex.large"
# }

variable "spot_max_price" {
  description = "Precio máximo Spot en USD/hora por instancia"
  type        = string
  default     = "0.04"
}

variable "k8s_version" {
  description = "Rama de Kubernetes a instalar (pkgs.k8s.io stable). Validada: v1.36"
  type        = string

  # Calico v3.33 (06-kubeadm-init.sh) se prueba con 1.35-1.37, y el fichero de
  # CRD que usa el script es el de Kubernetes 1.36 o superior.
  validation {
    condition     = contains(["v1.36", "v1.37"], var.k8s_version)
    error_message = "k8s_version debe ser \"v1.36\" (validada) o \"v1.37\": son las ramas compatibles con Calico v3.33 y su fichero de CRD."
  }
}

variable "pod_network_cidr" {
  description = "CIDR de la red de pods (kubeadm y Calico). Cualquier rango que no se solape con vpc_cidr_block"
  type        = string
}

variable "public_key_location" {
  description = "Ruta local a tu clave pública SSH"
  type        = string
  default     = "/home/enaide/.ssh/id_ed25519.pub"
}

variable "private_key_location" {
  description = "Ruta local a tu clave privada SSH"
  type        = string
  default     = "/home/enaide/.ssh/id_ed25519"
}

variable "image_name" {
  description = "imagen linux"
  type        = string
  # ejemplo: "al2023-ami-2023.*-kernel-6.12-x86_64" (kernel LTS 6.12, validado)
}
variable "owner" {
  description = "numero | nombre del proovedor de la imagen linux"
  type        = string
  # default     = "amazon"    
}