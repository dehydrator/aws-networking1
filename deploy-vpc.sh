#!/usr/bin/env bash
set -euo pipefail

echo "=== 1. Creating VPC (10.0.0.0/16) ==="
VPC_ID=$(aws ec2 create-vpc \
  --cidr-block 10.0.0.0/16 \
  --tag-specifications 'ResourceType=vpc,Tags=[{Key=Name,Value=portfolio-3tier-vpc}]' \
  --query 'Vpc.VpcId' --output text)
echo "VPC_ID: $VPC_ID"

echo "=== 2. Creating 6 Subnets across 2 AZs ==="
PUB_AZ1=$(aws ec2 create-subnet --vpc-id "$VPC_ID" --cidr-block 10.0.1.0/24 --availability-zone us-east-1a \
  --tag-specifications 'ResourceType=subnet,Tags=[{Key=Name,Value=public-az1}]' --query 'Subnet.SubnetId' --output text)

PUB_AZ2=$(aws ec2 create-subnet --vpc-id "$VPC_ID" --cidr-block 10.0.2.0/24 --availability-zone us-east-1b \
  --tag-specifications 'ResourceType=subnet,Tags=[{Key=Name,Value=public-az2}]' --query 'Subnet.SubnetId' --output text)

APP_AZ1=$(aws ec2 create-subnet --vpc-id "$VPC_ID" --cidr-block 10.0.11.0/24 --availability-zone us-east-1a \
  --tag-specifications 'ResourceType=subnet,Tags=[{Key=Name,Value=app-private-az1}]' --query 'Subnet.SubnetId' --output text)

APP_AZ2=$(aws ec2 create-subnet --vpc-id "$VPC_ID" --cidr-block 10.0.12.0/24 --availability-zone us-east-1b \
  --tag-specifications 'ResourceType=subnet,Tags=[{Key=Name,Value=app-private-az2}]' --query 'Subnet.SubnetId' --output text)

DB_AZ1=$(aws ec2 create-subnet --vpc-id "$VPC_ID" --cidr-block 10.0.21.0/24 --availability-zone us-east-1a \
  --tag-specifications 'ResourceType=subnet,Tags=[{Key=Name,Value=db-private-az1}]' --query 'Subnet.SubnetId' --output text)

DB_AZ2=$(aws ec2 create-subnet --vpc-id "$VPC_ID" --cidr-block 10.0.22.0/24 --availability-zone us-east-1b \
  --tag-specifications 'ResourceType=subnet,Tags=[{Key=Name,Value=db-private-az2}]' --query 'Subnet.SubnetId' --output text)

# Enable auto-assign public IPv4 on public subnets
aws ec2 modify-subnet-attribute --subnet-id "$PUB_AZ1" --map-public-ip-on-launch
aws ec2 modify-subnet-attribute --subnet-id "$PUB_AZ2" --map-public-ip-on-launch

echo "=== 3. Creating & Attaching Internet Gateway ==="
IGW_ID=$(aws ec2 create-internet-gateway \
  --tag-specifications 'ResourceType=internet-gateway,Tags=[{Key=Name,Value=portfolio-igw}]' \
  --query 'InternetGateway.InternetGatewayId' --output text)
aws ec2 attach-internet-gateway --vpc-id "$VPC_ID" --internet-gateway-id "$IGW_ID"
echo "IGW_ID: $IGW_ID"

echo "=== 4. Allocating Elastic IP & Creating NAT Gateway ==="
EIP_ALLOC=$(aws ec2 allocate-address --domain vpc --query 'AllocationId' --output text)
NAT_ID=$(aws ec2 create-nat-gateway \
  --subnet-id "$PUB_AZ1" \
  --allocation-id "$EIP_ALLOC" \
  --tag-specifications 'ResourceType=natgateway,Tags=[{Key=Name,Value=portfolio-nat-az1}]' \
  --query 'NatGateway.NatGatewayId' --output text)
echo "NAT_ID: $NAT_ID"

echo "=== 5. Creating & Associating Route Tables ==="
# Public Route Table -> Internet Gateway
PUB_RT=$(aws ec2 create-route-table --vpc-id "$VPC_ID" \
  --tag-specifications 'ResourceType=route-table,Tags=[{Key=Name,Value=public-rt}]' \
  --query 'RouteTable.RouteTableId' --output text)
aws ec2 create-route --route-table-id "$PUB_RT" --destination-cidr-block 0.0.0.0/0 --gateway-id "$IGW_ID" >/dev/null
aws ec2 associate-route-table --route-table-id "$PUB_RT" --subnet-id "$PUB_AZ1" >/dev/null
aws ec2 associate-route-table --route-table-id "$PUB_RT" --subnet-id "$PUB_AZ2" >/dev/null

# Private App Route Table -> NAT Gateway
APP_RT=$(aws ec2 create-route-table --vpc-id "$VPC_ID" \
  --tag-specifications 'ResourceType=route-table,Tags=[{Key=Name,Value=private-app-rt}]' \
  --query 'RouteTable.RouteTableId' --output text)
aws ec2 create-route --route-table-id "$APP_RT" --destination-cidr-block 0.0.0.0/0 --nat-gateway-id "$NAT_ID" >/dev/null
aws ec2 associate-route-table --route-table-id "$APP_RT" --subnet-id "$APP_AZ1" >/dev/null
aws ec2 associate-route-table --route-table-id "$APP_RT" --subnet-id "$APP_AZ2" >/dev/null

# Private DB Route Table -> Local VPC traffic only (air-gapped)
DB_RT=$(aws ec2 create-route-table --vpc-id "$VPC_ID" \
  --tag-specifications 'ResourceType=route-table,Tags=[{Key=Name,Value=private-db-rt}]' \
  --query 'RouteTable.RouteTableId' --output text)
aws ec2 associate-route-table --route-table-id "$DB_RT" --subnet-id "$DB_AZ1" >/dev/null
aws ec2 associate-route-table --route-table-id "$DB_RT" --subnet-id "$DB_AZ2" >/dev/null

echo "=== 6. Creating Chained Security Groups ==="
BASTION_SG=$(aws ec2 create-security-group --group-name bastion-sg \
  --description "Allow SSH to Bastion" --vpc-id "$VPC_ID" --query 'GroupId' --output text)
aws ec2 authorize-security-group-ingress --group-id "$BASTION_SG" \
  --protocol tcp --port 22 --cidr 0.0.0.0/0 >/dev/null

APP_SG=$(aws ec2 create-security-group --group-name app-sg \
  --description "Allow SSH and ICMP from Bastion SG" --vpc-id "$VPC_ID" --query 'GroupId' --output text)
aws ec2 authorize-security-group-ingress --group-id "$APP_SG" \
  --protocol tcp --port 22 --source-group "$BASTION_SG" >/dev/null
aws ec2 authorize-security-group-ingress --group-id "$APP_SG" \
  --protocol icmp --port -1 --source-group "$BASTION_SG" >/dev/null

DB_SG=$(aws ec2 create-security-group --group-name db-sg \
  --description "Allow DB and ICMP from App SG" --vpc-id "$VPC_ID" --query 'GroupId' --output text)
aws ec2 authorize-security-group-ingress --group-id "$DB_SG" \
  --protocol tcp --port 3306 --source-group "$APP_SG" >/dev/null
aws ec2 authorize-security-group-ingress --group-id "$DB_SG" \
  --protocol icmp --port -1 --source-group "$APP_SG" >/dev/null

echo "=== 7. Creating Custom DB Network ACL (Stateless) ==="
DB_NACL=$(aws ec2 create-network-acl --vpc-id "$VPC_ID" \
  --tag-specifications 'ResourceType=network-acl,Tags=[{Key=Name,Value=db-nacl}]' \
  --query 'NetworkAcl.NetworkAclId' --output text)

# Inbound rules (allow App subnets + ephemeral return ports, explicitly deny Public subnets)
aws ec2 create-network-acl-entry --network-acl-id "$DB_NACL" --ingress --rule-number 100 --protocol -1 --rule-action allow --cidr-block 10.0.11.0/24
aws ec2 create-network-acl-entry --network-acl-id "$DB_NACL" --ingress --rule-number 110 --protocol -1 --rule-action allow --cidr-block 10.0.12.0/24
aws ec2 create-network-acl-entry --network-acl-id "$DB_NACL" --ingress --rule-number 120 --protocol tcp --port-range From=1024,To=65535 --rule-action allow --cidr-block 0.0.0.0/0
aws ec2 create-network-acl-entry --network-acl-id "$DB_NACL" --ingress --rule-number 200 --protocol -1 --rule-action deny --cidr-block 10.0.1.0/24
aws ec2 create-network-acl-entry --network-acl-id "$DB_NACL" --ingress --rule-number 210 --protocol -1 --rule-action deny --cidr-block 10.0.2.0/24

# Outbound rules
aws ec2 create-network-acl-entry --network-acl-id "$DB_NACL" --egress --rule-number 100 --protocol -1 --rule-action allow --cidr-block 10.0.11.0/24
aws ec2 create-network-acl-entry --network-acl-id "$DB_NACL" --egress --rule-number 110 --protocol -1 --rule-action allow --cidr-block 10.0.12.0/24
aws ec2 create-network-acl-entry --network-acl-id "$DB_NACL" --egress --rule-number 120 --protocol tcp --port-range From=1024,To=65535 --rule-action allow --cidr-block 0.0.0.0/0

# Replace default NACL associations on both DB subnets
ASSOC_1=$(aws ec2 describe-network-acls --filters "Name=association.subnet-id,Values=$DB_AZ1" \
  --query "NetworkAcls[0].Associations[?SubnetId=='$DB_AZ1'].NetworkAclAssociationId" --output text)
ASSOC_2=$(aws ec2 describe-network-acls --filters "Name=association.subnet-id,Values=$DB_AZ2" \
  --query "NetworkAcls[0].Associations[?SubnetId=='$DB_AZ2'].NetworkAclAssociationId" --output text)

aws ec2 replace-network-acl-association --association-id "$ASSOC_1" --network-acl-id "$DB_NACL" >/dev/null
aws ec2 replace-network-acl-association --association-id "$ASSOC_2" --network-acl-id "$DB_NACL" >/dev/null

echo "=== Project 1 Build Complete ==="