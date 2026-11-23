# Remote state backend for the dev environment (PETPLAT-3).
# Bucket and lock table are created by scripts/bootstrap-state.sh (PETPLAT-2).
# Backend blocks cannot use variables, so values are written literally.
# Spec: docs/technical-spec.md#terraform-state-backend

terraform {
  backend "s3" {
    bucket         = "petclinic-terraform-state-787235390442"
    key            = "petclinic/dev/terraform.tfstate"
    region         = "eu-central-1"
    dynamodb_table = "petclinic-terraform-locks"
    encrypt        = true
  }
}
