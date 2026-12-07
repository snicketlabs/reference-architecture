provider "aws" {
  # Set this to the region you will deploy in, e.g. "eu-west-2". It is left
  # invalid on purpose, so terraform stops with "invalid AWS Region" rather
  # than quietly creating the bucket in the wrong region. The environment's
  # backend.tf must use the same region to find this bucket.
  region = "select-region"
}
