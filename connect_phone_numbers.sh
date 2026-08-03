#!/bin/bash

help() {
    cat <<HELP
 Usage: $0 [options...] <arg>

 Options
    -h              show this help
    -p              aws profile
    -r              aws region
    -a              scan every region instead of just one

 Lists Amazon Connect instances and the phone numbers claimed to them.
 Claimed numbers bill per day whether or not a call is ever placed, so a
 number with no target is pure waste.

 Output is TSV:
    instance  REGION  INSTANCE_ID  ALIAS  STATUS  CREATED
    number    REGION  PHONE_NUMBER  TYPE  COUNTRY  PHONE_NUMBER_ID  TARGET

 Exits non zero if any lookup failed, because a listing that could not see
 everything must not read as "no numbers claimed".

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

# Real failures are recorded in a file rather than a variable. The lookups run
# inside a pipeline, which bash executes in a subshell, so a counter variable
# would lose every increment.
FAILURES=$(mktemp)
trap 'rm -f "$FAILURES"' EXIT

# Runs an aws command and prints its JSON.
#
# Amazon Connect is offered in roughly a third of all regions, so while
# sweeping with -a most regions have no endpoint to reach. That case is
# expected and stays quiet. An access denial is not the same thing and is
# reported, because silently treating it as "no numbers" would hand back
# exactly the reassuring empty result this script exists to disprove.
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
    aws_json "$REGION" connect list-instances |
        jq -r --arg r "$REGION" '.InstanceSummaryList[]?
            | ["instance", $r, .Id, (.InstanceAlias // "-"), .InstanceStatus, .CreatedTime]
            | @tsv'

    # list-phone-numbers-v2 is account wide, so it also catches numbers claimed
    # to a traffic distribution group rather than straight to an instance.
    aws_json "$REGION" connect list-phone-numbers-v2 |
        jq -r --arg r "$REGION" '.ListPhoneNumbersSummaryList[]?
            | ["number", $r, .PhoneNumber, .PhoneNumberType, .PhoneNumberCountryCode, .PhoneNumberId, (.TargetArn // "-")]
            | @tsv'
done

if [ -s "$FAILURES" ]; then
    echo "warn: $(wc -l <"$FAILURES") lookup(s) failed, this listing is incomplete" >&2
    exit 1
fi

# END
