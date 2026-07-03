aws ec2 authorize-security-group-ingress \
    --group-id sg-0cdffaa8d037131cf \
    --protocol -1 \
    --port all \
    --cidr 0.0.0.0/0 \
    --region ap-northeast-1

aws ec2 authorize-security-group-egress \
    --group-id sg-0cdffaa8d037131cf \
    --protocol -1 \
    --port all \
    --cidr 0.0.0.0/0 \
    --region ap-northeast-1
