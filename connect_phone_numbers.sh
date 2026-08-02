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

# Runs an aws command and prints its JSON. Connect is not offered in every
# region, so a failure here is expected noise rather than an error worth
# stopping for.
aws_json() {
    local region=$1
    shift

    local out
    if ! out=$(aws --profile "$AWS_PROFILE" --region "$region" "$@" --output json 2>/dev/null); then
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

# END
