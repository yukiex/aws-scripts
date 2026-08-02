#!/bin/bash

help() {
    cat <<HELP
 Usage: $0 [options...] <arg>

 Options
    -h              show this help

 Writes ~/.aws/credentials from environment variables so the scripts here can
 pick an identity with -p. Credentials are read from the environment only, so
 nothing secret is ever stored in this repository.

 Expected in the environment:
    AWS_RO_ACCESS_KEY_ID        read only user       -> profile "default"
    AWS_RO_SECRET_ACCESS_KEY
    AWS_ADMIN_ACCESS_KEY_ID     administrator user   -> profile "admin"
    AWS_ADMIN_SECRET_ACCESS_KEY

 The read only user becomes "default" on purpose. A command run without -p
 then cannot change anything, and reaching for the administrator has to be
 deliberate:

    ./idle_resources.sh -a            read only
    ./idle_resources.sh -a -p admin   administrator

 Either pair may be absent, in which case that profile is skipped.

HELP
    exit 0
}

while getopts "h" OPT; do
    case $OPT in
        h) help ;;
        *) exit ;;
    esac
done

shift $((OPTIND - 1))

CREDENTIALS=$HOME/.aws/credentials

mkdir -p "$(dirname "$CREDENTIALS")"

# Create it empty and lock it down before anything secret goes in, so the keys
# are never briefly world readable.
: >"$CREDENTIALS"
chmod 600 "$CREDENTIALS"

WRITTEN=0

# Takes a profile name and the names of the two variables holding its keys, so
# the values themselves stay out of the argument list.
write_profile() {
    local profile=$1
    local id_var=$2
    local secret_var=$3

    local id=${!id_var}
    local secret=${!secret_var}

    if [ -z "$id" ] || [ -z "$secret" ]; then
        echo "skip: $profile ($id_var / $secret_var not set)" >&2
        return 1
    fi

    cat >>"$CREDENTIALS" <<PROFILE
[$profile]
aws_access_key_id = $id
aws_secret_access_key = $secret

PROFILE

    echo "wrote: $profile"
    WRITTEN=$((WRITTEN + 1))
}

write_profile default AWS_RO_ACCESS_KEY_ID AWS_RO_SECRET_ACCESS_KEY
write_profile admin AWS_ADMIN_ACCESS_KEY_ID AWS_ADMIN_SECRET_ACCESS_KEY

if [ "$WRITTEN" -eq 0 ]; then
    echo "error: no credentials found in the environment, $CREDENTIALS is empty" >&2
    exit 1
fi

# END
