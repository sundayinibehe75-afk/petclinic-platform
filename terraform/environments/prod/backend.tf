# Remote state backend for the prod environment (PETPLAT-4).
# Same bucket and lock table as dev (created by scripts/bootstrap-state.sh),
# different state key so dev and prod state never overlap.
# Backend blocks cannot use variables, so values are written literally.
# Spec: docs/technical-spec.md#terraform-state-backend

terraform {
  backend "s3" {
    bucket         = "petclinic-terraform-state-787235390442"
    key            = "petclinic/prod/terraform.tfstate"
    region         = "eu-central-1"
    dynamodb_table = "petclinic-terraform-locks"
    encrypt        = true
  }
}
