output "state_bucket_name" {
  description = "Name of the state bucket, used as the `bucket` value in backend configuration."
  value       = aws_s3_bucket.state.id
}

output "github_setup" {
  description = "Secrets to set in the repository once, with gh secret set. None is a credential: only this repository's GitHub token can assume the roles."
  value = {
    repository_secrets = {
      AWS_PLAN_ROLE_ARN = aws_iam_role.plan.arn
      TF_STATE_BUCKET   = aws_s3_bucket.state.id
    }
    environment_secrets = {
      (var.apply_environment) = {
        AWS_APPLY_ROLE_ARN = aws_iam_role.apply.arn
      }
    }
  }
}
