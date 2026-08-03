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

 Exits non zero if any lookup failed, because a listing that could not see
 everything must not read as a clean bill of health.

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

# Real failures are recorded in a file rather than a variable. Most lookups run
# inside a pipeline, which bash executes in a subshell, so a counter variable
# would lose every increment.
FAILURES=$(mktemp)
trap 'rm -f "$FAILURES"' EXIT

# Runs an aws command and prints its JSON.
#
# A service that is simply not offered in a region has no endpoint to reach.
# That is expected while sweeping every region, so it stays quiet. Everything
# else, an access denial above all, means this account may hold resources this
# run could not see, so it is reported and remembered. Treating those two the
# same would let a missing permission read as "nothing found", which is the
# worst possible failure mode for an audit.
aws_json() {
    local region=$1
    shift

    local out status
    out=$(aws --profile "$AWS_PROFILE" --region "$region" "$@" --output json 2>&1)
    status=$?

    if [ "$status" -eq 0 ]; then
        printf '%s' "$out"
        return 0
    fi

    case $out in
        *"Could not connect to the endpoint URL"* | \
            *EndpointConnectionError* | \
            *"not supported in this region"* | \
            *"Unknown service"*)
            return 1
            ;;
    esac

    echo "warn: [$region] $1 $2: ${out##*$'\n'}" >&2
    echo "$region $1 $2" >>"$FAILURES"
    return 1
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

    # A snapshot backing an AMI is not idle, it is the AMI. Collect those first
    # so the listing can tell the two apart rather than calling every owned
    # snapshot waste. If the images cannot be read the snapshots are still
    # listed, just left unclassified, since dropping them would hide more than
    # it clarifies.
    if IMAGES=$(aws_json "$REGION" ec2 describe-images --owners self --include-deprecated --include-disabled); then
        BACKING=$(echo "$IMAGES" | jq -r '.Images[]?.BlockDeviceMappings[]?.Ebs.SnapshotId // empty')
        CLASSIFIED=yes
    else
        BACKING=""
        CLASSIFIED=no
    fi

    aws_json "$REGION" ec2 describe-snapshots --owner-ids self |
        jq -r --arg r "$REGION" --arg backing "$BACKING" --arg classified "$CLASSIFIED" '
            ($backing | split("\n") | map(select(length > 0)) | map({(.): true}) | add // {}) as $ami
            | .Snapshots[]?
            | [(if $classified != "yes" then "ebs-snapshot-unclassified"
                elif $ami[.SnapshotId] then "ebs-snapshot-ami-backing"
                else "ebs-snapshot-unused" end),
               $r, .SnapshotId, ((.VolumeSize | tostring) + "GiB"), .StartTime]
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
    aws_json "$REGION" connect list-phone-numbers-v2 |
        jq -r --arg r "$REGION" '.ListPhoneNumbersSummaryList[]?
            | ["connect-phone-number", $r, .PhoneNumberId, .PhoneNumber, .PhoneNumberType, (.TargetArn // "-")]
            | @tsv'
done

# Hosted zones are global and bill monthly per zone.
aws_json "$AWS_REGION" route53 list-hosted-zones |
    jq -r '.HostedZones[]?
        | ["route53-zone", "global", .Id, .Name, (.ResourceRecordSetCount | tostring)]
        | @tsv'

if [ -s "$FAILURES" ]; then
    echo "warn: $(wc -l <"$FAILURES") lookup(s) failed, this listing is incomplete" >&2
    exit 1
fi

# END
