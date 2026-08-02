#!/bin/bash

help() {
    cat <<HELP
 Usage: $0 [options...] <arg>

 Options
    -h              show this help
    -p              aws profile
    -r              aws region
    -a              scan every region instead of just one

 Lists resources that keep billing while nobody is using them. Nothing is
 deleted, this only reports. Route 53 is global and is listed once.

 Output is TSV:
    KIND  REGION  ID  DETAIL...

HELP
    exit 0
}

while getopts "p:r:ah" OPT; do
    case $OPT in
        p) OPT_AWS_PROFILE="$OPTARG" ;;
        r) OPT_AWS_REGION="$OPTARG" ;;
        a) OPT_ALL_REGIONS=1 ;;
        h) help ;;
        *) exit ;;
    esac
done

shift $((OPTIND - 1))

AWS_PROFILE=default
AWS_REGION=ap-northeast-1

if [ -n "$OPT_AWS_PROFILE" ]; then
    AWS_PROFILE=$OPT_AWS_PROFILE
fi

if [ -n "$OPT_AWS_REGION" ]; then
    AWS_REGION=$OPT_AWS_REGION
fi

# Runs an aws command and prints its JSON. A call can fail because the service
# is not offered in the region or because the profile lacks the permission, and
# neither should abort the rest of the sweep, so warn and carry on.
aws_json() {
    local region=$1
    shift

    local out
    if ! out=$(aws --profile "$AWS_PROFILE" --region "$region" "$@" --output json 2>/dev/null); then
        echo "warn: [$region] $1 $2: skipped" >&2
        return 1
    fi

    echo "$out"
}

REGIONS=("$AWS_REGION")

if [ -n "$OPT_ALL_REGIONS" ]; then
    mapfile -t REGIONS < <(aws --profile "$AWS_PROFILE" --region "$AWS_REGION" ec2 describe-regions --output json |
        jq -r '.Regions[] | .RegionName')
fi

for REGION in "${REGIONS[@]}"; do
    # Detached volumes bill for their full provisioned size.
    aws_json "$REGION" ec2 describe-volumes --filters Name=status,Values=available |
        jq -r --arg r "$REGION" '.Volumes[]?
            | ["ebs-volume-available", $r, .VolumeId, ((.Size | tostring) + "GiB"), .VolumeType, .CreateTime]
            | @tsv'

    # Every public IPv4 address bills hourly, and an unassociated one buys
    # nothing at all.
    aws_json "$REGION" ec2 describe-addresses |
        jq -r --arg r "$REGION" '.Addresses[]?
            | select(has("AssociationId") | not)
            | ["eip-unassociated", $r, .AllocationId, .PublicIp]
            | @tsv'

    # A stopped instance is free itself, but its root volume is not.
    aws_json "$REGION" ec2 describe-instances --filters Name=instance-state-name,Values=stopped |
        jq -r --arg r "$REGION" '.Reservations[]?.Instances[]?
            | ["ec2-stopped", $r, .InstanceId, ([.Tags[]? | select(.Key == "Name").Value] | join(",")), .InstanceType]
            | @tsv'

    aws_json "$REGION" ec2 describe-snapshots --owner-ids self |
        jq -r --arg r "$REGION" '.Snapshots[]?
            | ["ebs-snapshot", $r, .SnapshotId, ((.VolumeSize | tostring) + "GiB"), .StartTime]
            | @tsv'

    # NAT gateways and load balancers bill hourly with no traffic required.
    aws_json "$REGION" ec2 describe-nat-gateways --filter Name=state,Values=available |
        jq -r --arg r "$REGION" '.NatGateways[]?
            | ["nat-gateway", $r, .NatGatewayId, .VpcId]
            | @tsv'

    aws_json "$REGION" elbv2 describe-load-balancers |
        jq -r --arg r "$REGION" '.LoadBalancers[]?
            | [("elb-" + .Type), $r, .LoadBalancerName, .DNSName]
            | @tsv'

    aws_json "$REGION" elb describe-load-balancers |
        jq -r --arg r "$REGION" '.LoadBalancerDescriptions[]?
            | ["elb-classic", $r, .LoadBalancerName, .DNSName]
            | @tsv'

    aws_json "$REGION" rds describe-db-instances |
        jq -r --arg r "$REGION" '.DBInstances[]?
            | ["rds-instance", $r, .DBInstanceIdentifier, .DBInstanceClass, .DBInstanceStatus]
            | @tsv'

    # A claimed Amazon Connect number bills per day even with no calls.
    aws_json "$REGION" connect list-phone-numbers-v2 2>/dev/null |
        jq -r --arg r "$REGION" '.ListPhoneNumbersSummaryList[]?
            | ["connect-phone-number", $r, .PhoneNumberId, .PhoneNumber, .PhoneNumberType, (.TargetArn // "-")]
            | @tsv'
done

# Hosted zones are global and bill monthly per zone.
aws_json "$AWS_REGION" route53 list-hosted-zones |
    jq -r '.HostedZones[]?
        | ["route53-zone", "global", .Id, .Name, (.ResourceRecordSetCount | tostring)]
        | @tsv'

# END
