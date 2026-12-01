terraform {
  required_version = ">= 1.10" # use_lockfile del backend S3 requiere 1.10

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    null = {
      source  = "hashicorp/null"
      version = "~> 3.0"
    }
  }
  backend "s3" {
    bucket  = "devops-myapp-bucket"
    key     = "myapp/state.tfstate"
    region  = "eu-south-2"
    profile = "dev"
    # Bloqueo del estado con un fichero .tflock en el mismo bucket: evita que
    # dos `apply` a la vez corrompan el estado. No crea recursos nuevos.
    use_lockfile = true
  }
}