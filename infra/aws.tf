# ------------------------------------------------------------------ AWS side
# Private object storage (S3), the event-driven function (Lambda, triggered by
# S3 uploads) and its secret (Secrets Manager).

# ---------- Object storage: private bucket for uploaded photos
resource "aws_s3_bucket" "uploads" {
  bucket        = "photogallery-uploads-${local.suffix}"
  force_destroy = true # lets "terraform destroy" remove the demo bucket
}

resource "aws_s3_bucket_public_access_block" "uploads" {
  bucket                  = aws_s3_bucket.uploads.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "uploads" {
  bucket = aws_s3_bucket.uploads.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Browsers upload/download only through short-lived pre-signed URLs from the Azure API.
resource "aws_s3_bucket_cors_configuration" "uploads" {
  bucket = aws_s3_bucket.uploads.id
  cors_rule {
    allowed_methods = ["PUT", "GET"]
    allowed_origins = [local.web_origin]
    allowed_headers = ["*"]
    max_age_seconds = 3000
  }
}

# ---------- IAM user used by the Azure API to sign S3 URLs (keys go to Azure Key Vault)
resource "aws_iam_user" "api" {
  name = "photogallery-azure-api-${local.suffix}"
}

resource "aws_iam_user_policy" "api" {
  name   = "s3-presign"
  user   = aws_iam_user.api.name
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:PutObject", "s3:GetObject"]
      Resource = "${aws_s3_bucket.uploads.arn}/uploads/*"
    }]
  })
}

resource "aws_iam_access_key" "api" {
  user = aws_iam_user.api.name
}

# ---------- Secret for the Lambda -> Azure API callback
resource "aws_secretsmanager_secret" "callback" {
  name                    = "photogallery/callback-secret-${local.suffix}"
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "callback" {
  secret_id     = aws_secretsmanager_secret.callback.id
  secret_string = random_password.callback.result
}

# ---------- Serverless function triggered by S3 ObjectCreated events
data "archive_file" "lambda" {
  type        = "zip"
  source_dir  = "${path.module}/../app/lambda"
  excludes    = ["imageinfo.test.mjs"]
  output_path = "${path.module}/build/lambda.zip"
}

resource "aws_iam_role" "lambda" {
  name               = "photogallery-lambda-${local.suffix}"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "lambda_logs" {
  role       = aws_iam_role.lambda.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "lambda" {
  name   = "read-uploads-and-secret"
  role   = aws_iam_role.lambda.id
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = ["s3:GetObject"], Resource = "${aws_s3_bucket.uploads.arn}/*" },
      { Effect = "Allow", Action = ["secretsmanager:GetSecretValue"], Resource = aws_secretsmanager_secret.callback.arn },
    ]
  })
}

resource "aws_cloudwatch_log_group" "lambda" {
  name              = "/aws/lambda/photogallery-process-${local.suffix}"
  retention_in_days = 7
}

resource "aws_lambda_function" "process" {
  function_name    = "photogallery-process-${local.suffix}"
  role             = aws_iam_role.lambda.arn
  runtime          = "nodejs20.x"
  handler          = "index.handler"
  filename         = data.archive_file.lambda.output_path
  source_code_hash = data.archive_file.lambda.output_base64sha256
  timeout          = 30
  memory_size      = 256

  environment {
    variables = {
      AZURE_API_URL       = local.api_url
      CALLBACK_SECRET_ARN = aws_secretsmanager_secret.callback.arn
    }
  }
  depends_on = [aws_cloudwatch_log_group.lambda, aws_iam_role_policy_attachment.lambda_logs]
}

resource "aws_lambda_permission" "s3" {
  statement_id  = "AllowS3Invoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.process.function_name
  principal     = "s3.amazonaws.com"
  source_arn    = aws_s3_bucket.uploads.arn
}

resource "aws_s3_bucket_notification" "uploads" {
  bucket = aws_s3_bucket.uploads.id
  lambda_function {
    lambda_function_arn = aws_lambda_function.process.arn
    events              = ["s3:ObjectCreated:*"]
    filter_prefix       = "uploads/"
  }
  depends_on = [aws_lambda_permission.s3]
}

# ---------- Cost guard: monthly budget alert (in addition to the account's USD 20 spending limit)
resource "aws_budgets_budget" "monthly" {
  name         = "photogallery-5usd"
  budget_type  = "COST"
  limit_amount = "5"
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = ["emirsak321@gmail.com"]
  }
}
