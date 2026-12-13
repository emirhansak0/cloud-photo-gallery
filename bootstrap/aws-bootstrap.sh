#!/usr/bin/env bash
# One-time AWS bootstrap (run in AWS CloudShell). See README "Created by hand".
#   usage: bash aws-bootstrap.sh <github-owner>/<repo> <alert-email>
set -euo pipefail
REPO="$1"; EMAIL="$2"
ACC=$(aws sts get-caller-identity --query Account --output text)

echo "== 1. Budget alert (USD 5 / month)"
aws budgets create-budget --account-id "$ACC" \
  --budget '{"BudgetName":"photogallery-5usd","BudgetLimit":{"Amount":"5","Unit":"USD"},"TimeUnit":"MONTHLY","BudgetType":"COST"}' \
  --notifications-with-subscribers "[{\"Notification\":{\"NotificationType\":\"ACTUAL\",\"ComparisonOperator\":\"GREATER_THAN\",\"Threshold\":80,\"ThresholdType\":\"PERCENTAGE\"},\"Subscribers\":[{\"SubscriptionType\":\"EMAIL\",\"Address\":\"$EMAIL\"}]}]" \
  || echo "!! budget already exists or could not be created"

echo "== 2. GitHub OIDC identity provider"
aws iam create-open-id-connect-provider \
  --url https://token.actions.githubusercontent.com \
  --client-id-list sts.amazonaws.com \
  --thumbprint-list 6938fd4d98bab03faadb97b34396831e3780aea1 >/dev/null || echo "(provider already exists)"

echo "== 3. Role assumed by GitHub Actions (only from this repository)"
cat > /tmp/trust.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": { "Federated": "arn:aws:iam::$ACC:oidc-provider/token.actions.githubusercontent.com" },
    "Action": "sts:AssumeRoleWithWebIdentity",
    "Condition": {
      "StringEquals": { "token.actions.githubusercontent.com:aud": "sts.amazonaws.com" },
      "StringLike": { "token.actions.githubusercontent.com:sub": "repo:$REPO:*" }
    }
  }]
}
EOF
aws iam create-role --role-name gh-actions-cloud-photo-gallery \
  --assume-role-policy-document file:///tmp/trust.json >/dev/null || echo "(role already exists)"
aws iam attach-role-policy --role-name gh-actions-cloud-photo-gallery \
  --policy-arn arn:aws:iam::aws:policy/AdministratorAccess

echo
echo "AWS_ROLE_ARN=arn:aws:iam::$ACC:role/gh-actions-cloud-photo-gallery"
