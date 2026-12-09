output "github_setup" {
  description = "What the project's repository needs as secrets: role ARNs and the state bucket. Not credentials, but they name the account."
  value = {
    AWS_PLAN_ROLE_ARN   = aws_iam_role.github_plan.arn
    AWS_DEPLOY_ROLE_ARN = aws_iam_role.github_deploy.arn
    TF_STATE_BUCKET     = aws_s3_bucket.state.id
  }
}
